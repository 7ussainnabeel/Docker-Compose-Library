import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:bonsoir/bonsoir.dart';

class LocalServerService {
  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  bool _running = false;
  int _port = 3000;
  List<String> _lanUrls = [];

  final Map<String, Map<String, dynamic>> _users = {};
  final Set<String> _hiddenOnlineUsers = {};
  final Map<String, Set<WebSocket>> _clients = {};
  final Map<String, List<Map<String, dynamic>>> _pending = {};
  final Map<String, Map<String, dynamic>> _groups = {};

  final _statusController = StreamController<bool>.broadcast();
  Stream<bool> get isRunningStream => _statusController.stream;
  bool get isRunning => _running;
  int get port => _port;
  List<String> get lanUrls => _lanUrls;

  Future<List<String>> _getIpv4Addresses() async {
    final out = <String>[];
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            out.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return out;
  }

  Future<bool> start({int preferredPort = 3000, String serviceName = 'MeshChat'}) async {
    if (_running) return true;
    try {
      try {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
        _port = preferredPort;
      } catch (_) {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
        _port = _server!.port;
      }

      _running = true;
      final ips = await _getIpv4Addresses();
      _lanUrls = ips.map((ip) => 'http://$ip:$_port').toList();
      _statusController.add(true);

      _server!.listen((HttpRequest req) async {
        req.response.headers.add('Access-Control-Allow-Origin', '*');
        if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
          final ws = await WebSocketTransformer.upgrade(req);
          _handleWs(ws);
          return;
        }
        if (req.uri.path == '/api/health') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'status': 'ok',
            'embedded': true,
            'port': _port,
            'timestamp': DateTime.now().millisecondsSinceEpoch,
          }));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/discovery') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'serviceName': serviceName,
            'hostname': Platform.localHostname,
            'port': _port,
            'embedded': true,
            'urls': _lanUrls,
          }));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.text;
        req.response.write('MeshChat Local Relay Server running on port $_port');
        await req.response.close();
      });

      // Advertise via mDNS so other MeshChat devices auto-discover this phone
      try {
        final service = BonsoirService(
          name: '$serviceName (${Platform.localHostname})',
          type: '_lan-messenger._tcp',
          port: _port,
        );
        _broadcast = BonsoirBroadcast(service: service);
        await _broadcast!.initialize();
        await _broadcast!.start();
      } catch (_) {}

      return true;
    } catch (_) {
      _running = false;
      _statusController.add(false);
      return false;
    }
  }

  void _sendJson(WebSocket ws, String type, Map<String, dynamic> payload) {
    try {
      ws.add(jsonEncode({'type': type, 'payload': payload}));
    } catch (_) {}
  }

  void _sendToUser(
    String userId,
    String type,
    Map<String, dynamic> payload, {
    bool queueIfOffline = false,
  }) {
    final sockets = _clients[userId];
    if (sockets != null && sockets.isNotEmpty) {
      for (final s in sockets.toList()) {
        _sendJson(s, type, payload);
      }
      return;
    }
    if (queueIfOffline) {
      _pending.putIfAbsent(userId, () => []).add({'type': type, 'payload': payload});
    }
  }

  void _broadcastPresence() {
    final list = _users.values.map((u) {
      final uid = u['id'] as String? ?? '';
      if (_hiddenOnlineUsers.contains(uid)) {
        return {...u, 'online': false, 'last_seen': 0};
      }
      return u;
    }).toList();
    final packet = jsonEncode({
      'type': 'presence:list',
      'payload': {'users': list},
    });
    for (final set in _clients.values) {
      for (final s in set.toList()) {
        try {
          s.add(packet);
        } catch (_) {}
      }
    }
  }

  void _handleWs(WebSocket ws) {
    String? userId;
    ws.listen(
      (raw) {
        Map<String, dynamic> msg;
        try {
          msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
        } catch (_) {
          return;
        }
        final type = msg['type'] as String? ?? '';
        final payload = (msg['payload'] as Map<String, dynamic>?) ?? {};

        if (type == 'register') {
          final id = (payload['id'] as String? ?? '').trim();
          if (id.isEmpty) return;
          userId = id;
          if (payload['showOnline'] == false) {
            _hiddenOnlineUsers.add(id);
          } else {
            _hiddenOnlineUsers.remove(id);
          }
          _clients.putIfAbsent(id, () => {}).add(ws);
          _users[id] = {
            'id': id,
            'username': payload['username'] ?? 'User',
            'avatar': payload['avatar'] ?? '',
            'last_seen': DateTime.now().millisecondsSinceEpoch,
            'online': true,
          };

          final userGroups = _groups.values
              .where((g) => (g['memberIds'] as List<dynamic>).contains(id))
              .toList();
          final queued = _pending.remove(id) ?? [];

          _sendJson(ws, 'registered', {
            'userId': id,
            'groups': userGroups,
            'pendingCount': queued.length,
          });
          for (final item in queued) {
            _sendJson(ws, item['type'] as String, item['payload'] as Map<String, dynamic>);
          }
          _broadcastPresence();
          return;
        }

        if (userId == null) return;
        final actorId = userId!;

        switch (type) {
          case 'profile:update':
            _users[actorId] = {
              'id': actorId,
              'username': payload['username'] ?? 'User',
              'avatar': payload['avatar'] ?? '',
              'last_seen': DateTime.now().millisecondsSinceEpoch,
              'online': true,
            };
            _broadcastPresence();
            break;

          case 'privacy:update':
            if (payload['showOnline'] == false) {
              _hiddenOnlineUsers.add(actorId);
            } else {
              _hiddenOnlineUsers.remove(actorId);
            }
            _broadcastPresence();
            break;

          case 'typing':
            final groupId = payload['groupId'] as String?;
            final recipientId = payload['recipientId'] as String?;
            final out = {
              'senderId': actorId,
              'recipientId': recipientId,
              'groupId': groupId,
              'isTyping': payload['isTyping'] == true,
            };
            if (groupId != null && _groups.containsKey(groupId)) {
              for (final m in (_groups[groupId]!['memberIds'] as List<dynamic>)) {
                if (m != actorId) _sendToUser(m.toString(), 'typing', out);
              }
            } else if (recipientId != null) {
              _sendToUser(recipientId, 'typing', out);
            }
            break;

          case 'chat:message':
            final groupId = payload['groupId'] as String?;
            final recipientId = payload['recipientId'] as String?;
            final envelope = {
              ...payload,
              'senderId': actorId,
              'timestamp': payload['timestamp'] ?? DateTime.now().millisecondsSinceEpoch,
            };
            if (groupId != null && _groups.containsKey(groupId)) {
              for (final m in (_groups[groupId]!['memberIds'] as List<dynamic>)) {
                if (m != actorId) {
                  _sendToUser(m.toString(), 'chat:message', envelope, queueIfOffline: true);
                }
              }
            } else if (recipientId != null) {
              _sendToUser(recipientId, 'chat:message', envelope, queueIfOffline: true);
            }
            break;

          case 'group:create':
            final gId = (payload['id'] as String?) ?? DateTime.now().microsecondsSinceEpoch.toString();
            final members = <String>{
              actorId,
              ...(payload['memberIds'] as List<dynamic>? ?? []).map((e) => e.toString()),
            }.toList();
            final group = {
              'id': gId,
              'name': payload['name'] ?? 'New Group',
              'avatar': payload['avatar'] ?? '',
              'createdBy': actorId,
              'createdAt': DateTime.now().millisecondsSinceEpoch,
              'memberIds': members,
            };
            _groups[gId] = group;
            for (final m in members) {
              _sendToUser(m, 'group:created', {'group': group}, queueIfOffline: true);
            }
            break;

          case 'group:update':
            final ugId = payload['groupId'] as String? ?? '';
            final existingGroup = _groups[ugId];
            if (existingGroup != null && existingGroup['createdBy'] == actorId) {
              final curMembers = List<String>.from(
                (existingGroup['memberIds'] as List<dynamic>).map((e) => e.toString()),
              );
              final adds = (payload['addMemberIds'] as List<dynamic>? ?? [])
                  .map((e) => e.toString());
              final removes = (payload['removeMemberIds'] as List<dynamic>? ?? [])
                  .map((e) => e.toString())
                  .where((id) => id != actorId)
                  .toSet();
              final nextMembers = <String>{...curMembers, ...adds}
                  .where((id) => !removes.contains(id))
                  .toList();
              final updated = {
                ...existingGroup,
                if (payload['name'] is String) 'name': payload['name'],
                if (payload['avatar'] is String) 'avatar': payload['avatar'],
                'memberIds': nextMembers,
              };
              _groups[ugId] = updated;
              for (final m in nextMembers) {
                _sendToUser(m, 'group:updated', {'group': updated}, queueIfOffline: true);
              }
              for (final r in removes) {
                _sendToUser(r, 'group:deleted', {'groupId': ugId}, queueIfOffline: true);
              }
            }
            break;

          case 'group:leave':
            final lgId = payload['groupId'] as String? ?? '';
            final leaveGroup = _groups[lgId];
            if (leaveGroup != null) {
              final curMembers = List<String>.from(
                (leaveGroup['memberIds'] as List<dynamic>).map((e) => e.toString()),
              );
              if (curMembers.contains(actorId)) {
                final nextMembers = curMembers.where((id) => id != actorId).toList();
                if (nextMembers.isEmpty) {
                  _groups.remove(lgId);
                } else {
                  final nextAdmin = leaveGroup['createdBy'] == actorId
                      ? nextMembers.first
                      : leaveGroup['createdBy'];
                  final updated = {
                    ...leaveGroup,
                    'createdBy': nextAdmin,
                    'memberIds': nextMembers,
                  };
                  _groups[lgId] = updated;
                  for (final m in nextMembers) {
                    _sendToUser(m, 'group:updated', {'group': updated}, queueIfOffline: true);
                  }
                }
                _sendToUser(actorId, 'group:deleted', {'groupId': lgId}, queueIfOffline: true);
              }
            }
            break;

          case 'group:delete':
            final dgId = payload['groupId'] as String? ?? '';
            final delGroup = _groups[dgId];
            if (delGroup != null && delGroup['createdBy'] == actorId) {
              final members = List<String>.from(
                (delGroup['memberIds'] as List<dynamic>).map((e) => e.toString()),
              );
              _groups.remove(dgId);
              for (final m in members) {
                _sendToUser(m, 'group:deleted', {'groupId': dgId}, queueIfOffline: true);
              }
            }
            break;

          case 'voice:chunk':
          case 'voice:end':
            final groupId = payload['groupId'] as String?;
            final recipientId = payload['recipientId'] as String?;
            final envelope = {...payload, 'senderId': actorId};
            if (groupId != null && _groups.containsKey(groupId)) {
              for (final m in (_groups[groupId]!['memberIds'] as List<dynamic>)) {
                if (m != actorId) {
                  _sendToUser(m.toString(), type, envelope, queueIfOffline: true);
                }
              }
            } else if (recipientId != null) {
              _sendToUser(recipientId, type, envelope, queueIfOffline: true);
            }
            break;

          case 'webrtc:offer':
          case 'webrtc:answer':
          case 'webrtc:ice':
          case 'webrtc:end':
            final targetId = payload['targetId'] as String?;
            if (targetId != null) {
              _sendToUser(targetId, type, {...payload, 'senderId': actorId});
            }
            break;
        }
      },
      onDone: () {
        if (userId != null && _clients.containsKey(userId)) {
          _clients[userId]!.remove(ws);
          if (_clients[userId]!.isEmpty) {
            _clients.remove(userId);
            if (_users.containsKey(userId)) {
              _users[userId]!['online'] = false;
              _users[userId]!['last_seen'] = DateTime.now().millisecondsSinceEpoch;
            }
            _broadcastPresence();
          }
        }
      },
    );
  }

  Future<void> stop() async {
    _running = false;
    try {
      await _broadcast?.stop();
    } catch (_) {}
    _broadcast = null;
    try {
      await _server?.close(force: true);
    } catch (_) {}
    _server = null;
    _lanUrls = [];
    if (!_statusController.isClosed) {
      _statusController.add(false);
    }
  }

  void dispose() {
    stop().whenComplete(() {
      if (!_statusController.isClosed) {
        _statusController.close();
      }
    });
  }
}
