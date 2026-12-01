import { DatabaseSync } from 'node:sqlite';
import fs from 'fs';
import path from 'path';
import { config } from './config.js';

const dbDir = path.dirname(config.dbPath);
fs.mkdirSync(dbDir, { recursive: true });

export const db = new DatabaseSync(config.dbPath);
db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;');

db.exec(`
  CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    username TEXT NOT NULL,
    avatar TEXT DEFAULT '',
    last_seen INTEGER NOT NULL,
    online INTEGER NOT NULL DEFAULT 0
  );

  CREATE TABLE IF NOT EXISTS groups (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    avatar TEXT DEFAULT '',
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  CREATE TABLE IF NOT EXISTS group_members (
    group_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    PRIMARY KEY (group_id, user_id),
    FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS pending (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    recipient_id TEXT NOT NULL,
    event_type TEXT NOT NULL,
    payload TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  CREATE INDEX IF NOT EXISTS idx_pending_recipient ON pending(recipient_id, id);

  CREATE TABLE IF NOT EXISTS audit_logs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    event_type TEXT NOT NULL,
    actor_id TEXT,
    target_id TEXT,
    ip TEXT,
    meta TEXT,
    created_at INTEGER NOT NULL
  );

  CREATE INDEX IF NOT EXISTS idx_audit_created ON audit_logs(created_at DESC);
`);

// Reset all online flags on boot
db.prepare('UPDATE users SET online = 0').run();

const upsertUserStmt = db.prepare(`
  INSERT INTO users (id, username, avatar, last_seen, online)
  VALUES (?, ?, ?, ?, ?)
  ON CONFLICT(id) DO UPDATE SET
    username = excluded.username,
    avatar = CASE WHEN excluded.avatar != '' THEN excluded.avatar ELSE users.avatar END,
    last_seen = excluded.last_seen,
    online = excluded.online
`);

const setOfflineStmt = db.prepare(`
  UPDATE users SET online = 0, last_seen = ? WHERE id = ?
`);

const listUsersStmt = db.prepare(`
  SELECT id, username, avatar, last_seen, online FROM users ORDER BY online DESC, username ASC
`);

const insertPendingStmt = db.prepare(`
  INSERT INTO pending (recipient_id, event_type, payload, created_at)
  VALUES (?, ?, ?, ?)
`);

const selectPendingStmt = db.prepare(`
  SELECT id, event_type, payload, created_at FROM pending WHERE recipient_id = ? ORDER BY id ASC
`);

const deletePendingByIdsStmt = (count) =>
  db.prepare(`DELETE FROM pending WHERE id IN (${new Array(count).fill('?').join(',')})`);

const insertAuditStmt = db.prepare(`
  INSERT INTO audit_logs (event_type, actor_id, target_id, ip, meta, created_at)
  VALUES (?, ?, ?, ?, ?, ?)
`);

try {
  db.exec("ALTER TABLE groups ADD COLUMN avatar TEXT DEFAULT ''");
} catch {
  // column already exists
}

const createGroupStmt = db.prepare(`
  INSERT INTO groups (id, name, avatar, created_by, created_at) VALUES (?, ?, ?, ?, ?)
`);

const addGroupMemberStmt = db.prepare(`
  INSERT OR IGNORE INTO group_members (group_id, user_id) VALUES (?, ?)
`);

const getUserGroupsStmt = db.prepare(`
  SELECT g.id, g.name, g.avatar, g.created_by, g.created_at
  FROM groups g
  INNER JOIN group_members gm ON gm.group_id = g.id
  WHERE gm.user_id = ?
  ORDER BY g.created_at DESC
`);

const getGroupMembersStmt = db.prepare(`
  SELECT user_id FROM group_members WHERE group_id = ?
`);

export function upsertUser({ id, username, avatar = '', online = 1 }) {
  upsertUserStmt.run(id, username, avatar || '', Date.now(), online ? 1 : 0);
}

export function setUserOffline(id) {
  setOfflineStmt.run(Date.now(), id);
}

export function listUsers() {
  return listUsersStmt.all().map((u) => ({
    ...u,
    online: Boolean(u.online),
  }));
}

export function enqueuePending(recipientId, eventType, payloadObj) {
  insertPendingStmt.run(recipientId, eventType, JSON.stringify(payloadObj), Date.now());
}

export function drainPending(recipientId) {
  const rows = selectPendingStmt.all(recipientId);
  if (rows.length > 0) {
    const ids = rows.map((r) => r.id);
    deletePendingByIdsStmt(ids.length).run(...ids);
  }
  return rows.map((r) => ({
    eventType: r.event_type,
    payload: JSON.parse(r.payload),
    queuedAt: r.created_at,
  }));
}

export function createGroup({ id, name, avatar = '', createdBy, memberIds }) {
  const now = Date.now();
  const uniqueMembers = Array.from(new Set([createdBy, ...memberIds]));
  db.exec('BEGIN');
  try {
    createGroupStmt.run(id, name, avatar || '', createdBy, now);
    for (const uid of uniqueMembers) {
      addGroupMemberStmt.run(id, uid);
    }
    db.exec('COMMIT');
    return { id, name, avatar: avatar || '', createdBy, createdAt: now, memberIds: uniqueMembers };
  } catch (err) {
    db.exec('ROLLBACK');
    throw err;
  }
}

export function getGroupById(groupId) {
  const g = db.prepare('SELECT id, name, avatar, created_by, created_at FROM groups WHERE id = ?').get(groupId);
  if (!g) return null;
  return {
    id: g.id,
    name: g.name,
    avatar: g.avatar || '',
    createdBy: g.created_by,
    createdAt: g.created_at,
    memberIds: getGroupMembersStmt.all(g.id).map((m) => m.user_id),
  };
}

export function updateGroup({ id, name, avatar, addMemberIds = [], removeMemberIds = [], createdBy }) {
  const current = getGroupById(id);
  if (!current) return null;
  db.exec('BEGIN');
  try {
    if (name !== undefined) {
      db.prepare('UPDATE groups SET name = ? WHERE id = ?').run(name, id);
    }
    if (avatar !== undefined) {
      db.prepare('UPDATE groups SET avatar = ? WHERE id = ?').run(avatar, id);
    }
    if (createdBy !== undefined) {
      db.prepare('UPDATE groups SET created_by = ? WHERE id = ?').run(createdBy, id);
    }
    for (const uid of addMemberIds) {
      addGroupMemberStmt.run(id, uid);
    }
    const delStmt = db.prepare('DELETE FROM group_members WHERE group_id = ? AND user_id = ?');
    for (const uid of removeMemberIds) {
      delStmt.run(id, uid);
    }
    db.exec('COMMIT');
    return getGroupById(id);
  } catch (err) {
    db.exec('ROLLBACK');
    throw err;
  }
}

export function deleteGroup(groupId) {
  db.prepare('DELETE FROM group_members WHERE group_id = ?').run(groupId);
  db.prepare('DELETE FROM groups WHERE id = ?').run(groupId);
}

export function getUserGroups(userId) {
  const groups = getUserGroupsStmt.all(userId);
  return groups.map((g) => ({
    id: g.id,
    name: g.name,
    avatar: g.avatar || '',
    createdBy: g.created_by,
    createdAt: g.created_at,
    memberIds: getGroupMembersStmt.all(g.id).map((m) => m.user_id),
  }));
}

export function getGroupMemberIds(groupId) {
  return getGroupMembersStmt.all(groupId).map((m) => m.user_id);
}

export function logAudit(eventType, { actorId = null, targetId = null, ip = null, meta = null } = {}) {
  insertAuditStmt.run(
    eventType,
    actorId,
    targetId,
    ip,
    meta ? JSON.stringify(meta) : null,
    Date.now()
  );
}

export function getRecentAuditLogs(limit = 50) {
  return db
    .prepare('SELECT id, event_type, actor_id, target_id, ip, meta, created_at FROM audit_logs ORDER BY id DESC LIMIT ?')
    .all(limit)
    .map((row) => ({
      ...row,
      meta: row.meta ? JSON.parse(row.meta) : null,
    }));
}

