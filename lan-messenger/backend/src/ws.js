import { WebSocketServer } from 'ws';
import crypto from 'crypto';
import { config } from './config.js';
import {
  upsertUser,
  setUserOffline,
  listUsers,
  enqueuePending,
  drainPending,
  createGroup,
  deleteGroup,
  getGroupById,
  getUserGroups,
  getGroupMemberIds,
  updateGroup,
  logAudit,
} from './db.js';

export function attachWebSocket(server) {
  const wss = new WebSocketServer({
    server,
    path: '/ws',
    maxPayload: config.wsMaxPayloadBytes,
  });

  // Map<userId, Set<WebSocket>>
  const clients = new Map();
  const hiddenOnlineUsers = new Set();

  function sendJson(ws, type, payload) {
    if (ws.readyState === ws.OPEN) {
      ws.send(JSON.stringify({ type, payload }));
    }
  }

  function sendToUser(userId, type, payload, { queueIfOffline = false } = {}) {
    const sockets = clients.get(userId);
    if (sockets && sockets.size > 0) {
      for (const sock of sockets) {
        sendJson(sock, type, payload);
      }
      return true;
    }
    if (queueIfOffline) {
      enqueuePending(userId, type, payload);
    }
    return false;
  }

  function broadcastPresence() {
    const users = listUsers().map((u) =>
      hiddenOnlineUsers.has(u.id) ? { ...u, online: false, last_seen: 0 } : u
    );
    const packet = JSON.stringify({ type: 'presence:list', payload: { users } });
    for (const sock of wss.clients) {
      if (sock.readyState === sock.OPEN) {
        sock.send(packet);
      }
    }
  }

  function checkRateLimit(ws) {
    const now = Date.now();
    if (!ws._rate) {
      ws._rate = { count: 0, resetAt: now + config.wsMsgRateWindowMs };
    }
    if (now > ws._rate.resetAt) {
      ws._rate.count = 0;
      ws._rate.resetAt = now + config.wsMsgRateWindowMs;
    }
    ws._rate.count += 1;
    return ws._rate.count <= config.wsMsgRateMax;
  }

  wss.on('connection', (ws, req) => {
    const ip = req.socket.remoteAddress || '';
    ws._userId = null;
    ws._isAlive = true;

    ws.on('pong', () => {
      ws._isAlive = true;
    });

    ws.on('message', (raw) => {
      if (!checkRateLimit(ws)) {
        sendJson(ws, 'error', { code: 'RATE_LIMITED', message: 'Too many WebSocket messages' });
        logAudit('ws:rate_limit', { actorId: ws._userId, ip });
        return;
      }

      let msg;
      try {
        msg = JSON.parse(raw.toString('utf8'));
      } catch {
        sendJson(ws, 'error', { code: 'INVALID_JSON', message: 'Malformed JSON payload' });
        return;
      }

      const { type, payload = {} } = msg || {};
      if (!type) return;

      if (type === 'register') {
        const userId = String(payload.id || '').trim();
        const username = String(payload.username || 'User').trim().slice(0, 48);
        const avatar = String(payload.avatar || '').slice(0, 500_000);
        if (!userId) {
          sendJson(ws, 'error', { code: 'MISSING_ID', message: 'User UUID is required' });
          return;
        }

        ws._userId = userId;
        if (payload.showOnline === false) {
          hiddenOnlineUsers.add(userId);
        } else {
          hiddenOnlineUsers.delete(userId);
        }
        if (!clients.has(userId)) {
          clients.set(userId, new Set());
        }
        clients.get(userId).add(ws);

        upsertUser({ id: userId, username, avatar, online: 1 });
        logAudit('user:connect', { actorId: userId, ip, meta: { username } });

        const groups = getUserGroups(userId);
        const pending = drainPending(userId);

        sendJson(ws, 'registered', {
          userId,
          groups,
          pendingCount: pending.length,
        });

        for (const item of pending) {
          sendJson(ws, item.eventType, item.payload);
        }

        broadcastPresence();
        return;
      }

      if (!ws._userId) {
        sendJson(ws, 'error', { code: 'UNREGISTERED', message: 'Register before sending events' });
        return;
      }

      const actorId = ws._userId;

      switch (type) {
        case 'profile:update': {
          const username = String(payload.username || 'User').trim().slice(0, 48);
          const avatar = String(payload.avatar || '').slice(0, 500_000);
          upsertUser({ id: actorId, username, avatar, online: 1 });
          logAudit('user:profile_update', { actorId, ip, meta: { username } });
          broadcastPresence();
          break;
        }

        case 'privacy:update': {
          if (payload.showOnline === false) {
            hiddenOnlineUsers.add(actorId);
          } else {
            hiddenOnlineUsers.delete(actorId);
          }
          broadcastPresence();
          break;
        }

        case 'typing': {
          const { recipientId, groupId, isTyping } = payload;
          const out = {
            senderId: actorId,
            recipientId: recipientId || null,
            groupId: groupId || null,
            isTyping: Boolean(isTyping),
          };
          if (groupId) {
            const members = getGroupMemberIds(groupId);
            for (const memberId of members) {
              if (memberId !== actorId) {
                sendToUser(memberId, 'typing', out, { queueIfOffline: false });
              }
            }
          } else if (recipientId) {
            sendToUser(recipientId, 'typing', out, { queueIfOffline: false });
          }
          break;
        }

        case 'chat:message': {
          const { msgId, recipientId, groupId, ciphertext, iv, salt, timestamp } = payload;
          if (!ciphertext || !iv) return;

          const envelope = {
            msgId: msgId || crypto.randomUUID(),
            senderId: actorId,
            recipientId: recipientId || null,
            groupId: groupId || null,
            ciphertext,
            iv,
            salt: salt || null,
            timestamp: timestamp || Date.now(),
          };

          if (groupId) {
            const members = getGroupMemberIds(groupId);
            let queued = 0;
            for (const memberId of members) {
              if (memberId !== actorId) {
                const delivered = sendToUser(memberId, 'chat:message', envelope, {
                  queueIfOffline: true,
                });
                if (!delivered) queued += 1;
              }
            }
            logAudit('chat:group_message', {
              actorId,
              targetId: groupId,
              ip,
              meta: { msgId: envelope.msgId, memberCount: members.length, queued },
            });
          } else if (recipientId) {
            const delivered = sendToUser(recipientId, 'chat:message', envelope, {
              queueIfOffline: true,
            });
            logAudit('chat:direct_message', {
              actorId,
              targetId: recipientId,
              ip,
              meta: { msgId: envelope.msgId, delivered },
            });
          }

          sendJson(ws, 'chat:ack', { msgId: envelope.msgId, timestamp: envelope.timestamp });
          break;
        }

        case 'group:create': {
          const name = String(payload.name || 'New Group').trim().slice(0, 64);
          const avatar = typeof payload.avatar === 'string' ? payload.avatar : '';
          const memberIds = Array.isArray(payload.memberIds) ? payload.memberIds.map(String) : [];
          const groupId = payload.id || crypto.randomUUID();
          const group = createGroup({
            id: groupId,
            name,
            avatar,
            createdBy: actorId,
            memberIds,
          });
          logAudit('group:create', {
            actorId,
            targetId: group.id,
            ip,
            meta: { name: group.name, memberCount: group.memberIds.length },
          });

          for (const memberId of group.memberIds) {
            sendToUser(memberId, 'group:created', { group }, { queueIfOffline: true });
          }
          break;
        }

        case 'group:update': {
          const groupId = String(payload.groupId || '');
          const existing = getGroupById(groupId);
          if (!existing || existing.createdBy !== actorId) break;
          const addMemberIds = Array.isArray(payload.addMemberIds)
            ? payload.addMemberIds.map(String)
            : [];
          const removeMemberIds = Array.isArray(payload.removeMemberIds)
            ? payload.removeMemberIds.map(String).filter((id) => id !== existing.createdBy)
            : [];
          const updated = updateGroup({
            id: groupId,
            name: typeof payload.name === 'string' ? payload.name.trim().slice(0, 64) : undefined,
            avatar: typeof payload.avatar === 'string' ? payload.avatar : undefined,
            addMemberIds,
            removeMemberIds,
          });
          if (!updated) break;
          for (const memberId of updated.memberIds) {
            sendToUser(memberId, 'group:updated', { group: updated }, { queueIfOffline: true });
          }
          for (const removedId of removeMemberIds) {
            sendToUser(removedId, 'group:deleted', { groupId }, { queueIfOffline: true });
          }
          break;
        }

        case 'group:leave': {
          const groupId = String(payload.groupId || '');
          const existing = getGroupById(groupId);
          if (!existing || !existing.memberIds.includes(actorId)) break;
          const remaining = existing.memberIds.filter((id) => id !== actorId);
          if (remaining.length === 0) {
            deleteGroup(groupId);
          } else {
            const nextAdmin = existing.createdBy === actorId ? remaining[0] : existing.createdBy;
            const updated = updateGroup({
              id: groupId,
              removeMemberIds: [actorId],
              createdBy: nextAdmin,
            });
            if (updated) {
              for (const memberId of updated.memberIds) {
                sendToUser(memberId, 'group:updated', { group: updated }, { queueIfOffline: true });
              }
            }
          }
          sendToUser(actorId, 'group:deleted', { groupId }, { queueIfOffline: true });
          break;
        }

        case 'group:delete': {
          const groupId = String(payload.groupId || '');
          const existing = getGroupById(groupId);
          if (!existing || existing.createdBy !== actorId) break;
          const members = [...existing.memberIds];
          deleteGroup(groupId);
          for (const memberId of members) {
            sendToUser(memberId, 'group:deleted', { groupId }, { queueIfOffline: true });
          }
          break;
        }

        case 'voice:chunk': {
          const { noteId, recipientId, groupId, seq, totalChunks, ciphertext, iv, salt, mimeType } =
            payload;
          if (!noteId || !ciphertext || !iv) return;

          const chunkEnvelope = {
            noteId,
            senderId: actorId,
            recipientId: recipientId || null,
            groupId: groupId || null,
            seq,
            totalChunks,
            ciphertext,
            iv,
            salt: salt || null,
            mimeType: mimeType || 'audio/webm',
          };

          if (groupId) {
            const members = getGroupMemberIds(groupId);
            for (const memberId of members) {
              if (memberId !== actorId) {
                sendToUser(memberId, 'voice:chunk', chunkEnvelope, { queueIfOffline: true });
              }
            }
          } else if (recipientId) {
            sendToUser(recipientId, 'voice:chunk', chunkEnvelope, { queueIfOffline: true });
          }
          break;
        }

        case 'voice:end': {
          const { noteId, recipientId, groupId, totalChunks, durationMs, mimeType, timestamp } =
            payload;
          const endEnvelope = {
            noteId,
            senderId: actorId,
            recipientId: recipientId || null,
            groupId: groupId || null,
            totalChunks,
            durationMs: durationMs || 0,
            mimeType: mimeType || 'audio/webm',
            timestamp: timestamp || Date.now(),
          };

          if (groupId) {
            const members = getGroupMemberIds(groupId);
            for (const memberId of members) {
              if (memberId !== actorId) {
                sendToUser(memberId, 'voice:end', endEnvelope, { queueIfOffline: true });
              }
            }
          } else if (recipientId) {
            sendToUser(recipientId, 'voice:end', endEnvelope, { queueIfOffline: true });
          }

          logAudit('voice:note', {
            actorId,
            targetId: groupId || recipientId,
            ip,
            meta: { noteId, totalChunks, durationMs },
          });
          break;
        }

        case 'webrtc:offer':
        case 'webrtc:answer':
        case 'webrtc:ice':
        case 'webrtc:end': {
          const { targetId } = payload;
          if (!targetId) return;
          sendToUser(
            targetId,
            type,
            {
              ...payload,
              senderId: actorId,
            },
            { queueIfOffline: false }
          );
          if (type === 'webrtc:offer' || type === 'webrtc:end') {
            logAudit(type, { actorId, targetId, ip });
          }
          break;
        }

        default:
          break;
      }
    });

    ws.on('close', () => {
      const userId = ws._userId;
      if (userId && clients.has(userId)) {
        const set = clients.get(userId);
        set.delete(ws);
        if (set.size === 0) {
          clients.delete(userId);
          setUserOffline(userId);
          logAudit('user:disconnect', { actorId: userId, ip });
          broadcastPresence();
        }
      }
    });
  });

  // Heartbeat to prune dead LAN sockets
  const interval = setInterval(() => {
    for (const ws of wss.clients) {
      if (ws._isAlive === false) {
        ws.terminate();
        continue;
      }
      ws._isAlive = false;
      ws.ping();
    }
  }, 30_000);

  wss.on('close', () => clearInterval(interval));
  return wss;
}

