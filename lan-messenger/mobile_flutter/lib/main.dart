import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat, ImageFilter;

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

import 'models/chat_models.dart';
import 'services/ble_service.dart';
import 'services/crypto_service.dart';
import 'services/discovery_service.dart';
import 'services/local_server_service.dart';
import 'services/storage_service.dart';
import 'services/webrtc_service.dart';
import 'services/ws_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LanMessengerApp());
}

class LiquidGlass extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Color? tint;

  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = 24,
    this.padding,
    this.margin,
    this.tint,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = tint ??
        (isDark
            ? const Color(0xFF1F2C34).withValues(alpha: 0.72)
            : Colors.white.withValues(alpha: 0.72));
    final border = isDark
        ? Colors.white.withValues(alpha: 0.14)
        : Colors.white.withValues(alpha: 0.65);

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(borderRadius),
              border: Border.all(color: border, width: 1.0),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class ProfileAvatar extends StatelessWidget {
  final String avatar;
  final String fallbackName;
  final double radius;
  final Color backgroundColor;

  const ProfileAvatar({
    super.key,
    required this.avatar,
    required this.fallbackName,
    this.radius = 22,
    this.backgroundColor = const Color(0xFF128C7E),
  });

  @override
  Widget build(BuildContext context) {
    if (avatar.startsWith('data:image/')) {
      final commaIdx = avatar.indexOf(',');
      if (commaIdx != -1) {
        try {
          final bytes = base64Decode(avatar.substring(commaIdx + 1));
          return CircleAvatar(
            radius: radius,
            backgroundColor: backgroundColor,
            backgroundImage: MemoryImage(bytes),
          );
        } catch (_) {}
      }
    }
    final label = (avatar.isNotEmpty ? avatar : fallbackName);
    final letter = label.isNotEmpty ? label[0].toUpperCase() : '?';
    return CircleAvatar(
      radius: radius,
      backgroundColor: backgroundColor,
      foregroundColor: Colors.white,
      child: Text(
        letter,
        style: TextStyle(fontSize: radius * 0.72, fontWeight: FontWeight.bold),
      ),
    );
  }
}

class LanMessengerApp extends StatefulWidget {
  const LanMessengerApp({super.key});

  @override
  State<LanMessengerApp> createState() => _LanMessengerAppState();
}

class _LanMessengerAppState extends State<LanMessengerApp> {
  bool _isDark = false;

  @override
  void initState() {
    super.initState();
    StorageService.loadDarkTheme().then((v) {
      if (mounted) setState(() => _isDark = v);
    });
  }

  void _toggleTheme() {
    setState(() => _isDark = !_isDark);
    StorageService.saveDarkTheme(_isDark);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MeshChat',
      debugShowCheckedModeBanner: false,
      themeMode: _isDark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        final clamped = mq.textScaler.clamp(
          minScaleFactor: 0.9,
          maxScaleFactor: 1.12,
        );
        return MediaQuery(
          data: mq.copyWith(textScaler: clamped),
          child: child ?? const SizedBox.shrink(),
        );
      },
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00A884),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.white,
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: Color(0xFF111B21),
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00A884),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF0B141A),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0B141A),
          foregroundColor: Color(0xFFE9EDEF),
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
      ),
      home: MessengerHomePage(isDark: _isDark, onToggleTheme: _toggleTheme),
    );
  }
}

class _VoiceAssembly {
  final List<Uint8List?> chunks;
  int received = 0;

  _VoiceAssembly(int total) : chunks = List<Uint8List?>.filled(total, null);
}

class _CallLogEntry {
  final String peerId;
  final String peerName;
  final bool outgoing;
  final int timestamp;

  const _CallLogEntry({
    required this.peerId,
    required this.peerName,
    required this.outgoing,
    required this.timestamp,
  });
}

class MessengerHomePage extends StatefulWidget {
  final bool isDark;
  final VoidCallback onToggleTheme;

  const MessengerHomePage({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
  });

  @override
  State<MessengerHomePage> createState() => _MessengerHomePageState();
}

class _MessengerHomePageState extends State<MessengerHomePage> {
  final _ws = WsService();
  final _ble = BleService();
  final _webrtc = WebRtcService();
  final _mdns = LanDiscoveryService();
  final _localServer = LocalServerService();
  final _uuid = const Uuid();
  final Map<String, _VoiceAssembly> _voiceAssembler = {};

  bool _hostingLocal = false;
  Timer? _autoHostTimer;

  int _navIndex = 0; // 0: Chats, 1: LAN, 2: Bluetooth, 3: Calls
  String _chatFilter = 'All';
  UserProfile? _profile;
  WsConnectionState _connState = WsConnectionState.disconnected;
  List<LanPeer> _peers = [];
  List<BlePeer> _blePeers = [];
  List<DiscoveredServer> _mdnsServers = [];
  String _bleStatus = 'Bluetooth idle';
  MeshStats _meshStats = const MeshStats();
  List<ChatGroup> _groups = [];
  List<ChatMessage> _messages = [];
  final ValueNotifier<List<ChatMessage>> _messagesNotifier = ValueNotifier([]);
  final List<_CallLogEntry> _callLogs = [];
  final Map<String, int> _unread = {};
  final Map<String, String?> _typing = {};
  final Map<String, Map<String, int>> _pollVotes = {};
  CallSnapshot _call = const CallSnapshot();
  String _search = '';
  bool _showArchived = false;
  final Set<String> _archivedChats = {};
  Set<String> _starredIds = {};
  String _wallpaper = 'default';
  Map<String, dynamic> _privacy = {
    'readReceipts': true,
    'showOnline': true,
    'showTyping': true,
    'hidePreviews': false,
    'appLock': false,
    'disappearing': 'Off',
  };

  StreamSubscription? _wsMsgSub;
  StreamSubscription? _wsStatusSub;
  StreamSubscription? _blePeersSub;
  StreamSubscription? _bleMsgSub;
  StreamSubscription? _bleStatusSub;
  StreamSubscription? _bleMeshStatsSub;
  StreamSubscription? _bleToLanSub;
  StreamSubscription? _mdnsSub;
  StreamSubscription? _callSub;
  StreamSubscription? _localServerSub;
  OverlayEntry? _callOverlayEntry;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final profile = await StorageService.loadProfile();
    final msgs = await StorageService.loadMessages();
    final groups = await StorageService.loadGroups();
    final wallpaper = await StorageService.loadWallpaper();
    final privacy = await StorageService.loadPrivacy();
    final starred = await StorageService.loadStarredIds();
    if (!mounted) return;
    setState(() {
      _profile = profile;
      _messages = msgs;
      _groups = groups;
      _wallpaper = wallpaper;
      _privacy = privacy;
      _starredIds = starred;
    });
    _messagesNotifier.value = msgs;
    unawaited(_applyDisappearingMessages(privacy['disappearing'] as String? ?? 'Off'));

    _wsStatusSub = _ws.status.listen((st) {
      if (mounted) setState(() => _connState = st);
    });
    _wsMsgSub = _ws.messages.listen(_handleIncomingEvent);

    _blePeersSub = _ble.peers.listen((list) {
      if (mounted) {
        setState(() => _blePeers = list);
        _reconcileBleChats();
      }
    });
    _bleStatusSub = _ble.status.listen((st) {
      if (mounted) setState(() => _bleStatus = st);
    });
    _bleMeshStatsSub = _ble.meshStats.listen((stats) {
      if (mounted) setState(() => _meshStats = stats);
    });
    _bleToLanSub = _ble.relayToLan.listen((packet) {
      if (_connState == WsConnectionState.connected) {
        final payload = (packet['payload'] as Map<String, dynamic>?) ?? {};
        if (payload['recipientId'] != null || payload['groupId'] != null) {
          _ws.send('chat:message', payload);
        }
      }
    });
    _bleMsgSub = _ble.incomingMessages.listen(_handleIncomingEvent);

    _mdnsSub = _mdns.servers.listen((list) {
      if (mounted) setState(() => _mdnsServers = list);
    });
    _mdns.start();

    _callSub = _webrtc.stream.listen((snap) {
      if (!mounted) {
        return;
      }
      final becameIncoming =
          snap.status == CallStatus.incoming &&
          _call.status != CallStatus.incoming;
      setState(() => _call = snap);
      if (becameIncoming) {
        HapticFeedback.heavyImpact();
      }
      _syncCallOverlay();
    });

    _localServerSub = _localServer.isRunningStream.listen((running) {
      if (mounted) {
        setState(() => _hostingLocal = running);
      }
    });

    if (profile.onboarded && profile.username.isNotEmpty) {
      _connectWs(profile);
      _scheduleAutoHostFallback();
      _ble.startMesh(profile.id, profile.username);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openSetupDialog());
    }
  }

  void _connectWs(UserProfile profile, {bool serverChanged = false}) {
    if (serverChanged) {
      if (_hostingLocal) {
        _localServer.stop();
        if (mounted) {
          setState(() => _hostingLocal = false);
        }
      }
      if (mounted) {
        setState(() {
          _peers = [];
          _groups = [];
          _typing.clear();
        });
      }
    }
    _ws.connect(profile.serverUrl, {
      'id': profile.id,
      'username': profile.username,
      'avatar': profile.avatar,
      'showOnline': _privacy['showOnline'] != false,
    });
  }

  Future<void> _applyDisappearingMessages(String timerLabel) async {
    final ttlMs = switch (timerLabel) {
      '24 hours' => 24 * 60 * 60 * 1000,
      '7 days' => 7 * 24 * 60 * 60 * 1000,
      '90 days' => 90 * 24 * 60 * 60 * 1000,
      _ => 0,
    };
    if (ttlMs <= 0) return;
    final cutoff = DateTime.now().millisecondsSinceEpoch - ttlMs;
    final filtered = _messages.where((m) => m.timestamp >= cutoff).toList();
    if (filtered.length != _messages.length) {
      if (mounted) {
        setState(() => _messages = filtered);
      }
      _messagesNotifier.value = filtered;
      await StorageService.saveMessages(filtered);
    }
  }

  void _scheduleAutoHostFallback() {
    _autoHostTimer?.cancel();
    _autoHostTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted) {
        return;
      }
      if (_connState != WsConnectionState.connected &&
          _mdnsServers.isEmpty &&
          !_localServer.isRunning) {
        _startHostingLocalServer();
      }
    });
  }

  Future<void> _startHostingLocalServer() async {
    final profile = _profile;
    final ok = await _localServer.start(
      serviceName: profile?.username.isNotEmpty == true
          ? 'MeshChat (${profile!.username})'
          : 'MeshChat',
    );
    if (!ok || !mounted) {
      return;
    }
    setState(() => _hostingLocal = true);
    if (profile != null && profile.onboarded && profile.username.isNotEmpty) {
      _ws.connect('http://127.0.0.1:${_localServer.port}', {
        'id': profile.id,
        'username': profile.username,
        'avatar': profile.avatar,
      });
    }
  }

  Future<void> _stopHostingLocalServer() async {
    await _localServer.stop();
    if (!mounted) {
      return;
    }
    setState(() => _hostingLocal = false);
    final profile = _profile;
    if (profile != null && profile.onboarded && profile.username.isNotEmpty) {
      _connectWs(profile);
    }
  }

  String _peerName(String id) {
    for (final p in _peers) {
      if (p.id == id) return p.username;
    }
    return id.length > 8 ? id.substring(0, 8) : id;
  }

  Future<void> _handleIncomingEvent(Map<String, dynamic> event) async {
    final profile = _profile;
    if (profile == null) return;
    final type = event['type'] as String? ?? '';
    final payload = (event['payload'] as Map<String, dynamic>?) ?? {};

    if (type == 'registered') {
      final rawGroups = (payload['groups'] as List<dynamic>? ?? [])
          .map((g) => ChatGroup.fromJson(g as Map<String, dynamic>))
          .toList();
      if (mounted) setState(() => _groups = rawGroups);
      await StorageService.saveGroups(rawGroups);
    } else if (type == 'presence:list') {
      final users = (payload['users'] as List<dynamic>? ?? [])
          .map((u) => LanPeer.fromJson(u as Map<String, dynamic>))
          .where((u) => u.id != profile.id)
          .toList();
      if (mounted) {
        setState(() => _peers = users);
        _reconcileBleChats();
      }
    } else if (type == 'group:created' || type == 'group:updated') {
      final gJson = payload['group'] as Map<String, dynamic>?;
      if (gJson != null) {
        final group = ChatGroup.fromJson(gJson);
        final exists = _groups.any((g) => g.id == group.id);
        final updated = exists
            ? _groups.map((g) => g.id == group.id ? group : g).toList()
            : [group, ..._groups];
        if (mounted) setState(() => _groups = updated);
        await StorageService.saveGroups(updated);
      }
    } else if (type == 'group:deleted') {
      final gid = payload['groupId'] as String? ?? '';
      if (gid.isNotEmpty) {
        final updated = _groups.where((g) => g.id != gid).toList();
        if (mounted) setState(() => _groups = updated);
        await StorageService.saveGroups(updated);
      }
    } else if (type == 'typing') {
      final key =
          (payload['groupId'] as String?) ??
          (payload['senderId'] as String? ?? '');
      if (key.isNotEmpty && mounted) {
        setState(() {
          _typing[key] = (payload['isTyping'] as bool? ?? false)
              ? payload['senderId'] as String?
              : null;
        });
      }
    } else if (type == 'chat:message') {
      final groupId = payload['groupId'] as String?;
      final senderId = payload['senderId'] as String? ?? '';
      final recipientId = payload['recipientId'] as String?;
      final isMeshRoom =
          payload['meshRoom'] == true ||
          (senderId.isEmpty &&
              (event['targetId'] == 'broadcast' ||
                  payload['targetId'] == 'mesh'));
      final otherUserId =
          senderId == profile.id ? (recipientId ?? senderId) : senderId;

      if (senderId.isNotEmpty &&
          senderId != profile.id &&
          !_peers.any((p) => p.id == senderId)) {
        final senderName = (payload['senderUsername'] as String?) ??
            (event['originName'] as String?) ??
            senderId.substring(0, math.min(8, senderId.length));
        if (mounted) {
          setState(() {
            _peers = [
              ..._peers,
              LanPeer(
                id: senderId,
                username: senderName,
                avatar: (payload['senderAvatar'] as String?) ?? '',
                online: true,
                lastSeen: DateTime.now().millisecondsSinceEpoch,
              ),
            ];
          });
        }
      }

      final chatId = isMeshRoom
          ? 'ble:mesh'
          : (groupId != null ? 'group:$groupId' : 'direct:$otherUserId');

      var text = '[Unable to decrypt — check shared key]';
      try {
        text = await CryptoService.decryptText(
          payload['ciphertext'] as String,
          payload['iv'] as String,
          payload['salt'] as String,
          profile.sharedKey,
        );
      } catch (_) {}

      if (text.startsWith('{"__lmType":"delete_msg"')) {
        try {
          final del = jsonDecode(text) as Map<String, dynamic>;
          final targetMsgId = del['targetMsgId'] as String? ?? '';
          if (targetMsgId.isNotEmpty) {
            final updated = _messages.where((m) => m.msgId != targetMsgId).toList();
            if (mounted) setState(() => _messages = updated);
            _messagesNotifier.value = updated;
            await StorageService.saveMessages(updated);
          }
          return;
        } catch (_) {}
      }

      if (text.startsWith('{"__lmType":"poll_vote"')) {
        try {
          final vote = jsonDecode(text) as Map<String, dynamic>;
          final pollId = vote['pollId'] as String? ?? '';
          final idx = (vote['optionIndex'] as num?)?.toInt() ?? 0;
          if (pollId.isNotEmpty && mounted) {
            setState(() {
              _pollVotes.putIfAbsent(pollId, () => {});
              _pollVotes[pollId]![senderId] = idx;
            });
          }
          return;
        } catch (_) {}
      }

      final msg = ChatMessage(
        msgId: payload['msgId'] as String? ?? _uuid.v4(),
        chatId: chatId,
        senderId: senderId,
        recipientId: payload['recipientId'] as String?,
        groupId: groupId,
        kind: 'text',
        text: text,
        timestamp:
            (payload['timestamp'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch,
      );
      await _appendMessage(msg, incrementUnread: true);
    } else if (type == 'voice:chunk') {
      final noteId = payload['noteId'] as String? ?? '';
      final total = (payload['totalChunks'] as num?)?.toInt() ?? 1;
      final seq = (payload['seq'] as num?)?.toInt() ?? 0;
      if (noteId.isEmpty || seq >= total) return;

      final entry = _voiceAssembler.putIfAbsent(
        noteId,
        () => _VoiceAssembly(total),
      );
      try {
        final plain = await CryptoService.decryptBytes(
          payload['ciphertext'] as String,
          payload['iv'] as String,
          payload['salt'] as String,
          profile.sharedKey,
        );
        entry.chunks[seq] = plain;
        entry.received += 1;
      } catch (_) {}
    } else if (type == 'voice:end') {
      final noteId = payload['noteId'] as String? ?? '';
      final entry = _voiceAssembler.remove(noteId);
      if (entry != null && entry.chunks.every((c) => c != null)) {
        final builder = BytesBuilder();
        for (final c in entry.chunks) {
          if (c != null) builder.add(c);
        }
        final path = await StorageService.saveVoiceBytes(
          noteId,
          builder.toBytes(),
          mimeType: (payload['mimeType'] as String?) ?? 'audio/mp4',
        );
        final groupId = payload['groupId'] as String?;
        final senderId = payload['senderId'] as String? ?? '';
        final chatId = groupId != null ? 'group:$groupId' : 'direct:$senderId';

        final msg = ChatMessage(
          msgId: noteId,
          chatId: chatId,
          senderId: senderId,
          recipientId: payload['recipientId'] as String?,
          groupId: groupId,
          kind: 'voice',
          localAudioPath: path,
          durationMs: (payload['durationMs'] as num?)?.toInt() ?? 0,
          timestamp:
              (payload['timestamp'] as num?)?.toInt() ??
              DateTime.now().millisecondsSinceEpoch,
        );
        await _appendMessage(msg, incrementUnread: true);
      }
    } else if (type == 'webrtc:offer') {
      final senderId = payload['senderId'] as String? ?? '';
      final offer = payload['offer'] as Map<String, dynamic>?;
      final isVideo = payload['video'] as bool? ?? false;
      if (senderId.isNotEmpty && offer != null) {
        final name = _peerName(senderId);
        if (mounted) {
          setState(() {
            _callLogs.insert(
              0,
              _CallLogEntry(
                peerId: senderId,
                peerName: name,
                outgoing: false,
                timestamp: DateTime.now().millisecondsSinceEpoch,
              ),
            );
          });
        }
        _webrtc.receiveIncomingOffer(senderId, name, offer, video: isVideo);
      }
    } else if (type == 'webrtc:answer') {
      final answer = payload['answer'] as Map<String, dynamic>?;
      if (answer != null) {
        await _webrtc.handleAnswer(answer);
      }
    } else if (type == 'webrtc:ice') {
      final candidate = payload['candidate'] as Map<String, dynamic>?;
      if (candidate != null) {
        await _webrtc.handleIceCandidate(candidate);
      }
    } else if (type == 'webrtc:end') {
      await _webrtc.cleanup();
    }
  }

  Future<void> _reconcileBleChats() async {
    var changed = false;
    final updated = List<ChatMessage>.from(_messages);

    for (final bp in _blePeers) {
      final uid = bp.userUuid ??
          _ble.userUuidForBlePeer(bp.id) ??
          _peers
              .where((lp) => lp.username.toLowerCase() == bp.name.toLowerCase())
              .map((lp) => lp.id)
              .firstOrNull;
      if (uid == null || uid.isEmpty) continue;

      final oldChatId = 'ble:${bp.id}';
      final newChatId = 'direct:$uid';
      for (var i = 0; i < updated.length; i++) {
        final m = updated[i];
        if (m.chatId == oldChatId) {
          updated[i] = ChatMessage(
            msgId: m.msgId,
            chatId: newChatId,
            senderId: m.senderId,
            recipientId: uid,
            groupId: m.groupId,
            kind: m.kind,
            text: m.text,
            localAudioPath: m.localAudioPath,
            durationMs: m.durationMs,
            timestamp: m.timestamp,
          );
          changed = true;
        }
      }
      if (_unread.containsKey(oldChatId)) {
        final cnt = _unread.remove(oldChatId) ?? 0;
        _unread[newChatId] = (_unread[newChatId] ?? 0) + cnt;
        changed = true;
      }
      if (_archivedChats.remove(oldChatId)) {
        _archivedChats.add(newChatId);
        changed = true;
      }
    }

    if (changed) {
      if (mounted) {
        setState(() => _messages = updated);
      }
      _messagesNotifier.value = updated;
      await StorageService.saveMessages(updated);
    }
  }

  Future<void> _toggleStar(String msgId) async {
    setState(() {
      if (_starredIds.contains(msgId)) {
        _starredIds.remove(msgId);
      } else {
        _starredIds.add(msgId);
      }
    });
    await StorageService.saveStarredIds(_starredIds);
  }

  Future<void> _appendMessage(
    ChatMessage msg, {
    bool incrementUnread = false,
  }) async {
    if (_messages.any((m) => m.msgId == msg.msgId)) return;
    final updated = [..._messages, msg];
    if (mounted) {
      setState(() {
        _messages = updated;
        if (incrementUnread) {
          _unread[msg.chatId] = (_unread[msg.chatId] ?? 0) + 1;
        }
      });
    }
    _messagesNotifier.value = updated;
    await StorageService.saveMessages(updated);
  }

  void _startVoiceCall(
    String peerId,
    String peerName, {
    bool video = false,
    String transport = 'direct',
  }) {
    setState(() {
      _callLogs.insert(
        0,
        _CallLogEntry(
          peerId: peerId,
          peerName: peerName,
          outgoing: true,
          timestamp: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    });
    void sendSignal(String type, Map<String, dynamic> payload) {
      if (transport == 'ble') {
        _ble.sendPacket(peerId, {'type': type, 'payload': payload});
      } else {
        _ws.send(type, payload);
      }
    }

    _webrtc.startCall(peerId, peerName, sendSignal, video: video);
  }

  Future<void> _openSetupDialog() async {
    final current = _profile;
    if (current == null) return;

    final nameCtrl = TextEditingController(text: current.username);
    final avatarCtrl = TextEditingController(text: current.avatar);
    final keyCtrl = TextEditingController(text: current.sharedKey);
    final urlCtrl = TextEditingController(text: current.serverUrl);

    final saved = await showDialog<UserProfile>(
      context: context,
      barrierDismissible: current.onboarded,
      builder: (ctx) => AlertDialog(
        title: const Text('Profile & Connection'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Connect to your LAN Messenger server on WiFi or use the Bluetooth tab for direct P2P.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'ID: ${current.id}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: current.id));
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(content: Text('UUID copied')),
                      );
                    },
                  ),
                ],
              ),
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: avatarCtrl,
                decoration: const InputDecoration(
                  labelText: 'Avatar Initials (optional)',
                ),
              ),
              const SizedBox(height: 8),
              StatefulBuilder(
                builder: (ctx, setKeyState) {
                  var obscureKey = true;
                  return StatefulBuilder(
                    builder: (_, setLocal) => TextField(
                      controller: keyCtrl,
                      obscureText: obscureKey,
                      decoration: InputDecoration(
                        labelText: 'Shared AES-GCM Passphrase',
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscureKey
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setLocal(() => obscureKey = !obscureKey),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: 'LAN Server URL',
                  hintText: 'http://192.168.1.50:3000',
                ),
              ),
              if (_mdnsServers.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Text(
                  'Discovered on WiFi (tap to use):',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                for (final s in _mdnsServers)
                  ActionChip(
                    avatar: const Icon(Icons.wifi, size: 16),
                    label: Text(
                      '${s.name} (${s.url})',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    onPressed: () => urlCtrl.text = s.url,
                  ),
              ],
            ],
          ),
        ),
        actions: [
          if (current.onboarded)
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF00A884),
            ),
            onPressed: () {
              if (nameCtrl.text.trim().isEmpty || keyCtrl.text.trim().isEmpty) {
                return;
              }
              Navigator.pop(
                ctx,
                current.copyWith(
                  username: nameCtrl.text.trim(),
                  avatar: avatarCtrl.text.trim(),
                  sharedKey: keyCtrl.text,
                  serverUrl: urlCtrl.text.trim(),
                  onboarded: true,
                ),
              );
            },
            child: const Text('Save & Connect'),
          ),
        ],
      ),
    );

    if (saved != null) {
      await StorageService.saveProfile(saved);
      if (mounted) setState(() => _profile = saved);
      _connectWs(saved);
      _ble.startMesh(saved.id, saved.username);
    }
  }

  Future<void> _openGroupDialog() async {
    final nameCtrl = TextEditingController();
    final selected = <String>{};

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: const Text('New Group'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Group Subject'),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 180,
                  child: _peers.isEmpty
                      ? const Center(
                          child: Text('No LAN peers discovered yet.'),
                        )
                      : ListView.builder(
                          itemCount: _peers.length,
                          itemBuilder: (_, i) {
                            final peer = _peers[i];
                            final checked = selected.contains(peer.id);
                            return CheckboxListTile(
                              value: checked,
                              title: Text(peer.username),
                              subtitle: Text(
                                peer.online ? 'online' : 'offline',
                              ),
                              onChanged: (v) {
                                setModalState(() {
                                  if (v == true) {
                                    selected.add(peer.id);
                                  } else {
                                    selected.remove(peer.id);
                                  }
                                });
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF00A884),
              ),
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) return;
                _ws.send('group:create', {
                  'name': nameCtrl.text.trim(),
                  'memberIds': selected.toList(),
                });
                Navigator.pop(ctx);
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openDiscoveryDialog() async {
    final profile = _profile;
    if (profile == null) return;
    var scanning = true;
    var servers = List<DiscoveredServer>.from(_mdnsServers);
    StreamSubscription<List<DiscoveredServer>>? sub;
    var startedScan = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          if (!startedScan) {
            startedScan = true;
            sub = _mdns.servers.listen((list) {
              if (ctx.mounted) {
                setDlgState(() => servers = list);
              }
            });
            _mdns.scanNetwork().whenComplete(() {
              if (ctx.mounted) {
                setDlgState(() => scanning = false);
              }
            });
          }

          return AlertDialog(
            title: const Text('LAN Discovery'),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (scanning)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        const Icon(
                          Icons.check_circle,
                          size: 18,
                          color: Color(0xFF25D366),
                        ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          scanning
                              ? 'Searching Wi-Fi / LAN for MeshChat servers...'
                              : 'Found ${servers.length} server(s) on LAN',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (servers.isEmpty && !scanning)
                    const Text(
                      'No servers found on this Wi-Fi/LAN. Make sure the server is running on port 3000 or enable Host Local Server in Settings.',
                      style: TextStyle(fontSize: 12.5, color: Colors.grey),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: servers.length,
                        itemBuilder: (_, i) {
                          final s = servers[i];
                          final isCurrent =
                              WsService.toHttpUrl(profile.serverUrl) == s.url;
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.dns,
                              color: Color(0xFF00A884),
                            ),
                            title: Text(s.name),
                            subtitle: Text(s.url),
                            trailing: isCurrent
                                ? const Text(
                                    'Active',
                                    style: TextStyle(
                                      color: Color(0xFF25D366),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  )
                                : FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: const Color(0xFF00A884),
                                    ),
                                    onPressed: () async {
                                      final updated = profile.copyWith(
                                        serverUrl: s.url,
                                        onboarded: true,
                                      );
                                      await StorageService.saveProfile(updated);
                                      if (mounted) {
                                        setState(() => _profile = updated);
                                      }
                                      _connectWs(updated, serverChanged: true);
                                      if (ctx.mounted) {
                                        Navigator.pop(ctx);
                                      }
                                    },
                                    child: const Text('Connect'),
                                  ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: scanning
                    ? null
                    : () {
                        setDlgState(() => scanning = true);
                        _mdns.scanNetwork().whenComplete(() {
                          if (ctx.mounted) {
                            setDlgState(() => scanning = false);
                          }
                        });
                      },
                child: const Text('Rescan'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    await sub?.cancel();
  }

  void _openNewChatScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NewChatScreen(
          peers: _peers,
          onNewGroup: _openGroupDialog,
          onOpenBluetooth: () => setState(() => _navIndex = 2),
          onSelectPeer: (peer) {
            _openChat(
              transport: 'direct',
              id: peer.id,
              title: peer.username,
              subtitle: peer.online ? 'online' : 'offline',
              avatar: peer.avatar,
              canCall: peer.online,
            );
          },
        ),
      ),
    );
  }

  void _openSettingsPage() {
    if (_profile == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          profile: _profile!,
          isDark: widget.isDark,
          mdnsServers: _mdnsServers,
          connState: _connState,
          hostingLocal: _hostingLocal,
          localServerPort: _localServer.port,
          localServerUrls: _localServer.lanUrls,
          onToggleHostingLocal: (val) async {
            if (val) {
              await _startHostingLocalServer();
            } else {
              await _stopHostingLocalServer();
            }
          },
          onScanMdns: _mdns.scanNetwork,
          wallpaper: _wallpaper,
          privacy: _privacy,
          starredIds: _starredIds,
          messages: _messages,
          peers: _peers,
          groups: _groups,
          onToggleStar: _toggleStar,
          onWallpaperChanged: (val) async {
            await StorageService.saveWallpaper(val);
            if (mounted) {
              setState(() => _wallpaper = val);
            }
          },
          onPrivacyChanged: (val) async {
            await StorageService.savePrivacy(val);
            if (mounted) {
              setState(() => _privacy = val);
            }
            _ws.send('privacy:update', {
              'showOnline': val['showOnline'] != false,
            });
            await _applyDisappearingMessages(
              val['disappearing'] as String? ?? 'Off',
            );
          },
          onToggleTheme: widget.onToggleTheme,
          onOpenDiscovery: _openDiscoveryDialog,
          onOpenBluetooth: () => setState(() => _navIndex = 2),
          onSaveProfile: (updated) async {
            await StorageService.saveProfile(updated);
            final serverChanged = updated.serverUrl != _profile?.serverUrl;
            if (mounted) setState(() => _profile = updated);
            if (serverChanged) {
              _connectWs(updated, serverChanged: true);
            } else {
              _ws.send('profile:update', {
                'username': updated.username,
                'avatar': updated.avatar,
              });
            }
          },
        ),
      ),
    );
  }

  Future<void> _openChat({
    required String transport,
    required String id,
    required String title,
    String subtitle = '',
    String avatar = '',
    bool canCall = false,
    String? blePeerId,
  }) async {
    if (_privacy['appLock'] == true) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Chat Locked'),
          content: Text('Unlock to open "$title".'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF00A884),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Unlock'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final chatId = '$transport:$id';
    setState(() => _unread.remove(chatId));
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          profile: _profile!,
          ws: _ws,
          ble: _ble,
          transport: transport,
          targetId: id,
          blePeerId: blePeerId,
          title: title,
          subtitle: subtitle,
          avatar: avatar,
          canCall: canCall,
          wallpaper: _wallpaper,
          privacy: _privacy,
          starredIds: _starredIds,
          onToggleStar: _toggleStar,
          onWallpaperChanged: (val) async {
            await StorageService.saveWallpaper(val);
            if (mounted) {
              setState(() => _wallpaper = val);
            }
          },
          onStartCall: ({bool video = false}) =>
              _startVoiceCall(id, title, video: video, transport: transport),
          pollVotes: _pollVotes,
          onVotePoll: (pollId, idx) {
            setState(() {
              _pollVotes.putIfAbsent(pollId, () => {});
              _pollVotes[pollId]![_profile!.id] = idx;
            });
          },
          initialMessages: _messages.where((m) => m.chatId == chatId).toList(),
          messagesNotifier: _messagesNotifier,
          allPeers: _peers,
          allGroups: _groups,
          onDeleteMessage: (msgId) async {
            final updated = _messages.where((m) => m.msgId != msgId).toList();
            if (mounted) setState(() => _messages = updated);
            _messagesNotifier.value = updated;
            await StorageService.saveMessages(updated);
          },
          onForwardMessage: (targetChatType, targetId, contentText) async {
            final encrypted = await CryptoService.encryptText(contentText, _profile!.sharedKey);
            final newId = _uuid.v4();
            final now = DateTime.now().millisecondsSinceEpoch;
            final sentOverLan = _ws.send('chat:message', {
              'msgId': newId,
              'recipientId': targetChatType == 'direct' ? targetId : null,
              'groupId': targetChatType == 'group' ? targetId : null,
              ...encrypted,
              'timestamp': now,
            });
            if (!sentOverLan) {
              if (!_ble.isMeshActive) {
                await _ble.startMesh(_profile!.id, _profile!.username);
              }
              await _ble.sendPacket(targetId, {
                'type': 'chat:message',
                'payload': {
                  'msgId': newId,
                  'senderId': _profile!.id,
                  'senderUsername': _profile!.username,
                  'recipientId': targetChatType == 'direct' ? targetId : null,
                  'groupId': targetChatType == 'group' ? targetId : null,
                  'transport': 'ble',
                  ...encrypted,
                  'timestamp': now,
                },
              });
            }
            await _appendMessage(ChatMessage(
              msgId: newId,
              chatId: '$targetChatType:$targetId',
              senderId: _profile!.id,
              recipientId: targetChatType == 'direct' ? targetId : null,
              groupId: targetChatType == 'group' ? targetId : null,
              kind: 'text',
              text: contentText,
              timestamp: now,
            ));
          },
          onLocalMessage: (m) => _appendMessage(m),
        ),
      ),
    );
  }

  String _formatTime(int ts) {
    if (ts == 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  void dispose() {
    _wsMsgSub?.cancel();
    _wsStatusSub?.cancel();
    _blePeersSub?.cancel();
    _bleMsgSub?.cancel();
    _bleStatusSub?.cancel();
    _bleMeshStatsSub?.cancel();
    _bleToLanSub?.cancel();
    _mdnsSub?.cancel();
    _callSub?.cancel();
    _localServerSub?.cancel();
    _autoHostTimer?.cancel();
    _ws.dispose();
    _ble.dispose();
    _mdns.dispose();
    _localServer.dispose();
    _webrtc.dispose();
    _messagesNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final filteredGroups = _groups
        .where((g) => g.name.toLowerCase().contains(_search.toLowerCase()))
        .where(
          (g) => _chatFilter != 'Unread' || (_unread['group:${g.id}'] ?? 0) > 0,
        )
        .toList();
    final filteredPeers = _peers
        .where((p) => p.username.toLowerCase().contains(_search.toLowerCase()))
        .where((p) {
          if (_chatFilter == 'Groups') return false;
          if (_chatFilter == 'Unread') {
            return (_unread['direct:${p.id}'] ?? 0) > 0;
          }
          return true;
        })
        .toList();

    final lanColor = switch (_connState) {
      WsConnectionState.connected => const Color(0xFF25D366),
      WsConnectionState.connecting => Colors.amber,
      _ => Colors.redAccent,
    };

    final titleText = switch (_navIndex) {
      0 => 'MeshChat',
      1 => 'LAN Network',
      2 => 'Bluetooth Mesh',
      3 => 'Calls',
      _ => 'Settings',
    };

    final totalUnread = _unread.values.fold<int>(0, (sum, v) => sum + v);

    return Scaffold(
      extendBody: _navIndex == 4,
      appBar: _navIndex == 4
          ? null
          : AppBar(
              toolbarHeight: 56,
              backgroundColor: isDark ? const Color(0xFF0B141A) : Colors.white,
              surfaceTintColor: Colors.transparent,
              title: Text(
                titleText,
                style: TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: _navIndex == 0
                      ? (isDark ? Colors.white : const Color(0xFF1DAA61))
                      : null,
                ),
              ),
              actions: [
                IconButton(
                  icon: Icon(
                    isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                  ),
                  tooltip: isDark ? 'Light mode' : 'Dark mode',
                  onPressed: widget.onToggleTheme,
                ),
                PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'group') _openGroupDialog();
                    if (value == 'discovery') _openDiscoveryDialog();
                    if (value == 'settings') _openSettingsPage();
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'group', child: Text('New group')),
                    PopupMenuItem(
                      value: 'discovery',
                      child: Text('LAN discovery'),
                    ),
                    PopupMenuItem(value: 'settings', child: Text('Settings')),
                  ],
                ),
              ],
            ),
      body: IndexedStack(
        index: _navIndex,
        children: [
          _buildChatsBody(filteredGroups, filteredPeers, isDark),
          _buildLanBody(filteredPeers, lanColor),
          _buildBluetoothBody(),
          _buildCallsBody(),
          if (_profile != null)
            SettingsScreen(
              embedded: true,
              profile: _profile!,
              isDark: isDark,
              mdnsServers: _mdnsServers,
              connState: _connState,
              hostingLocal: _hostingLocal,
              localServerPort: _localServer.port,
              localServerUrls: _localServer.lanUrls,
              onToggleHostingLocal: (val) async {
                if (val) {
                  await _startHostingLocalServer();
                } else {
                  await _stopHostingLocalServer();
                }
              },
              onScanMdns: _mdns.scanNetwork,
              wallpaper: _wallpaper,
              privacy: _privacy,
              starredIds: _starredIds,
              messages: _messages,
              peers: _peers,
              groups: _groups,
              onToggleStar: _toggleStar,
              onWallpaperChanged: (val) async {
                await StorageService.saveWallpaper(val);
                if (mounted) {
                  setState(() => _wallpaper = val);
                }
              },
              onPrivacyChanged: (val) async {
                await StorageService.savePrivacy(val);
                if (mounted) {
                  setState(() => _privacy = val);
                }
                _ws.send('privacy:update', {
                  'showOnline': val['showOnline'] != false,
                });
                await _applyDisappearingMessages(
                  val['disappearing'] as String? ?? 'Off',
                );
              },
              onToggleTheme: widget.onToggleTheme,
              onOpenDiscovery: _openDiscoveryDialog,
              onOpenBluetooth: () => setState(() => _navIndex = 2),
              onSaveProfile: (updated) async {
                await StorageService.saveProfile(updated);
                final serverChanged = updated.serverUrl != _profile?.serverUrl;
                if (mounted) setState(() => _profile = updated);
                if (serverChanged) {
                  _connectWs(updated);
                } else {
                  _ws.send('profile:update', {
                    'username': updated.username,
                    'avatar': updated.avatar,
                  });
                }
              },
            )
          else
            const SizedBox.shrink(),
        ],
      ),
      floatingActionButton: _navIndex == 4
          ? null
          : FloatingActionButton(
              backgroundColor: const Color(0xFF25D366),
              foregroundColor: isDark ? const Color(0xFF0B141A) : Colors.white,
              elevation: 3,
              onPressed: () {
                if (_navIndex == 2) {
                  _ble.startScan();
                } else if (_navIndex == 1) {
                  _openDiscoveryDialog();
                } else {
                  _openNewChatScreen();
                }
              },
              child: Icon(
                _navIndex == 2
                    ? Icons.bluetooth_searching
                    : (_navIndex == 1 ? Icons.radar : Icons.add_comment_rounded),
              ),
            ),
      bottomNavigationBar: SafeArea(
        child: LiquidGlass(
          borderRadius: 32,
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: NavigationBar(
            height: 60,
            elevation: 0,
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            selectedIndex: _navIndex,
            indicatorColor: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : const Color(0xFFD8FDD2),
            onDestinationSelected: (idx) => setState(() => _navIndex = idx),
            destinations: [
              NavigationDestination(
                icon: Badge.count(
                  count: totalUnread,
                  isLabelVisible: totalUnread > 0,
                  backgroundColor: const Color(0xFF25D366),
                  textColor: Colors.white,
                  child: const Icon(Icons.chat_outlined),
                ),
                selectedIcon: Badge.count(
                  count: totalUnread,
                  isLabelVisible: totalUnread > 0,
                  backgroundColor: const Color(0xFF25D366),
                  textColor: Colors.white,
                  child: const Icon(Icons.chat, color: Color(0xFF25D366)),
                ),
                label: 'Chats',
              ),
              const NavigationDestination(
                icon: Icon(Icons.wifi_outlined),
                selectedIcon: Icon(Icons.wifi, color: Color(0xFF25D366)),
                label: 'LAN',
              ),
              const NavigationDestination(
                icon: Icon(Icons.bluetooth_outlined),
                selectedIcon: Icon(Icons.bluetooth, color: Color(0xFF25D366)),
                label: 'Bluetooth',
              ),
              const NavigationDestination(
                icon: Icon(Icons.call_outlined),
                selectedIcon: Icon(Icons.call, color: Color(0xFF25D366)),
                label: 'Calls',
              ),
              NavigationDestination(
                icon: ProfileAvatar(
                  avatar: _profile?.avatar ?? '',
                  fallbackName: _profile?.username ?? 'You',
                  radius: 12,
                ),
                selectedIcon: Container(
                  padding: const EdgeInsets.all(1.5),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xFF25D366),
                      width: 1.5,
                    ),
                  ),
                  child: ProfileAvatar(
                    avatar: _profile?.avatar ?? '',
                    fallbackName: _profile?.username ?? 'You',
                    radius: 12,
                  ),
                ),
                label: 'You',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVideoCallOverlay() {
    final mins = (_call.seconds ~/ 60).toString().padLeft(2, '0');
    final secs = (_call.seconds % 60).toString().padLeft(2, '0');
    return Positioned.fill(
      child: Material(
        color: const Color(0xFF0B141A),
        child: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                child: RTCVideoView(
                  _webrtc.remoteRenderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                ),
              ),
              Positioned(
                top: 16,
                left: 16,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    _call.status == CallStatus.calling
                        ? 'Calling ${_call.peerName ?? "Peer"}...'
                        : '${_call.peerName ?? "Peer"} • $mins:$secs',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 16,
                right: 16,
                width: 110,
                height: 155,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: RTCVideoView(
                    _webrtc.localRenderer,
                    mirror: true,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  ),
                ),
              ),
              Positioned(
                bottom: 24,
                left: 0,
                right: 0,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    FloatingActionButton(
                      heroTag: 'cam_switch',
                      backgroundColor: Colors.white24,
                      onPressed: _webrtc.switchCamera,
                      child: const Icon(
                        Icons.cameraswitch,
                        color: Colors.white,
                      ),
                    ),
                    FloatingActionButton(
                      heroTag: 'vid_mute',
                      backgroundColor: Colors.white24,
                      onPressed: _webrtc.toggleMute,
                      child: Icon(
                        _call.muted ? Icons.mic_off : Icons.mic,
                        color: Colors.white,
                      ),
                    ),
                    FloatingActionButton(
                      heroTag: 'vid_spk',
                      backgroundColor: Colors.white24,
                      onPressed: _webrtc.toggleSpeaker,
                      child: Icon(
                        _call.speakerOn ? Icons.volume_up : Icons.volume_down,
                        color: Colors.white,
                      ),
                    ),
                    FloatingActionButton(
                      heroTag: 'vid_end',
                      backgroundColor: Colors.red,
                      onPressed: () => _webrtc.endCall(_ws.send),
                      child: const Icon(Icons.call_end, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _syncCallOverlay() {
    if (!mounted) {
      return;
    }
    if (_call.status == CallStatus.idle) {
      _callOverlayEntry?.remove();
      _callOverlayEntry = null;
      return;
    }
    if (_callOverlayEntry != null) {
      _callOverlayEntry!.markNeedsBuild();
      return;
    }
    final overlay = Overlay.of(context, rootOverlay: true);
    _callOverlayEntry = OverlayEntry(
      builder: (_) {
        if (_call.status == CallStatus.idle) {
          return const SizedBox.shrink();
        }
        if (_call.video &&
            (_call.status == CallStatus.connected ||
                _call.status == CallStatus.calling)) {
          return _buildVideoCallOverlay();
        }
        return Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Material(
            color: const Color(0xFF008069),
            elevation: 8,
            child: SafeArea(
              bottom: false,
              child: _buildCallBanner(),
            ),
          ),
        );
      },
    );
    overlay.insert(_callOverlayEntry!);
  }

  Widget _buildCallBanner() {
    final mins = (_call.seconds ~/ 60).toString().padLeft(2, '0');
    final secs = (_call.seconds % 60).toString().padLeft(2, '0');
    final sub = switch (_call.status) {
      CallStatus.incoming => _call.video
          ? 'Incoming WebRTC video call...'
          : 'Incoming WebRTC voice call...',
      CallStatus.calling => 'Calling over LAN...',
      CallStatus.connected => 'Connected • $mins:$secs',
      CallStatus.idle => '',
    };

    final callPeerAvatar = _peers
        .where((p) => p.id == _call.peerId)
        .map((p) => p.avatar)
        .firstOrNull ??
        '';
    return Container(
      color: const Color(0xFF008069),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          ProfileAvatar(
            avatar: callPeerAvatar,
            fallbackName: _call.peerName ?? 'LAN Peer',
            radius: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _call.peerName ?? 'LAN Peer',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  sub,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          if (_call.status == CallStatus.incoming)
            IconButton(
              icon: const Icon(Icons.call, color: Color(0xFF25D366)),
              onPressed: () => _webrtc.acceptIncomingCall(_ws.send),
            ),
          if (_call.status == CallStatus.connected) ...[
            IconButton(
              icon: Icon(
                _call.muted ? Icons.mic_off : Icons.mic,
                color: Colors.white,
              ),
              onPressed: _webrtc.toggleMute,
            ),
            IconButton(
              icon: Icon(
                _call.speakerOn ? Icons.volume_up : Icons.volume_down,
                color: Colors.white,
              ),
              onPressed: _webrtc.toggleSpeaker,
            ),
          ],
          IconButton(
            icon: const Icon(Icons.call_end, color: Colors.redAccent),
            onPressed: () => _webrtc.endCall(_ws.send),
          ),
        ],
      ),
    );
  }

  Widget _buildChatsBody(
    List<ChatGroup> groups,
    List<LanPeer> peers,
    bool isDark,
  ) {
    final pillBg = isDark ? const Color(0xFF202C33) : const Color(0xFFF0F2F5);
    final chattedIds = <String>{for (final m in _messages) m.chatId};
    bool matchesArchive(String cid) =>
        _showArchived ? _archivedChats.contains(cid) : !_archivedChats.contains(cid);
    final chattedGroups = groups
        .where((g) => chattedIds.contains('group:${g.id}') && matchesArchive('group:${g.id}'))
        .toList();
    final chattedPeers = peers
        .where((p) => chattedIds.contains('direct:${p.id}') && matchesArchive('direct:${p.id}'))
        .toList();
    final bleChatIds = <String>{
      for (final m in _messages)
        if (m.chatId.startsWith('ble:')) m.chatId,
    }.where((cid) {
      if (!matchesArchive(cid)) return false;
      if (_chatFilter == 'Groups') return false;
      if (_chatFilter == 'Unread') return (_unread[cid] ?? 0) > 0;
      if (_search.isEmpty) return true;
      final id = cid.substring(4);
      final name = id == 'mesh'
          ? 'Bluetooth Mesh Broadcast'
          : (_blePeers.where((b) => b.id == id).map((b) => b.name).firstOrNull ??
              'Bluetooth Peer');
      return name.toLowerCase().contains(_search.toLowerCase());
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
          child: Container(
            height: 42,
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(24),
            ),
            child: TextField(
              decoration: const InputDecoration(
                hintText: 'Search...',
                prefixIcon: Icon(Icons.search, size: 20),
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 10),
              ),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
        ),
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            children: [
              for (final f in ['All', 'Unread', 'Groups'])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(f, style: const TextStyle(fontSize: 12.5)),
                    selected: _chatFilter == f,
                    selectedColor: isDark
                        ? const Color(0xFF103529)
                        : const Color(0xFFD8FDD2),
                    side: BorderSide.none,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    onSelected: (_) => setState(() => _chatFilter = f),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: (chattedGroups.isEmpty &&
                  chattedPeers.isEmpty &&
                  bleChatIds.isEmpty)
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.chat_bubble_outline,
                          size: 52,
                          color: Color(0xFF00A884),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Start chatting on LAN or Bluetooth',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Configure your LAN Server URL in Settings or tap the Bluetooth tab to connect directly to nearby devices.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13.5, color: Colors.grey),
                        ),
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF00A884),
                          ),
                          onPressed: _openSetupDialog,
                          icon: const Icon(Icons.settings),
                          label: const Text('Setup Connection'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  children: [
                    if (!_showArchived && _archivedChats.isNotEmpty)
                      ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: Colors.transparent,
                          child: Icon(
                            Icons.archive_outlined,
                            color: Color(0xFF00A884),
                          ),
                        ),
                        title: const Text(
                          'Archived',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        trailing: Text(
                          '${_archivedChats.length}',
                          style: const TextStyle(
                            color: Color(0xFF00A884),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        onTap: () => setState(() => _showArchived = true),
                      )
                    else if (_showArchived)
                      ListTile(
                        leading: const Icon(Icons.arrow_back),
                        title: const Text(
                          'Back to Chats',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        onTap: () => setState(() => _showArchived = false),
                      ),
                    for (final g in chattedGroups)
                      _buildWhatsAppTile(
                        chatId: 'group:${g.id}',
                        title: g.name,
                        fallbackSub: _typing[g.id] != null
                            ? 'Someone is typing...'
                            : '${g.memberIds.length} members',
                        isGroup: true,
                        isOnline: true,
                        avatarText: g.avatar,
                        onTap: () => _openChat(
                          transport: 'group',
                          id: g.id,
                          title: g.name,
                          subtitle: '${g.memberIds.length} members',
                          avatar: g.avatar,
                        ),
                      ),
                    for (final p in chattedPeers)
                      _buildWhatsAppTile(
                        chatId: 'direct:${p.id}',
                        title: p.username,
                        fallbackSub: _typing[p.id] != null
                            ? 'typing...'
                            : (p.online ? 'Online on LAN' : 'Offline (queued)'),
                        isGroup: false,
                        isOnline: p.online,
                        avatarText: p.avatar,
                        onTap: () => _openChat(
                          transport: 'direct',
                          id: p.id,
                          title: p.username,
                          subtitle: p.online ? 'online' : 'offline',
                          avatar: p.avatar,
                          canCall: p.online,
                          blePeerId: _ble.bleIdForUserUuid(p.id),
                        ),
                      ),
                    for (final cid in bleChatIds) ...[
                      () {
                        final id = cid.substring(4);
                        final isMesh = id == 'mesh';
                        final peer = _blePeers
                            .where((b) => b.id == id)
                            .firstOrNull;
                        final title = isMesh
                            ? 'Bluetooth Mesh Broadcast'
                            : (peer?.name ?? 'Bluetooth Peer');
                        final peerConnected = peer?.device?.isConnected ?? false;
                        return _buildWhatsAppTile(
                          chatId: cid,
                          title: title,
                          fallbackSub: isMesh
                              ? 'BLE Mesh Multi-Hop'
                              : (peerConnected
                                  ? 'Connected over Bluetooth'
                                  : 'Bluetooth P2P'),
                          isGroup: isMesh,
                          isOnline: isMesh
                              ? _meshStats.active
                              : peerConnected,
                          onTap: () => _openChat(
                            transport: 'ble',
                            id: id,
                            title: title,
                            subtitle: isMesh
                                ? 'BLE Mesh'
                                : (peerConnected
                                    ? 'Bluetooth Connected'
                                    : 'Bluetooth'),
                          ),
                        );
                      }(),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildLanBody(List<LanPeer> peers, Color lanColor) {
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              Icon(Icons.circle, size: 10, color: lanColor),
              const SizedBox(width: 8),
              Text(
                'LAN PEERS (${peers.length})',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.grey,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _openSettingsPage,
                icon: const Icon(Icons.settings_outlined, size: 16),
                label: const Text('LAN Settings'),
              ),
            ],
          ),
        ),
        if (peers.isEmpty)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              children: [
                const Icon(
                  Icons.wifi_find,
                  size: 48,
                  color: Color(0xFF00A884),
                ),
                const SizedBox(height: 12),
                const Text(
                  'No LAN peers online yet.',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Manage server URL, mDNS discovery, or Host Local Server in Settings.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF00A884),
                  ),
                  onPressed: _openSettingsPage,
                  icon: const Icon(Icons.settings),
                  label: const Text('Open LAN Settings'),
                ),
              ],
            ),
          )
        else
          for (final p in peers)
            _buildWhatsAppTile(
              chatId: 'direct:${p.id}',
              title: p.username,
              fallbackSub: p.online ? 'Online on WiFi/LAN' : 'Offline',
              isGroup: false,
              isOnline: p.online,
              avatarText: p.avatar,
              onTap: () => _openChat(
                transport: 'direct',
                id: p.id,
                title: p.username,
                subtitle: p.online ? 'online' : 'offline',
                avatar: p.avatar,
                canCall: p.online,
              ),
            ),
      ],
    );
  }

  Widget _buildBluetoothBody() {
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.hub, color: Color(0xFF00A884)),
          title: const Text('BLE Mesh Network (Meshtastic / Bitchat)'),
          subtitle: Text(_bleStatus),
          value: _meshStats.active,
          onChanged: (val) async {
            if (val) {
              await _ble.startMesh(
                _profile?.id ?? '',
                _profile?.username ?? 'Peer',
              );
            } else {
              await _ble.stopMesh();
            }
            if (mounted) setState(() {});
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: Card(
            elevation: 0,
            color: const Color(0xFF00A884).withValues(alpha: 0.10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  Column(
                    children: [
                      Text(
                        '${_meshStats.connectedNeighbors}',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text(
                        'Linked',
                        style: TextStyle(fontSize: 11.5, color: Colors.grey),
                      ),
                    ],
                  ),
                  Column(
                    children: [
                      Text(
                        '${_meshStats.discoveredNodes}',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text(
                        'Mesh Nodes',
                        style: TextStyle(fontSize: 11.5, color: Colors.grey),
                      ),
                    ],
                  ),
                  Column(
                    children: [
                      Text(
                        '${_meshStats.relayedPackets}',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Text(
                        'Relayed Hops',
                        style: TextStyle(fontSize: 11.5, color: Colors.grey),
                      ),
                    ],
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00A884),
                    ),
                    onPressed: () {
                      _openChat(
                        transport: 'ble',
                        id: 'mesh',
                        title: 'Bluetooth Mesh Broadcast',
                        subtitle: 'Multi-hop P2P • up to 5 hops',
                      );
                    },
                    icon: const Icon(Icons.forum, size: 16),
                    label: const Text('Mesh Chat'),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _blePeers.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.bluetooth_searching,
                        size: 52,
                        color: Color(0xFF00A884),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Tap scan to discover nearby Bluetooth devices',
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF00A884),
                        ),
                        onPressed: () => _ble.startScan(),
                        icon: const Icon(Icons.search),
                        label: const Text('Scan Bluetooth'),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  itemCount: _blePeers.length,
                  itemBuilder: (_, i) {
                    final bp = _blePeers[i];
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor: bp.isMessengerApp
                            ? const Color(0xFF00A884)
                            : Colors.blueGrey,
                        foregroundColor: Colors.white,
                        child: Icon(
                          bp.isMessengerApp ? Icons.chat : Icons.bluetooth,
                        ),
                      ),
                      title: Text(
                        bp.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        bp.isMessengerApp
                            ? 'LAN Messenger Peer • ${bp.rssi} dBm'
                            : 'Bluetooth Device • ${bp.rssi} dBm',
                      ),
                      trailing: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF00A884),
                        ),
                        onPressed: () async {
                          final ok = await _ble.connectPeer(bp);
                          if (!mounted) return;
                          if (ok || _ble.isMeshActive) {
                            final matchedUuid = bp.userUuid ??
                                _ble.userUuidForBlePeer(bp.id) ??
                                _peers
                                    .where(
                                      (lp) =>
                                          lp.username.toLowerCase() ==
                                          bp.name.toLowerCase(),
                                    )
                                    .map((lp) => lp.id)
                                    .firstOrNull;
                            if (matchedUuid != null && matchedUuid.isNotEmpty) {
                              final lanPeer = _peers
                                  .where((lp) => lp.id == matchedUuid)
                                  .firstOrNull;
                              _openChat(
                                transport: 'direct',
                                id: matchedUuid,
                                title: lanPeer?.username ?? bp.name,
                                subtitle: 'Bluetooth P2P',
                                avatar: lanPeer?.avatar ?? '',
                                canCall: lanPeer?.online ?? false,
                                blePeerId: bp.id,
                              );
                            } else {
                              _openChat(
                                transport: 'ble',
                                id: bp.id,
                                title: bp.name,
                                subtitle: 'Bluetooth P2P',
                                canCall: false,
                                blePeerId: bp.id,
                              );
                            }
                          }
                        },
                        child: const Text('Chat'),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildCallsBody() {
    final onlinePeers = _peers.where((p) => p.online).toList();
    return ListView(
      children: [
        if (onlinePeers.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              'ONLINE FOR VOICE CALL',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Colors.grey,
              ),
            ),
          ),
          for (final p in onlinePeers)
            ListTile(
              leading: ProfileAvatar(
                avatar: p.avatar,
                fallbackName: p.username,
                radius: 22,
              ),
              title: Text(
                p.username,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: const Text('WebRTC LAN Audio'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.videocam, color: Color(0xFF00A884)),
                    onPressed: () =>
                        _startVoiceCall(p.id, p.username, video: true),
                  ),
                  IconButton(
                    icon: const Icon(Icons.call, color: Color(0xFF00A884)),
                    onPressed: () => _startVoiceCall(p.id, p.username),
                  ),
                ],
              ),
            ),
          const Divider(height: 1),
        ],
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            'RECENT CALLS',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: Colors.grey,
            ),
          ),
        ),
        if (_callLogs.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: Text(
                'No calls yet. Tap a phone icon to start a LAN voice call.',
              ),
            ),
          )
        else
          for (final c in _callLogs)
            ListTile(
              leading: ProfileAvatar(
                avatar: _peers
                        .where((p) => p.id == c.peerId)
                        .map((p) => p.avatar)
                        .firstOrNull ??
                    '',
                fallbackName: c.peerName,
                radius: 22,
              ),
              title: Text(
                c.peerName,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Row(
                children: [
                  Icon(
                    c.outgoing ? Icons.call_made : Icons.call_received,
                    size: 14,
                    color: const Color(0xFF25D366),
                  ),
                  const SizedBox(width: 4),
                  Text(_formatTime(c.timestamp)),
                ],
              ),
              trailing: IconButton(
                icon: const Icon(Icons.call, color: Color(0xFF00A884)),
                onPressed: () => _startVoiceCall(c.peerId, c.peerName),
              ),
            ),
      ],
    );
  }

  String _formatMessagePreview(ChatMessage msg) {
    if (msg.kind == 'voice') return '🎤 Voice message';
    if (msg.text.startsWith('{"__lmType":')) {
      try {
        final rich = jsonDecode(msg.text) as Map<String, dynamic>;
        return switch (rich['__lmType']) {
          'photo' => '📷 Photo',
          'document' => '📄 ${rich['name'] ?? 'Document'}',
          'location' => '📍 Location',
          'poll' => '📊 ${rich['question'] ?? 'Poll'}',
          'contact' => '👤 ${rich['name'] ?? 'Contact'}',
          'event' => '📅 ${rich['title'] ?? 'Event'}',
          'sticker' => '${rich['emoji'] ?? '😊'} Sticker',
          _ => msg.text,
        };
      } catch (_) {}
    }
    return msg.text;
  }

  Future<void> _showChatOptionsSheet(String chatId, String title) async {
    final isArchived = _archivedChats.contains(chatId);
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                isArchived ? Icons.unarchive_outlined : Icons.archive_outlined,
              ),
              title: Text(isArchived ? 'Unarchive "$title"' : 'Archive "$title"'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  if (isArchived) {
                    _archivedChats.remove(chatId);
                  } else {
                    _archivedChats.add(chatId);
                  }
                });
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: Text(
                'Delete "$title"',
                style: const TextStyle(color: Colors.red),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                final updated = _messages
                    .where((m) => m.chatId != chatId)
                    .toList();
                setState(() {
                  _messages = updated;
                  _unread.remove(chatId);
                  _archivedChats.remove(chatId);
                });
                _messagesNotifier.value = updated;
                await StorageService.saveMessages(updated);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWhatsAppTile({
    required String chatId,
    required String title,
    required String fallbackSub,
    required bool isGroup,
    required bool isOnline,
    String avatarText = '',
    required VoidCallback onTap,
  }) {
    final unread = _unread[chatId] ?? 0;
    final lastMsg = _messages.where((m) => m.chatId == chatId).lastOrNull;
    final hidePreviews = _privacy['hidePreviews'] == true;
    final readReceipts = _privacy['readReceipts'] != false;
    final preview = lastMsg == null
        ? fallbackSub
        : (hidePreviews ? 'Message hidden' : _formatMessagePreview(lastMsg));
    final isMine = lastMsg != null && lastMsg.senderId == _profile?.id;

    return ListTile(
      onTap: onTap,
      onLongPress: () => _showChatOptionsSheet(chatId, title),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      leading: Stack(
        children: [
          CircleAvatar(
            radius: 25,
            backgroundColor: isGroup
                ? const Color(0xFF008069)
                : const Color(0xFF128C7E),
            foregroundColor: Colors.white,
            child: isGroup
                ? const Icon(Icons.group, size: 25)
                : ProfileAvatar(
                    avatar: avatarText,
                    fallbackName: title,
                    radius: 25,
                  ),
          ),
          if (!isGroup)
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: 13,
                height: 13,
                decoration: BoxDecoration(
                  color: isOnline ? const Color(0xFF25D366) : Colors.grey,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    width: 2,
                  ),
                ),
              ),
            ),
        ],
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (lastMsg != null)
            Text(
              _formatTime(lastMsg.timestamp),
              style: TextStyle(
                fontSize: 12,
                color: unread > 0 ? const Color(0xFF25D366) : Colors.grey,
              ),
            ),
        ],
      ),
      subtitle: Row(
        children: [
          if (isMine)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(
                Icons.done_all,
                size: 16,
                color: readReceipts ? const Color(0xFF53BDEB) : Colors.grey,
              ),
            ),
          Expanded(
            child: Text(
              preview,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, color: Colors.grey),
            ),
          ),
          if (unread > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF25D366),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '$unread',
                style: const TextStyle(
                  fontSize: 11,
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DoodlePainter extends CustomPainter {
  final bool isDark;
  _DoodlePainter(this.isDark);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.03)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    const step = 44.0;
    for (double y = 0; y < size.height; y += step) {
      for (double x = 0; x < size.width; x += step) {
        canvas.drawCircle(Offset(x + 12, y + 12), 5, paint);
        canvas.drawRect(Rect.fromLTWH(x + 26, y + 24, 8, 8), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DoodlePainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

class ChatScreen extends StatefulWidget {
  final UserProfile profile;
  final WsService ws;
  final BleService ble;
  final String transport;
  final String targetId;
  final String? blePeerId;
  final String title;
  final String subtitle;
  final String avatar;
  final bool canCall;
  final void Function({bool video})? onStartCall;
  final Map<String, Map<String, int>> pollVotes;
  final void Function(String pollId, int optionIndex)? onVotePoll;
  final List<ChatMessage> initialMessages;
  final ValueNotifier<List<ChatMessage>>? messagesNotifier;
  final List<LanPeer> allPeers;
  final List<ChatGroup> allGroups;
  final Future<void> Function(String msgId)? onDeleteMessage;
  final Future<void> Function(String targetType, String targetId, String contentText)? onForwardMessage;
  final Future<void> Function(ChatMessage) onLocalMessage;
  final String wallpaper;
  final Map<String, dynamic> privacy;
  final Set<String> starredIds;
  final Future<void> Function(String)? onToggleStar;
  final Future<void> Function(String)? onWallpaperChanged;

  const ChatScreen({
    super.key,
    required this.profile,
    required this.ws,
    required this.ble,
    required this.transport,
    required this.targetId,
    this.blePeerId,
    required this.title,
    required this.subtitle,
    this.avatar = '',
    this.canCall = false,
    this.onStartCall,
    this.pollVotes = const {},
    this.onVotePoll,
    required this.initialMessages,
    this.messagesNotifier,
    this.allPeers = const [],
    this.allGroups = const [],
    this.onDeleteMessage,
    this.onForwardMessage,
    required this.onLocalMessage,
    this.wallpaper = 'default',
    this.privacy = const {},
    this.starredIds = const {},
    this.onToggleStar,
    this.onWallpaperChanged,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _textCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _recorder = AudioRecorder();
  final _player = AudioPlayer();
  final _picker = ImagePicker();
  final _uuid = const Uuid();

  static const _stickers = [
    '🎉',
    '❤️',
    '😂',
    '🔥',
    '👍',
    '🥳',
    '🚀',
    '😎',
    '🙏',
    '💯',
    '🤩',
    '🫶',
  ];

  late List<ChatMessage> _messages;
  late Map<String, Map<String, int>> _localPollVotes;
  late String _wallpaper;
  bool _isRecording = false;
  bool _isStartingRecord = false;
  bool _isStoppingRecord = false;
  bool _showStickers = false;
  DateTime? _recordStart;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  Timer? _typingTimer;
  String? _playingId;
  ChatMessage? _replyingTo;
  final Set<String> _starredIds = {};
  final Set<String> _rsvpGoing = {};
  Duration _playPos = Duration.zero;
  Duration _playDur = Duration.zero;
  StreamSubscription? _posSub;
  StreamSubscription? _durSub;
  StreamSubscription? _completeSub;

  String get _chatId {
    if (widget.transport == 'ble' && widget.targetId != 'mesh') {
      final uid = widget.ble.userUuidForBlePeer(widget.targetId);
      if (uid != null && uid.isNotEmpty) {
        return 'direct:$uid';
      }
    }
    return '${widget.transport}:${widget.targetId}';
  }

  @override
  void initState() {
    super.initState();
    _messages = List.of(widget.initialMessages);
    _localPollVotes = Map.of(widget.pollVotes);
    _wallpaper = widget.wallpaper;
    _starredIds.addAll(widget.starredIds);
    widget.messagesNotifier?.addListener(_onMessagesNotifierChanged);
    _posSub = _player.onPositionChanged.listen((pos) {
      if (mounted && _playingId != null) setState(() => _playPos = pos);
    });
    _durSub = _player.onDurationChanged.listen((dur) {
      if (mounted && _playingId != null) setState(() => _playDur = dur);
    });
    _completeSub = _player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playingId = null;
          _playPos = Duration.zero;
        });
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _onMessagesNotifierChanged() {
    final all = widget.messagesNotifier?.value;
    if (all == null || !mounted) return;
    final filtered = all.where((m) => m.chatId == _chatId).toList();
    final grew = filtered.length > _messages.length;
    setState(() => _messages = filtered);
    if (grew) _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      if (_scrollCtrl.offset > 0) {
        _scrollCtrl.animateTo(
          0.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendEncryptedPayload(
    String text, {
    bool saveLocally = true,
  }) async {
    final encrypted = await CryptoService.encryptText(
      text,
      widget.profile.sharedKey,
    );
    final msgId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;

    if (widget.transport == 'ble') {
      if (!widget.ble.isMeshActive) {
        await widget.ble.startMesh(widget.profile.id, widget.profile.username);
      }
      await widget.ble.sendPacket(
        widget.targetId,
        {
          'type': 'chat:message',
          'payload': {
            'msgId': msgId,
            'senderId': widget.profile.id,
            'senderUsername': widget.profile.username,
            'transport': 'ble',
            if (widget.targetId == 'mesh') 'meshRoom': true,
            ...encrypted,
            'timestamp': now,
          },
        },
        forceBroadcastTarget: true,
      );
    } else {
      final sentOverLan = widget.ws.send('chat:message', {
        'msgId': msgId,
        'recipientId': widget.transport == 'direct' ? widget.targetId : null,
        'groupId': widget.transport == 'group' ? widget.targetId : null,
        ...encrypted,
        'timestamp': now,
      });
      if (!sentOverLan) {
        if (!widget.ble.isMeshActive) {
          await widget.ble.startMesh(widget.profile.id, widget.profile.username);
        }
        final bleTarget = widget.blePeerId ??
            widget.ble.bleIdForUserUuid(widget.targetId) ??
            widget.targetId;
        await widget.ble.sendPacket(
          bleTarget,
          {
            'type': 'chat:message',
            'payload': {
              'msgId': msgId,
              'senderId': widget.profile.id,
              'senderUsername': widget.profile.username,
              'recipientId': widget.transport == 'direct'
                  ? widget.targetId
                  : null,
              'groupId': widget.transport == 'group' ? widget.targetId : null,
              'transport': 'ble',
              ...encrypted,
              'timestamp': now,
            },
          },
          forceBroadcastTarget: true,
        );
      }
    }

    if (saveLocally) {
      final msg = ChatMessage(
        msgId: msgId,
        chatId: _chatId,
        senderId: widget.profile.id,
        recipientId: widget.transport == 'direct' ? widget.targetId : null,
        groupId: widget.transport == 'group' ? widget.targetId : null,
        kind: 'text',
        text: text,
        timestamp: now,
      );
      await widget.onLocalMessage(msg);
      if (mounted) {
        if (!_messages.any((m) => m.msgId == msg.msgId)) {
          setState(() => _messages.add(msg));
        }
        _scrollToBottom();
      }
    }
  }

  Future<void> _sendText() async {
    final text = _textCtrl.text.trim();
    if (text.isEmpty) return;
    _textCtrl.clear();
    _sendTyping(false);
    final reply = _replyingTo;
    if (reply != null) {
      setState(() => _replyingTo = null);
      final quoted = reply.kind == 'voice'
          ? '🎤 Voice message'
          : (reply.text.startsWith('{"__lmType":') ? '📎 Attachment' : reply.text);
      await _sendEncryptedPayload(jsonEncode({
        '__lmType': 'reply',
        'replyText': quoted,
        'text': text,
      }));
      return;
    }
    await _sendEncryptedPayload(text);
  }

  Future<void> _sendPhoto(ImageSource source) async {
    try {
      final file = await _picker.pickImage(
        source: source,
        maxWidth: 900,
        maxHeight: 900,
        imageQuality: 76,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final dataUrl = 'data:image/jpeg;base64,${base64Encode(bytes)}';
      await _sendEncryptedPayload(
        jsonEncode({
          '__lmType': 'photo',
          'dataUrl': dataUrl,
          'name': file.name,
        }),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Photo error: $e')));
    }
  }

  Future<void> _sendDocument() async {
    try {
      final files = await FilePicker.pickFiles();
      if (files.isEmpty) return;
      final f = files.first;
      if (f.path == null) return;
      final bytes = await File(f.path!).readAsBytes();
      if (bytes.length > 6 * 1024 * 1024) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please pick a document under 6 MB.')),
        );
        return;
      }
      await _sendEncryptedPayload(
        jsonEncode({
          '__lmType': 'document',
          'name': f.name,
          'size': bytes.length,
          'dataUrl':
              'data:application/octet-stream;base64,${base64Encode(bytes)}',
        }),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Document error: $e')));
    }
  }

  Future<void> _sendLocation() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Location permission denied')),
        );
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      await _sendEncryptedPayload(
        jsonEncode({
          '__lmType': 'location',
          'lat': pos.latitude,
          'lng': pos.longitude,
          'label': 'Shared Location',
        }),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Location error: $e')));
    }
  }

  Future<void> _openPollDialog() async {
    final qCtrl = TextEditingController();
    final optCtrl = TextEditingController(text: 'Yes, No');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create Poll'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: qCtrl,
              decoration: const InputDecoration(labelText: 'Question'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: optCtrl,
              decoration: const InputDecoration(
                labelText: 'Options (comma separated)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF00A884),
            ),
            onPressed: () async {
              final opts = optCtrl.text
                  .split(',')
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList();
              if (qCtrl.text.trim().isEmpty || opts.length < 2) return;
              Navigator.pop(ctx);
              await _sendEncryptedPayload(
                jsonEncode({
                  '__lmType': 'poll',
                  'pollId': _uuid.v4(),
                  'question': qCtrl.text.trim(),
                  'options': opts,
                }),
              );
            },
            child: const Text('Send Poll'),
          ),
        ],
      ),
    );
  }

  Future<void> _openContactDialog() async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Share Contact'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: phoneCtrl,
              decoration: const InputDecoration(labelText: 'Phone or UUID'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF00A884),
            ),
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty) return;
              Navigator.pop(ctx);
              await _sendEncryptedPayload(
                jsonEncode({
                  '__lmType': 'contact',
                  'name': nameCtrl.text.trim(),
                  'phone': phoneCtrl.text.trim().isEmpty
                      ? 'LAN Peer'
                      : phoneCtrl.text.trim(),
                }),
              );
            },
            child: const Text('Send'),
          ),
        ],
      ),
    );
  }

  Future<void> _openEventDialog() async {
    final titleCtrl = TextEditingController();
    final whenCtrl = TextEditingController();
    final whereCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create Event'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: 'Event Title'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: whenCtrl,
              decoration: const InputDecoration(labelText: 'Date & Time'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: whereCtrl,
              decoration: const InputDecoration(
                labelText: 'Location (optional)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF00A884),
            ),
            onPressed: () async {
              if (titleCtrl.text.trim().isEmpty) return;
              Navigator.pop(ctx);
              await _sendEncryptedPayload(
                jsonEncode({
                  '__lmType': 'event',
                  'title': titleCtrl.text.trim(),
                  'when': whenCtrl.text.trim().isEmpty
                      ? 'Today'
                      : whenCtrl.text.trim(),
                  'where': whereCtrl.text.trim(),
                }),
              );
            },
            child: const Text('Send Event'),
          ),
        ],
      ),
    );
  }

  void _openAttachmentSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
          child: Wrap(
            spacing: 20,
            runSpacing: 16,
            alignment: WrapAlignment.spaceEvenly,
            children: [
              _attachItem(
                ctx,
                Icons.insert_drive_file,
                Colors.deepPurple,
                'Document',
                _sendDocument,
              ),
              _attachItem(
                ctx,
                Icons.camera_alt,
                Colors.pink,
                'Camera',
                () => _sendPhoto(ImageSource.camera),
              ),
              _attachItem(
                ctx,
                Icons.photo,
                Colors.purple,
                'Gallery',
                () => _sendPhoto(ImageSource.gallery),
              ),
              _attachItem(
                ctx,
                Icons.location_on,
                Colors.green,
                'Location',
                _sendLocation,
              ),
              _attachItem(
                ctx,
                Icons.poll,
                Colors.amber.shade700,
                'Poll',
                _openPollDialog,
              ),
              _attachItem(
                ctx,
                Icons.person,
                Colors.blue,
                'Contact',
                _openContactDialog,
              ),
              _attachItem(
                ctx,
                Icons.event,
                Colors.redAccent,
                'Event',
                _openEventDialog,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _attachItem(
    BuildContext ctx,
    IconData icon,
    Color color,
    String label,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: () {
        Navigator.pop(ctx);
        onTap();
      },
      child: SizedBox(
        width: 72,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 26,
              backgroundColor: color,
              child: Icon(icon, color: Colors.white),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: const TextStyle(fontSize: 12),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  void _openForwardSheet(String contentText) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text('Forward to...', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
            for (final g in widget.allGroups)
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFF008069),
                  foregroundColor: Colors.white,
                  child: Icon(Icons.group),
                ),
                title: Text(g.name),
                onTap: () async {
                  Navigator.pop(ctx);
                  await widget.onForwardMessage?.call('group', g.id, contentText);
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Forwarded to ${g.name}')),
                  );
                },
              ),
            for (final p in widget.allPeers)
              ListTile(
                leading: ProfileAvatar(avatar: p.avatar, fallbackName: p.username, radius: 20),
                title: Text(p.username),
                subtitle: Text(p.online ? 'online' : 'offline'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await widget.onForwardMessage?.call('direct', p.id, contentText);
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Forwarded to ${p.username}')),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Map<String, dynamic>? _parseRich(String text) {
    if (!text.startsWith('{"__lmType":')) return null;
    try {
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  void _sendTyping(bool isTyping) {
    if (widget.transport == 'ble') return;
    if (widget.privacy['showTyping'] == false) return;
    widget.ws.send('typing', {
      'recipientId': widget.transport == 'direct' ? widget.targetId : null,
      'groupId': widget.transport == 'group' ? widget.targetId : null,
      'isTyping': isTyping,
    });
  }

  Future<void> _startRecording() async {
    if (widget.transport == 'ble') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Voice notes use LAN mode; text works over Bluetooth.'),
        ),
      );
      return;
    }
    if (_isRecording || _isStartingRecord || _isStoppingRecord) {
      return;
    }
    _isStartingRecord = true;
    try {
      if (await _recorder.hasPermission()) {
        final dir = await getTemporaryDirectory();
        final outPath =
            '${dir.path}/ptt_${DateTime.now().millisecondsSinceEpoch}.m4a';
        await _recorder.start(
          const RecordConfig(encoder: AudioEncoder.aacLc),
          path: outPath,
        );
        _recordTimer?.cancel();
        if (mounted) {
          setState(() {
            _isRecording = true;
            _recordStart = DateTime.now();
            _recordSeconds = 0;
          });
        }
        _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted && _isRecording) {
            setState(() => _recordSeconds += 1);
          }
        });
      }
    } finally {
      _isStartingRecord = false;
    }
  }

  Future<void> _cancelRecording() async {
    _recordTimer?.cancel();
    _recordTimer = null;
    if (!_isRecording) return;
    try {
      final path = await _recorder.stop();
      if (path != null) {
        final f = File(path);
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordSeconds = 0;
      });
    }
  }

  Future<void> _stopAndSendRecording() async {
    _recordTimer?.cancel();
    _recordTimer = null;
    if (!_isRecording || _isStoppingRecord) {
      return;
    }
    _isStoppingRecord = true;
    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordSeconds = 0;
      });
    } else {
      _isRecording = false;
      _recordSeconds = 0;
    }

    try {
      final path = await _recorder.stop();
      if (path == null) {
        return;
      }

      final bytes = await File(path).readAsBytes();
      final durationMs = _recordStart != null
          ? DateTime.now().difference(_recordStart!).inMilliseconds
          : 1000;
      final noteId = _uuid.v4();
      const chunkSize = 32 * 1024;
      final totalChunks = (bytes.length / chunkSize).ceil().clamp(1, 9999);

      for (var seq = 0; seq < totalChunks; seq++) {
        final start = seq * chunkSize;
        final end = (start + chunkSize).clamp(0, bytes.length);
        final slice = Uint8List.sublistView(bytes, start, end);
        final enc = await CryptoService.encryptBytes(
          slice,
          widget.profile.sharedKey,
        );
        widget.ws.send('voice:chunk', {
          'noteId': noteId,
          'recipientId': widget.transport == 'direct' ? widget.targetId : null,
          'groupId': widget.transport == 'group' ? widget.targetId : null,
          'seq': seq,
          'totalChunks': totalChunks,
          'mimeType': 'audio/mp4',
          ...enc,
        });
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      widget.ws.send('voice:end', {
        'noteId': noteId,
        'recipientId': widget.transport == 'direct' ? widget.targetId : null,
        'groupId': widget.transport == 'group' ? widget.targetId : null,
        'totalChunks': totalChunks,
        'durationMs': durationMs,
        'mimeType': 'audio/mp4',
        'timestamp': now,
      });

      final savedPath = await StorageService.saveVoiceBytes(noteId, bytes);
      final msg = ChatMessage(
        msgId: noteId,
        chatId: _chatId,
        senderId: widget.profile.id,
        recipientId: widget.transport == 'direct' ? widget.targetId : null,
        groupId: widget.transport == 'group' ? widget.targetId : null,
        kind: 'voice',
        localAudioPath: savedPath,
        durationMs: durationMs,
        timestamp: now,
      );
      await widget.onLocalMessage(msg);
      if (mounted) {
        if (!_messages.any((m) => m.msgId == msg.msgId)) {
          setState(() => _messages.add(msg));
        }
        _scrollToBottom();
      }
    } finally {
      _isStoppingRecord = false;
    }
  }

  Future<void> _playVoice(ChatMessage msg) async {
    final path = msg.localAudioPath;
    if (path == null || !await File(path).exists() || await File(path).length() == 0) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Voice note audio file not found.')),
      );
      return;
    }
    if (_playingId == msg.msgId) {
      await _player.pause();
      if (mounted) {
        setState(() => _playingId = null);
      }
      return;
    }
    try {
      await _player.stop();
      await _player.setAudioContext(AudioContext(
        iOS: AudioContextIOS(
          category: AVAudioSessionCategory.playback,
          options: const {},
        ),
        android: const AudioContextAndroid(
          isSpeakerphoneOn: true,
          contentType: AndroidContentType.speech,
          usageType: AndroidUsageType.media,
          audioFocus: AndroidAudioFocus.gainTransient,
        ),
      ));
      await _player.setVolume(1.0);
      if (mounted) {
        setState(() {
          _playingId = msg.msgId;
          _playPos = Duration.zero;
          _playDur = Duration(milliseconds: msg.durationMs > 0 ? msg.durationMs : 1000);
        });
      }
      await _player.play(DeviceFileSource(path));
    } catch (e) {
      if (mounted) {
        setState(() => _playingId = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to play voice note: $e')),
        );
      }
    }
  }

  Future<void> _openGroupInfoSheet() async {
    final group = widget.allGroups
        .where((g) => g.id == widget.targetId)
        .firstOrNull;
    if (group == null) return;
    final isAdmin = group.createdBy == widget.profile.id;
    var localAvatar = group.avatar;
    var localMembers = List<String>.from(group.memberIds);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final addCandidates = widget.allPeers
              .where((p) => !localMembers.contains(p.id))
              .toList();
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        ProfileAvatar(
                          avatar: localAvatar,
                          fallbackName: group.name,
                          radius: 28,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                group.name,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '${localMembers.length} members',
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (isAdmin)
                          TextButton.icon(
                            onPressed: () async {
                              final picker = ImagePicker();
                              final file = await picker.pickImage(
                                source: ImageSource.gallery,
                                maxWidth: 720,
                                imageQuality: 85,
                              );
                              if (file == null || !ctx.mounted) return;
                              final raw = await file.readAsBytes();
                              if (!ctx.mounted) return;
                              final cropped = await _cropImageBytes(
                                ctx,
                                raw,
                                circular: true,
                                aspectRatio: 1.0,
                              );
                              if (cropped == null) return;
                              final dataUrl =
                                  'data:image/png;base64,${base64Encode(cropped)}';
                              setSheetState(() => localAvatar = dataUrl);
                              widget.ws.send('group:update', {
                                'groupId': group.id,
                                'avatar': dataUrl,
                              });
                            },
                            icon: const Icon(Icons.camera_alt_outlined, size: 18),
                            label: const Text('Photo'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'MEMBERS',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final mid in localMembers)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          mid == widget.profile.id
                              ? '${widget.profile.username} (You)'
                              : (widget.allPeers
                                      .where((p) => p.id == mid)
                                      .map((p) => p.username)
                                      .firstOrNull ??
                                  mid.substring(0, math.min(8, mid.length))),
                        ),
                        subtitle: mid == group.createdBy
                            ? const Text(
                                'Admin',
                                style: TextStyle(
                                  color: Color(0xFF25D366),
                                  fontWeight: FontWeight.w600,
                                ),
                              )
                            : null,
                        trailing: (isAdmin && mid != widget.profile.id)
                            ? TextButton(
                                onPressed: () {
                                  setSheetState(() => localMembers.remove(mid));
                                  widget.ws.send('group:update', {
                                    'groupId': group.id,
                                    'removeMemberIds': [mid],
                                  });
                                },
                                child: const Text(
                                  'Remove',
                                  style: TextStyle(color: Colors.red),
                                ),
                              )
                            : null,
                      ),
                    if (isAdmin && addCandidates.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      const Text(
                        'ADD MEMBER',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.grey,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final p in addCandidates)
                            ActionChip(
                              avatar: const Icon(Icons.person_add, size: 16),
                              label: Text(p.username),
                              onPressed: () {
                                setSheetState(() => localMembers.add(p.id));
                                widget.ws.send('group:update', {
                                  'groupId': group.id,
                                  'addMemberIds': [p.id],
                                });
                              },
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red,
                            ),
                            onPressed: () {
                              widget.ws.send('group:leave', {
                                'groupId': group.id,
                              });
                              Navigator.pop(ctx);
                              Navigator.pop(context);
                            },
                            icon: const Icon(Icons.exit_to_app),
                            label: const Text('Exit Group'),
                          ),
                        ),
                        if (isAdmin) ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.red,
                              ),
                              onPressed: () {
                                widget.ws.send('group:delete', {
                                  'groupId': group.id,
                                });
                                Navigator.pop(ctx);
                                Navigator.pop(context);
                              },
                              icon: const Icon(Icons.delete_forever),
                              label: const Text('Delete Group'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _formatTime(int ts) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  Widget _buildMessageContent(ChatMessage m, Map<String, dynamic>? rich) {
    if (m.kind == 'voice') {
      final totalSecs = (m.durationMs / 1000).ceil();
      final isPlaying = _playingId == m.msgId;
      final isOut = m.senderId == widget.profile.id;
      final senderAvatar = isOut ? widget.profile.avatar : widget.avatar;
      final senderName = isOut ? widget.profile.username : widget.title;
      final totalMs = _playDur.inMilliseconds > 0
          ? _playDur.inMilliseconds
          : (m.durationMs > 0 ? m.durationMs : 1000);
      final progress = isPlaying
          ? (_playPos.inMilliseconds / totalMs).clamp(0.0, 1.0)
          : 0.0;
      final shownSecs = isPlaying ? _playPos.inSeconds : totalSecs;
      const barCount = 18;
      final activeBars = (progress * barCount).round();
      final activeColor = isOut ? const Color(0xFF53BDEB) : const Color(0xFF00A884);

      return InkWell(
        onTap: () => _playVoice(m),
        child: SizedBox(
          width: 228,
          child: Row(
            children: [
              Stack(
                children: [
                  ProfileAvatar(
                    avatar: senderAvatar,
                    fallbackName: senderName,
                    radius: 20,
                  ),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: Theme.of(context).scaffoldBackgroundColor,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.mic,
                        size: 12,
                        color: activeColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 6),
              Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 32,
                color: isPlaying ? activeColor : Colors.grey.shade700,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: activeColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              for (var b = 0; b < barCount; b++)
                                Container(
                                  width: 2.2,
                                  height: 5.0 + ((b * 5 + 2) % 6) * 2.5,
                                  decoration: BoxDecoration(
                                    color: (isPlaying && b <= activeBars)
                                        ? activeColor
                                        : Colors.grey.shade500,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '${shownSecs ~/ 60}:${(shownSecs % 60).toString().padLeft(2, '0')}',
                          style: TextStyle(
                            fontSize: 11,
                            color: isPlaying ? activeColor : Colors.grey,
                            fontWeight: isPlaying ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                        if (isPlaying)
                          Text(
                            'Playing',
                            style: TextStyle(fontSize: 10, color: activeColor, fontWeight: FontWeight.w600),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    final type = rich?['__lmType'] as String?;
    if (type == 'sticker') {
      return Text(
        rich?['emoji'] as String? ?? '🎉',
        style: const TextStyle(fontSize: 56),
      );
    }
    if (type == 'photo') {
      final dataUrl = rich?['dataUrl'] as String? ?? '';
      final comma = dataUrl.indexOf(',');
      if (comma != -1) {
        final bytes = base64Decode(dataUrl.substring(comma + 1));
        return GestureDetector(
          onTap: () {
            showDialog<void>(
              context: context,
              builder: (ctx) => Dialog(
                backgroundColor: Colors.black,
                insetPadding: const EdgeInsets.all(12),
                child: InteractiveViewer(
                  child: Image.memory(bytes, fit: BoxFit.contain),
                ),
              ),
            );
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(bytes, width: 220, fit: BoxFit.cover),
          ),
        );
      }
    }
    if (type == 'reply') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(8),
              border: const Border(left: BorderSide(color: Color(0xFF00A884), width: 3.5)),
            ),
            child: Text(
              rich?['replyText'] as String? ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, color: Colors.grey),
            ),
          ),
          Text(rich?['text'] as String? ?? '', style: const TextStyle(fontSize: 15)),
        ],
      );
    }
    if (type == 'document') {
      final name = rich?['name'] as String? ?? 'Document';
      final size = (rich?['size'] as num?)?.toInt() ?? 0;
      final ext = name.contains('.') ? name.split('.').last.toUpperCase() : 'FILE';
      return InkWell(
        onTap: () async {
          final dataUrl = rich?['dataUrl'] as String? ?? '';
          final comma = dataUrl.indexOf(',');
          if (comma == -1) return;
          final bytes = base64Decode(dataUrl.substring(comma + 1));
          final dir = await getApplicationDocumentsDirectory();
          final out = File('${dir.path}/$name');
          await out.writeAsBytes(bytes, flush: true);
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Saved $name to app documents')),
          );
        },
        child: Container(
          width: 230,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 46,
                decoration: BoxDecoration(
                  color: const Color(0xFF7F66FF),
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(
                  ext.length > 4 ? ext.substring(0, 4) : ext,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${(size / 1024).toStringAsFixed(1)} KB • $ext',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.download_for_offline_outlined, color: Color(0xFF00A884)),
            ],
          ),
        ),
      );
    }
    if (type == 'location') {
      final lat = (rich?['lat'] as num?)?.toDouble() ?? 0.0;
      final lng = (rich?['lng'] as num?)?.toDouble() ?? 0.0;
      final label = rich?['label'] as String? ?? 'Shared Location';
      final tileX = ((lng + 180.0) / 360.0 * (1 << 14)).floor();
      final latRad = lat * math.pi / 180.0;
      final tileY =
          ((1.0 - math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) / math.pi) / 2.0 * (1 << 14))
              .floor();
      final tileUrl = 'https://tile.openstreetmap.org/14/$tileX/$tileY.png';

      return GestureDetector(
        onTap: () {
          showDialog<void>(
            context: context,
            builder: (ctx) => Dialog(
              insetPadding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 320,
                    width: double.infinity,
                    child: InteractiveViewer(
                      maxScale: 4,
                      child: _MapCardCanvas(lat: lat, lng: lng, tileUrl: tileUrl, height: 320),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '$label\n${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: '$lat, $lng'));
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              const SnackBar(content: Text('Coordinates copied')),
                            );
                          },
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Copy'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
        child: SizedBox(
          width: 225,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _MapCardCanvas(lat: lat, lng: lng, tileUrl: tileUrl, height: 125),
              ),
              const SizedBox(height: 5),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              Text(
                '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)} • Tap to view map',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
      );
    }
    if (type == 'contact') {
      final cName = rich?['name'] as String? ?? 'Contact';
      final cPhone = rich?['phone'] as String? ?? '';
      return SizedBox(
        width: 215,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                ProfileAvatar(avatar: '', fallbackName: cName, radius: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(cName, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5)),
                      Text(cPhone, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
              ],
            ),
            const Divider(height: 14),
            InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: cPhone));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Copied $cName ($cPhone)')),
                );
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  'Copy Contact',
                  style: TextStyle(color: Color(0xFF00A884), fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (type == 'event') {
      final going = _rsvpGoing.contains(m.msgId);
      return Container(
        width: 225,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00A884).withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.event, color: Color(0xFF00A884), size: 20),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        rich?['title'] as String? ?? 'Event',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                      Text(
                        rich?['when'] as String? ?? '',
                        style: const TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if ((rich?['where'] as String? ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '📍 ${rich?['where']}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
            const Divider(height: 12),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  foregroundColor: const Color(0xFF00A884),
                ),
                onPressed: () {
                  setState(() {
                    if (going) {
                      _rsvpGoing.remove(m.msgId);
                    } else {
                      _rsvpGoing.add(m.msgId);
                    }
                  });
                },
                child: Text(going ? '✓ Going' : 'RSVP Going'),
              ),
            ),
          ],
        ),
      );
    }
    if (type == 'poll') {
      final pollId = rich?['pollId'] as String? ?? '';
      final options = (rich?['options'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList();
      final votes = _localPollVotes[pollId] ?? {};
      return SizedBox(
        width: 210,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '📊 ${rich?['question'] ?? 'Poll'}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            for (var idx = 0; idx < options.length; idx++)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: votes[widget.profile.id] == idx
                          ? const Color(0xFF00A884)
                          : Colors.grey.shade400,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  onPressed: () {
                    final savedOffset = _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;
                    setState(() {
                      _localPollVotes.putIfAbsent(pollId, () => {});
                      _localPollVotes[pollId]![widget.profile.id] = idx;
                    });
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (_scrollCtrl.hasClients && (_scrollCtrl.offset - savedOffset).abs() > 1.0) {
                        _scrollCtrl.jumpTo(savedOffset.clamp(0.0, _scrollCtrl.position.maxScrollExtent));
                      }
                    });
                    widget.onVotePoll?.call(pollId, idx);
                    _sendEncryptedPayload(
                      jsonEncode({
                        '__lmType': 'poll_vote',
                        'pollId': pollId,
                        'optionIndex': idx,
                      }),
                      saveLocally: false,
                    );
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          options[idx],
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text('${votes.values.where((v) => v == idx).length}'),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return Text(m.text, style: const TextStyle(fontSize: 15));
  }

  @override
  void dispose() {
    widget.messagesNotifier?.removeListener(_onMessagesNotifierChanged);
    _posSub?.cancel();
    _durSub?.cancel();
    _completeSub?.cancel();
    _typingTimer?.cancel();
    _recordTimer?.cancel();
    _textCtrl.dispose();
    _scrollCtrl.dispose();
    _recorder.dispose();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B141A) : const Color(0xFFEFEAE2);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: isDark
            ? const Color(0xFF202C33).withValues(alpha: 0.78)
            : const Color(0xFF008069).withValues(alpha: 0.85),
        foregroundColor: Colors.white,
        flexibleSpace: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(color: Colors.transparent),
          ),
        ),
        toolbarHeight: 54,
        titleSpacing: 0,
        title: GestureDetector(
          onTap: widget.transport == 'group' ? _openGroupInfoSheet : null,
          child: Row(
            children: [
              ProfileAvatar(
                avatar: widget.avatar,
                fallbackName: widget.title,
                radius: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      widget.transport == 'ble'
                          ? widget.subtitle
                          : (widget.transport == 'group'
                              ? '${widget.subtitle} • Tap for Group Info'
                              : '${widget.subtitle} • ${widget.ws.isConnected ? "LAN" : "Bluetooth"}'),
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (widget.canCall && widget.onStartCall != null) ...[
            IconButton(
              icon: const Icon(Icons.videocam),
              tooltip: 'Video Call',
              onPressed: () {
                widget.onStartCall!(video: true);
                Navigator.pop(context);
              },
            ),
            IconButton(
              icon: const Icon(Icons.call),
              tooltip: 'Voice Call',
              onPressed: () {
                widget.onStartCall!(video: false);
                Navigator.pop(context);
              },
            ),
          ],
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'group_info') {
                _openGroupInfoSheet();
              } else if (value == 'wallpaper') {
                _showWallpaperPickerSheet(
                  context,
                  current: _wallpaper,
                  onSelect: (val) async {
                    setState(() => _wallpaper = val);
                    await widget.onWallpaperChanged?.call(val);
                  },
                );
              }
            },
            itemBuilder: (_) => [
              if (widget.transport == 'group')
                const PopupMenuItem(
                  value: 'group_info',
                  child: Text('Group info'),
                ),
              const PopupMenuItem(
                value: 'wallpaper',
                child: Text('Wallpaper'),
              ),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: _ChatWallpaperBackground(
                wallpaper: _wallpaper,
                isDark: isDark,
              ),
            ),
          ),
          Column(
            children: [
              Expanded(
                child: ListView.builder(
                  reverse: true,
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  itemCount: _messages.length,
                  itemBuilder: (_, i) {
                    final m = _messages[_messages.length - 1 - i];
                    final isOut = m.senderId == widget.profile.id;
                    final within15Min = isOut &&
                        (DateTime.now().millisecondsSinceEpoch - m.timestamp) <=
                            15 * 60 * 1000;
                    final rich = m.kind == 'text' ? _parseRich(m.text) : null;
                    final isSticker = rich?['__lmType'] == 'sticker';
                    final bubbleColor = isSticker
                        ? Colors.transparent
                        : (isOut
                              ? (isDark
                                    ? const Color(0xFF005C4B)
                                    : const Color(0xFFD9FDD3))
                              : (isDark
                                    ? const Color(0xFF202C33)
                                    : Colors.white));
                    final maxW = math.min(
                      MediaQuery.sizeOf(context).width * 0.78,
                      420.0,
                    );

                    return Align(
                      alignment: isOut
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: GestureDetector(
                        onLongPress: () {
                          showModalBottomSheet<void>(
                            context: context,
                            builder: (ctx) => SafeArea(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ListTile(
                                    leading: const Icon(Icons.reply),
                                    title: const Text('Reply'),
                                    onTap: () {
                                      Navigator.pop(ctx);
                                      setState(() => _replyingTo = m);
                                    },
                                  ),
                                  if (m.kind == 'text' && widget.onForwardMessage != null)
                                    ListTile(
                                      leading: const Icon(Icons.forward),
                                      title: const Text('Forward'),
                                      onTap: () {
                                        Navigator.pop(ctx);
                                        _openForwardSheet(m.text);
                                      },
                                    ),
                                  if (m.kind == 'text' && rich?['__lmType'] != 'photo' && rich?['__lmType'] != 'document')
                                    ListTile(
                                      leading: const Icon(Icons.copy),
                                      title: const Text('Copy'),
                                      onTap: () {
                                        Navigator.pop(ctx);
                                        final copyText = switch (rich?['__lmType']) {
                                          'reply' => rich?['text'] as String? ?? '',
                                          'location' => '${rich?['lat']}, ${rich?['lng']}',
                                          'contact' => '${rich?['name']} (${rich?['phone']})',
                                          'event' => '${rich?['title']} • ${rich?['when']}',
                                          'poll' => rich?['question'] as String? ?? '',
                                          'sticker' => rich?['emoji'] as String? ?? '',
                                          _ => m.text,
                                        };
                                        Clipboard.setData(ClipboardData(text: copyText));
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(content: Text('Message copied')),
                                        );
                                      },
                                    ),
                                  ListTile(
                                    leading: Icon(
                                      _starredIds.contains(m.msgId)
                                          ? Icons.star
                                          : Icons.star_border,
                                      color: Colors.amber,
                                    ),
                                    title: Text(_starredIds.contains(m.msgId) ? 'Unstar' : 'Star'),
                                    onTap: () {
                                      Navigator.pop(ctx);
                                      setState(() {
                                        if (_starredIds.contains(m.msgId)) {
                                          _starredIds.remove(m.msgId);
                                        } else {
                                          _starredIds.add(m.msgId);
                                        }
                                      });
                                      widget.onToggleStar?.call(m.msgId);
                                    },
                                  ),
                                  if (within15Min)
                                    ListTile(
                                      leading: const Icon(Icons.delete_forever, color: Colors.red),
                                      title: const Text(
                                        'Delete for everyone (within 15 min)',
                                        style: TextStyle(color: Colors.red),
                                      ),
                                      onTap: () async {
                                        Navigator.pop(ctx);
                                        await _sendEncryptedPayload(
                                          jsonEncode({
                                            '__lmType': 'delete_msg',
                                            'targetMsgId': m.msgId,
                                          }),
                                          saveLocally: false,
                                        );
                                        setState(() => _messages.removeWhere((x) => x.msgId == m.msgId));
                                        await widget.onDeleteMessage?.call(m.msgId);
                                      },
                                    ),
                                  ListTile(
                                    leading: const Icon(Icons.delete_outline, color: Colors.red),
                                    title: const Text('Delete for me', style: TextStyle(color: Colors.red)),
                                    onTap: () async {
                                      Navigator.pop(ctx);
                                      setState(() => _messages.removeWhere((x) => x.msgId == m.msgId));
                                      await widget.onDeleteMessage?.call(m.msgId);
                                    },
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                        child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 3),
                        padding: isSticker
                            ? const EdgeInsets.all(4)
                            : const EdgeInsets.fromLTRB(12, 8, 10, 6),
                        constraints: BoxConstraints(maxWidth: maxW),
                        decoration: isSticker
                            ? null
                            : BoxDecoration(
                                color: bubbleColor,
                                borderRadius: BorderRadius.only(
                                  topLeft: Radius.circular(isOut ? 12 : 2),
                                  topRight: Radius.circular(isOut ? 2 : 12),
                                  bottomLeft: const Radius.circular(12),
                                  bottomRight: const Radius.circular(12),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.06),
                                    blurRadius: 1,
                                    offset: const Offset(0, 1),
                                  ),
                                ],
                              ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildMessageContent(m, rich),
                            const SizedBox(height: 3),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_starredIds.contains(m.msgId)) ...[
                                  const Icon(Icons.star, size: 11, color: Colors.amber),
                                  const SizedBox(width: 3),
                                ],
                                const Icon(
                                  Icons.lock,
                                  size: 10,
                                  color: Colors.grey,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  _formatTime(m.timestamp),
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    color: Colors.grey,
                                  ),
                                ),
                                if (isOut) ...[
                                  const SizedBox(width: 3),
                                  Icon(
                                    Icons.done_all,
                                    size: 14,
                                    color: widget.privacy['readReceipts'] != false
                                        ? const Color(0xFF53BDEB)
                                        : Colors.grey,
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    );
                  },
                ),
              ),
              SafeArea(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_replyingTo != null)
                      Container(
                        margin: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF202C33) : Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: const Border(
                            left: BorderSide(color: Color(0xFF00A884), width: 4),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Replying',
                                    style: TextStyle(
                                      color: Color(0xFF00A884),
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    _replyingTo!.kind == 'voice'
                                        ? '🎤 Voice message'
                                        : _replyingTo!.text,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5, color: Colors.grey),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => setState(() => _replyingTo = null),
                            ),
                          ],
                        ),
                      ),
                    if (_showStickers)
                      Container(
                        height: 150,
                        padding: const EdgeInsets.all(10),
                        color: isDark ? const Color(0xFF1F2C34) : Colors.white,
                        child: GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 6,
                                mainAxisSpacing: 8,
                                crossAxisSpacing: 8,
                              ),
                          itemCount: _stickers.length,
                          itemBuilder: (_, idx) => InkWell(
                            onTap: () {
                              setState(() => _showStickers = false);
                              _sendEncryptedPayload(
                                jsonEncode({
                                  '__lmType': 'sticker',
                                  'emoji': _stickers[idx],
                                }),
                              );
                            },
                            child: Center(
                              child: Text(
                                _stickers[idx],
                                style: const TextStyle(fontSize: 30),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                      child: _isRecording
                          ? Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    height: 48,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? const Color(0xFF202C33)
                                          : Colors.white,
                                      borderRadius: BorderRadius.circular(24),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.mic,
                                          color: Colors.red,
                                          size: 22,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          '${_recordSeconds ~/ 60}:${(_recordSeconds % 60).toString().padLeft(2, '0')}',
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceEvenly,
                                            children: [
                                              for (var b = 0; b < 14; b++)
                                                Container(
                                                  width: 3,
                                                  height:
                                                      8.0 +
                                                      ((b + _recordSeconds) %
                                                              4) *
                                                          5.0,
                                                  decoration: BoxDecoration(
                                                    color: const Color(
                                                      0xFF00A884,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          2,
                                                        ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.delete_outline,
                                            color: Colors.red,
                                          ),
                                          tooltip: 'Cancel recording',
                                          onPressed: _cancelRecording,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                FloatingActionButton.small(
                                  onPressed: _stopAndSendRecording,
                                  backgroundColor: const Color(0xFF00A884),
                                  foregroundColor: Colors.white,
                                  shape: const CircleBorder(),
                                  child: const Icon(Icons.send, size: 20),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? const Color(0xFF202C33)
                                          : Colors.white,
                                      borderRadius: BorderRadius.circular(24),
                                    ),
                                    child: Row(
                                      children: [
                                        IconButton(
                                          icon: Icon(
                                            _showStickers
                                                ? Icons.keyboard
                                                : Icons.emoji_emotions_outlined,
                                            color: Colors.grey,
                                            size: 22,
                                          ),
                                          onPressed: () => setState(
                                            () =>
                                                _showStickers = !_showStickers,
                                          ),
                                        ),
                                        Expanded(
                                          child: TextField(
                                            controller: _textCtrl,
                                            decoration: const InputDecoration(
                                              hintText: 'Message',
                                              border: InputBorder.none,
                                              contentPadding:
                                                  EdgeInsets.symmetric(
                                                    vertical: 10,
                                                  ),
                                            ),
                                            onChanged: (v) {
                                              _sendTyping(true);
                                              _typingTimer?.cancel();
                                              _typingTimer = Timer(
                                                const Duration(seconds: 1),
                                                () => _sendTyping(false),
                                              );
                                              setState(() {});
                                            },
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.attach_file,
                                            color: Colors.grey,
                                            size: 22,
                                          ),
                                          onPressed: _openAttachmentSheet,
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.camera_alt_outlined,
                                            color: Colors.grey,
                                            size: 21,
                                          ),
                                          onPressed: () =>
                                              _sendPhoto(ImageSource.camera),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                if (_textCtrl.text.trim().isNotEmpty)
                                  FloatingActionButton.small(
                                    onPressed: _sendText,
                                    backgroundColor: const Color(0xFF00A884),
                                    foregroundColor: Colors.white,
                                    shape: const CircleBorder(),
                                    child: const Icon(Icons.send, size: 20),
                                  )
                                else
                                  GestureDetector(
                                    onLongPressStart: (_) => _startRecording(),
                                    onLongPressEnd: (_) =>
                                        _stopAndSendRecording(),
                                    child: FloatingActionButton.small(
                                      onPressed: _startRecording,
                                      backgroundColor: const Color(0xFF00A884),
                                      foregroundColor: Colors.white,
                                      shape: const CircleBorder(),
                                      child: const Icon(Icons.mic, size: 20),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  final bool embedded;
  final UserProfile profile;
  final bool isDark;
  final List<DiscoveredServer> mdnsServers;
  final WsConnectionState connState;
  final bool hostingLocal;
  final int localServerPort;
  final List<String> localServerUrls;
  final Future<void> Function(bool) onToggleHostingLocal;
  final VoidCallback onScanMdns;
  final String wallpaper;
  final Map<String, dynamic> privacy;
  final Set<String> starredIds;
  final List<ChatMessage> messages;
  final List<LanPeer> peers;
  final List<ChatGroup> groups;
  final Future<void> Function(String)? onToggleStar;
  final Future<void> Function(String) onWallpaperChanged;
  final Future<void> Function(Map<String, dynamic>) onPrivacyChanged;
  final VoidCallback onToggleTheme;
  final VoidCallback onOpenDiscovery;
  final VoidCallback onOpenBluetooth;
  final Future<void> Function(UserProfile) onSaveProfile;

  const SettingsScreen({
    super.key,
    this.embedded = false,
    required this.profile,
    required this.isDark,
    required this.mdnsServers,
    required this.connState,
    required this.hostingLocal,
    required this.localServerPort,
    required this.localServerUrls,
    required this.onToggleHostingLocal,
    required this.onScanMdns,
    this.wallpaper = 'default',
    this.privacy = const {},
    this.starredIds = const {},
    this.messages = const [],
    this.peers = const [],
    this.groups = const [],
    this.onToggleStar,
    required this.onWallpaperChanged,
    required this.onPrivacyChanged,
    required this.onToggleTheme,
    required this.onOpenDiscovery,
    required this.onOpenBluetooth,
    required this.onSaveProfile,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late UserProfile _profile;
  late bool _hostingLocal;
  late String _wallpaper;
  late Map<String, dynamic> _privacy;
  String _search = '';
  bool _searching = false;
  final _picker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _profile = widget.profile;
    _hostingLocal = widget.hostingLocal;
    _wallpaper = widget.wallpaper;
    _privacy = Map<String, dynamic>.from(widget.privacy);
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile != widget.profile) {
      _profile = widget.profile;
    }
    if (oldWidget.hostingLocal != widget.hostingLocal) {
      _hostingLocal = widget.hostingLocal;
    }
    if (oldWidget.wallpaper != widget.wallpaper) {
      _wallpaper = widget.wallpaper;
    }
    if (oldWidget.privacy != widget.privacy) {
      _privacy = Map<String, dynamic>.from(widget.privacy);
    }
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final file = await _picker.pickImage(
        source: source,
        maxWidth: 720,
        imageQuality: 85,
      );
      if (file == null || !mounted) return;
      final rawBytes = await file.readAsBytes();
      if (!mounted) return;
      final cropped = await _cropImageBytes(
        context,
        rawBytes,
        circular: true,
        aspectRatio: 1.0,
      );
      if (cropped == null || !mounted) return;
      final dataUrl = 'data:image/png;base64,${base64Encode(cropped)}';
      final updated = _profile.copyWith(avatar: dataUrl);
      setState(() => _profile = updated);
      await widget.onSaveProfile(updated);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Unable to pick photo: $e')));
    }
  }

  void _showPhotoSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from Gallery'),
              onTap: () {
                Navigator.pop(ctx);
                _pickPhoto(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Take Photo'),
              onTap: () {
                Navigator.pop(ctx);
                _pickPhoto(ImageSource.camera);
              },
            ),
            if (_profile.avatar.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: const Text(
                  'Remove Photo',
                  style: TextStyle(color: Colors.red),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final updated = _profile.copyWith(avatar: '');
                  setState(() => _profile = updated);
                  await widget.onSaveProfile(updated);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _editField({
    required String title,
    required String initialValue,
    bool obscure = false,
    required Future<void> Function(String) onConfirm,
  }) async {
    final ctrl = TextEditingController(text: initialValue);
    var isObscured = obscure;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(title),
          content: TextField(
            controller: ctrl,
            obscureText: isObscured,
            autofocus: true,
            decoration: obscure
                ? InputDecoration(
                    suffixIcon: IconButton(
                      icon: Icon(
                        isObscured
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () => setDlgState(() => isObscured = !isObscured),
                    ),
                  )
                : null,
          ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF00A884),
            ),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
        ),
      ),
    );
    if (result != null && result.isNotEmpty) {
      await onConfirm(result);
    }
  }

  Widget _buildGroupedCard(bool isDark, List<Widget> children) {
    final cardColor = isDark ? const Color(0xFF1C1C1E) : Colors.white;
    final divColor = isDark ? Colors.white12 : Colors.black12;
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      items.add(children[i]);
      if (i < children.length - 1) {
        items.add(Divider(height: 0.5, thickness: 0.5, indent: 54, color: divColor));
      }
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: items),
      ),
    );
  }

  Widget _waRow({
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    if (_search.isNotEmpty &&
        !title.toLowerCase().contains(_search.toLowerCase())) {
      return const SizedBox.shrink();
    }
    return ListTile(
      dense: false,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: Icon(
        icon,
        size: 22,
        color: isDark ? Colors.white : const Color(0xFF1C1C1E),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w400,
          color: isDark ? Colors.white : const Color(0xFF111B21),
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: const TextStyle(fontSize: 12.5, color: Colors.grey),
            ),
      trailing: trailing ??
          Icon(
            Icons.chevron_right,
            size: 20,
            color: isDark ? Colors.white38 : Colors.black38,
          ),
      onTap: onTap,
    );
  }

  void _openStarredMessagesPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.black
              : const Color(0xFFF2F2F7),
          appBar: AppBar(title: const Text('Starred Messages')),
          body: StatefulBuilder(
            builder: (ctx, setPage) {
              final dark = Theme.of(ctx).brightness == Brightness.dark;
              final starred = widget.messages
                  .where((m) => widget.starredIds.contains(m.msgId))
                  .toList()
                  .reversed
                  .toList();
              if (starred.isEmpty) {
                return const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.star_border, size: 52, color: Colors.amber),
                        SizedBox(height: 12),
                        Text(
                          'No starred messages',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 6),
                        Text(
                          'Long-press any message in a chat and tap Star to save it here.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                );
              }
              return ListView(
                padding: const EdgeInsets.only(top: 12, bottom: 24),
                children: [
                  _buildGroupedCard(dark, [
                    for (final m in starred)
                      ListTile(
                        leading: const Icon(Icons.star, color: Colors.amber),
                        title: Text(
                          m.kind == 'voice'
                              ? '🎤 Voice message'
                              : (m.text.startsWith('{"__lmType":')
                                  ? '📎 Attachment'
                                  : m.text),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          () {
                            final sender = m.senderId == _profile.id
                                ? 'You'
                                : (widget.peers
                                        .where((p) => p.id == m.senderId)
                                        .map((p) => p.username)
                                        .firstOrNull ??
                                    m.senderId.substring(
                                      0,
                                      math.min(8, m.senderId.length),
                                    ));
                            final dt = DateTime.fromMillisecondsSinceEpoch(
                              m.timestamp,
                            );
                            final hh = dt.hour.toString().padLeft(2, '0');
                            final mm = dt.minute.toString().padLeft(2, '0');
                            return '$sender • $hh:$mm';
                          }(),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.star, color: Colors.amber),
                          tooltip: 'Unstar',
                          onPressed: () async {
                            await widget.onToggleStar?.call(m.msgId);
                            setPage(() {});
                          },
                        ),
                      ),
                  ]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _openAccountPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.black
              : const Color(0xFFF2F2F7),
          appBar: AppBar(title: const Text('Account')),
          body: StatefulBuilder(
            builder: (ctx, setPage) {
              final dark = Theme.of(ctx).brightness == Brightness.dark;
              return ListView(
                padding: const EdgeInsets.only(top: 12),
                children: [
                  _buildGroupedCard(dark, [
                    _waRow(
                      icon: Icons.person_outline,
                      title: 'Username',
                      subtitle: _profile.username,
                      isDark: dark,
                      onTap: () => _editField(
                        title: 'Edit Username',
                        initialValue: _profile.username,
                        onConfirm: (val) async {
                          final updated = _profile.copyWith(username: val);
                          setState(() => _profile = updated);
                          setPage(() {});
                          await widget.onSaveProfile(updated);
                        },
                      ),
                    ),
                    _waRow(
                      icon: Icons.photo_camera_outlined,
                      title: 'Profile Photo',
                      subtitle: _profile.avatar.isEmpty
                          ? 'Add a profile photo'
                          : 'Photo set — tap to change',
                      isDark: dark,
                      onTap: _showPhotoSheet,
                    ),
                    _waRow(
                      icon: Icons.key_outlined,
                      title: 'Shared Encryption Key',
                      subtitle: 'AES-GCM-256 passphrase',
                      isDark: dark,
                      onTap: () => _editField(
                        title: 'Shared AES-GCM Passphrase',
                        initialValue: _profile.sharedKey,
                        obscure: true,
                        onConfirm: (val) async {
                          final updated = _profile.copyWith(sharedKey: val);
                          setState(() => _profile = updated);
                          setPage(() {});
                          await widget.onSaveProfile(updated);
                        },
                      ),
                    ),
                    _waRow(
                      icon: Icons.badge_outlined,
                      title: 'User ID (UUID)',
                      subtitle: _profile.id,
                      trailing: const Icon(Icons.copy, size: 18),
                      isDark: dark,
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: _profile.id));
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(content: Text('UUID copied')),
                        );
                      },
                    ),
                  ]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _openPrivacyPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.black
              : const Color(0xFFF2F2F7),
          appBar: AppBar(title: const Text('Privacy')),
          body: StatefulBuilder(
            builder: (ctx, setPage) {
              final dark = Theme.of(ctx).brightness == Brightness.dark;
              final readReceipts = (_privacy['readReceipts'] as bool?) ?? true;
              final showOnline = (_privacy['showOnline'] as bool?) ?? true;
              final showTyping = (_privacy['showTyping'] as bool?) ?? true;
              final hidePreviews = (_privacy['hidePreviews'] as bool?) ?? false;
              final appLock = (_privacy['appLock'] as bool?) ?? false;
              final disappearing =
                  (_privacy['disappearing'] as String?) ?? 'Off';

              Future<void> updateKey(String key, dynamic value) async {
                final next = Map<String, dynamic>.from(_privacy)..[key] = value;
                setState(() => _privacy = next);
                setPage(() {});
                await widget.onPrivacyChanged(next);
              }

              return ListView(
                padding: const EdgeInsets.only(top: 12, bottom: 32),
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 4),
                    child: Text(
                      'WHO CAN SEE MY PERSONAL INFO',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                  _buildGroupedCard(dark, [
                    SwitchListTile(
                      title: const Text('Last seen & online'),
                      subtitle: Text(
                        showOnline ? 'Everyone on LAN' : 'Nobody',
                      ),
                      value: showOnline,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (v) => updateKey('showOnline', v),
                    ),
                    SwitchListTile(
                      title: const Text('Read receipts'),
                      subtitle: const Text(
                        'If turned off, you won\'t send or receive read receipts',
                      ),
                      value: readReceipts,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (v) => updateKey('readReceipts', v),
                    ),
                    SwitchListTile(
                      title: const Text('Typing indicators'),
                      subtitle: const Text('Show when you are typing a message'),
                      value: showTyping,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (v) => updateKey('showTyping', v),
                    ),
                  ]),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Text(
                      'DISAPPEARING MESSAGES & SECURITY',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                  _buildGroupedCard(dark, [
                    _waRow(
                      icon: Icons.timer_outlined,
                      title: 'Default message timer',
                      subtitle: disappearing,
                      isDark: dark,
                      onTap: () async {
                        final picked = await showModalBottomSheet<String>(
                          context: ctx,
                          builder: (sCtx) => SafeArea(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final opt in [
                                  'Off',
                                  '24 hours',
                                  '7 days',
                                  '90 days',
                                ])
                                  ListTile(
                                    title: Text(opt),
                                    trailing: disappearing == opt
                                        ? const Icon(
                                            Icons.check,
                                            color: Color(0xFF25D366),
                                          )
                                        : null,
                                    onTap: () => Navigator.pop(sCtx, opt),
                                  ),
                              ],
                            ),
                          ),
                        );
                        if (picked != null) {
                          await updateKey('disappearing', picked);
                        }
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Hide message previews'),
                      subtitle: const Text(
                        'Mask message snippets on the Chats list',
                      ),
                      value: hidePreviews,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (v) => updateKey('hidePreviews', v),
                    ),
                    SwitchListTile(
                      title: const Text('App lock'),
                      subtitle: const Text('Require confirmation to open chats'),
                      value: appLock,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (v) => updateKey('appLock', v),
                    ),
                  ]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _openChatsSettingsPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.black
              : const Color(0xFFF2F2F7),
          appBar: AppBar(title: const Text('Chats')),
          body: StatefulBuilder(
            builder: (ctx, setPage) {
              final dark = Theme.of(ctx).brightness == Brightness.dark;
              final wpLabel = _wallpaper.startsWith('b64:')
                  ? 'Custom Photo'
                  : (_wallpaper[0].toUpperCase() + _wallpaper.substring(1));
              return ListView(
                padding: const EdgeInsets.only(top: 12),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: SizedBox(
                        height: 160,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            _ChatWallpaperBackground(
                              wallpaper: _wallpaper,
                              isDark: dark,
                            ),
                            Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: dark
                                      ? const Color(0xFF005C4B)
                                      : const Color(0xFFD9FDD3),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  'Preview • $wpLabel',
                                  style: TextStyle(
                                    color: dark ? Colors.white : Colors.black87,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildGroupedCard(dark, [
                    _waRow(
                      icon: Icons.wallpaper_outlined,
                      title: 'Chat wallpaper',
                      subtitle: wpLabel,
                      isDark: dark,
                      onTap: () {
                        _showWallpaperPickerSheet(
                          ctx,
                          current: _wallpaper,
                          onSelect: (val) async {
                            setState(() => _wallpaper = val);
                            setPage(() {});
                            await widget.onWallpaperChanged(val);
                          },
                        );
                      },
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.dark_mode_outlined),
                      title: const Text('Dark Theme'),
                      subtitle: Text(dark ? 'Dark' : 'Light'),
                      value: dark,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (_) => widget.onToggleTheme(),
                    ),
                  ]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _openLanNetworkPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.black
              : const Color(0xFFF2F2F7),
          appBar: AppBar(title: const Text('Linked devices & LAN')),
          body: StatefulBuilder(
            builder: (ctx, setPage) {
              final dark = Theme.of(ctx).brightness == Brightness.dark;
              return ListView(
                padding: const EdgeInsets.only(top: 12, bottom: 32),
                children: [
                  _buildGroupedCard(dark, [
                    ListTile(
                      leading: Icon(
                        Icons.wifi,
                        color: widget.connState == WsConnectionState.connected
                            ? const Color(0xFF25D366)
                            : (widget.connState == WsConnectionState.connecting
                                ? Colors.amber
                                : Colors.redAccent),
                      ),
                      title: Text(
                        _hostingLocal
                            ? 'http://127.0.0.1:${widget.localServerPort} (This Device)'
                            : _profile.serverUrl,
                      ),
                      subtitle: Text(
                        'WebSocket: ${widget.connState.name.toUpperCase()} • AES-GCM',
                      ),
                      trailing: TextButton(
                        onPressed: () => _editField(
                          title: 'LAN Server URL',
                          initialValue: _profile.serverUrl,
                          onConfirm: (val) async {
                            final updated = _profile.copyWith(serverUrl: val);
                            setState(() => _profile = updated);
                            setPage(() {});
                            await widget.onSaveProfile(updated);
                          },
                        ),
                        child: const Text('Edit'),
                      ),
                    ),
                    SwitchListTile(
                      secondary: Icon(
                        Icons.router,
                        color: _hostingLocal
                            ? const Color(0xFF25D366)
                            : Colors.grey,
                      ),
                      title: const Text('Host Local Server (Create Network)'),
                      subtitle: Text(
                        _hostingLocal
                            ? (widget.localServerUrls.isNotEmpty
                                ? 'Other devices can join: ${widget.localServerUrls.join(', ')}'
                                : 'Serving on port ${widget.localServerPort}')
                            : 'Auto-starts if no LAN server is reachable',
                      ),
                      value: _hostingLocal,
                      activeThumbColor: const Color(0xFF25D366),
                      onChanged: (val) async {
                        setState(() => _hostingLocal = val);
                        setPage(() {});
                        await widget.onToggleHostingLocal(val);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.radar, color: Color(0xFF00A884)),
                      title: const Text('LAN Discovery'),
                      subtitle: const Text(
                        'Scan & view host IP addresses and port',
                      ),
                      trailing: TextButton(
                        onPressed: widget.onScanMdns,
                        child: const Text('Scan'),
                      ),
                      onTap: widget.onOpenDiscovery,
                    ),
                    ListTile(
                      leading: const Icon(
                        Icons.bluetooth,
                        color: Color(0xFF00A884),
                      ),
                      title: const Text('Bluetooth P2P'),
                      subtitle: const Text(
                        'Manage Bluetooth discoverability & scan',
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        if (!widget.embedded) {
                          Navigator.pop(context);
                        }
                        widget.onOpenBluetooth();
                      },
                    ),
                  ]),
                  if (widget.mdnsServers.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(20, 10, 20, 4),
                      child: Text(
                        'DISCOVERED SERVERS (mDNS)',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ),
                    _buildGroupedCard(dark, [
                      for (final s in widget.mdnsServers)
                        ListTile(
                          leading: const Icon(
                            Icons.dns,
                            color: Color(0xFF00A884),
                          ),
                          title: Text(s.name),
                          subtitle: Text(s.url),
                          trailing: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF00A884),
                            ),
                            onPressed: () async {
                              final updated = _profile.copyWith(
                                serverUrl: s.url,
                                onboarded: true,
                              );
                              setState(() => _profile = updated);
                              setPage(() {});
                              await widget.onSaveProfile(updated);
                            },
                            child: const Text('Connect'),
                          ),
                        ),
                    ]),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? Colors.black : const Color(0xFFF2F2F7);
    final pillColor = isDark
        ? const Color(0xFF2C2C2E)
        : Colors.black.withValues(alpha: 0.06);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: widget.embedded
          ? null
          : AppBar(
              backgroundColor: bgColor,
              surfaceTintColor: Colors.transparent,
              title: const Text('Settings'),
            ),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: EdgeInsets.only(bottom: widget.embedded ? 100 : 28),
          children: [
            if (widget.embedded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: _searching
                    ? Container(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: pillColor,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.search, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                autofocus: true,
                                decoration: const InputDecoration(
                                  hintText: 'Search settings...',
                                  border: InputBorder.none,
                                ),
                                onChanged: (v) => setState(() => _search = v),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => setState(() {
                                _searching = false;
                                _search = '';
                              }),
                            ),
                          ],
                        ),
                      )
                    : Row(
                        children: [
                          GestureDetector(
                            onTap: () => setState(() => _searching = true),
                            child: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: pillColor,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.search, size: 20),
                            ),
                          ),
                          Expanded(
                            child: Center(
                              child: Text(
                                _profile.username.isEmpty
                                    ? 'User'
                                    : _profile.username,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          Container(
                            height: 40,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              color: pillColor,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.qr_code_2, size: 20),
                                  tooltip: 'Copy ID',
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(text: _profile.id),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('UUID copied'),
                                      ),
                                    );
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 19,
                                  ),
                                  tooltip: 'Edit profile',
                                  onPressed: _openAccountPage,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
              ),
            _buildGroupedCard(isDark, [
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                leading: GestureDetector(
                  onTap: _showPhotoSheet,
                  child: ProfileAvatar(
                    avatar: _profile.avatar,
                    fallbackName: _profile.username,
                    radius: 26,
                  ),
                ),
                title: Text(
                  _profile.username.isEmpty ? 'User' : _profile.username,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  widget.connState == WsConnectionState.connected
                      ? 'Online on LAN • AES-GCM'
                      : 'Offline / Bluetooth Mesh',
                  style: const TextStyle(fontSize: 13, color: Colors.grey),
                ),
                trailing: IconButton(
                  icon: const Icon(
                    Icons.camera_alt_outlined,
                    color: Color(0xFF25D366),
                  ),
                  onPressed: _showPhotoSheet,
                ),
                onTap: _openAccountPage,
              ),
            ]),
            _buildGroupedCard(isDark, [
              _waRow(
                icon: Icons.star_border,
                title: 'Starred',
                subtitle: widget.starredIds.isEmpty
                    ? null
                    : '${widget.starredIds.length} starred',
                isDark: isDark,
                onTap: _openStarredMessagesPage,
              ),
              _waRow(
                icon: Icons.devices_outlined,
                title: 'Linked devices & LAN',
                subtitle: _hostingLocal
                    ? 'Hosting on port ${widget.localServerPort}'
                    : _profile.serverUrl,
                isDark: isDark,
                onTap: _openLanNetworkPage,
              ),
            ]),
            _buildGroupedCard(isDark, [
              _waRow(
                icon: Icons.key_outlined,
                title: 'Account',
                isDark: isDark,
                onTap: _openAccountPage,
              ),
              _waRow(
                icon: Icons.lock_outline,
                title: 'Privacy',
                isDark: isDark,
                onTap: _openPrivacyPage,
              ),
              _waRow(
                icon: Icons.chat_bubble_outline,
                title: 'Chats',
                subtitle: 'Wallpaper, theme',
                isDark: isDark,
                onTap: _openChatsSettingsPage,
              ),
              _waRow(
                icon: Icons.palette_outlined,
                title: 'Appearance',
                subtitle: isDark ? 'Dark' : 'Light',
                isDark: isDark,
                onTap: widget.onToggleTheme,
              ),
              _waRow(
                icon: Icons.notifications_none,
                title: 'Notifications',
                subtitle: 'Message & call alerts',
                isDark: isDark,
                onTap: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('In-app & call haptic alerts active'),
                    ),
                  );
                },
              ),
              _waRow(
                icon: Icons.swap_vert,
                title: 'Storage and data',
                subtitle: 'LAN & Bluetooth mesh',
                isDark: isDark,
                onTap: _openLanNetworkPage,
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

class _ChatWallpaperBackground extends StatelessWidget {
  static final Map<String, Uint8List> _decodedCache = {};
  final String wallpaper;
  final bool isDark;

  const _ChatWallpaperBackground({
    required this.wallpaper,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    if (wallpaper.startsWith('b64:')) {
      try {
        final bytes = _decodedCache.putIfAbsent(
          wallpaper,
          () => base64Decode(wallpaper.substring(4)),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            Image.memory(
              bytes,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
            Container(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
            ),
          ],
        );
      } catch (_) {}
    }

    final List<Color>? grad = switch (wallpaper) {
      'emerald' => isDark
          ? [const Color(0xFF071E18), const Color(0xFF0D382D)]
          : [const Color(0xFFD6F5EB), const Color(0xFFBDEBD9)],
      'midnight' => isDark
          ? [const Color(0xFF0B111A), const Color(0xFF17263A)]
          : [const Color(0xFFDCE7F5), const Color(0xFFC4D7EF)],
      'ocean' => isDark
          ? [const Color(0xFF061B29), const Color(0xFF0D354D)]
          : [const Color(0xFFD8EEFA), const Color(0xFFBEE0F5)],
      'sand' => isDark
          ? [const Color(0xFF211A12), const Color(0xFF3A2E20)]
          : [const Color(0xFFF5EAD8), const Color(0xFFEBD9BE)],
      'plum' => isDark
          ? [const Color(0xFF1D1024), const Color(0xFF331D3F)]
          : [const Color(0xFFEFE0F5), const Color(0xFFE1C8EB)],
      _ => null,
    };

    if (grad != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: grad,
              ),
            ),
          ),
          Opacity(
            opacity: 0.35,
            child: CustomPaint(painter: _DoodlePainter(isDark)),
          ),
        ],
      );
    }

    return CustomPaint(painter: _DoodlePainter(isDark));
  }
}

Future<void> _showWallpaperPickerSheet(
  BuildContext context, {
  required String current,
  required Future<void> Function(String) onSelect,
}) async {
  final presets = <({String id, String name, Color color})>[
    (id: 'default', name: 'Classic', color: const Color(0xFFEFEAE2)),
    (id: 'emerald', name: 'Emerald', color: const Color(0xFF0D382D)),
    (id: 'midnight', name: 'Midnight', color: const Color(0xFF17263A)),
    (id: 'ocean', name: 'Ocean', color: const Color(0xFF0D354D)),
    (id: 'sand', name: 'Sand', color: const Color(0xFF8C6D46)),
    (id: 'plum', name: 'Plum', color: const Color(0xFF4A2559)),
  ];

  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Chat Wallpaper',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final p in presets)
                  GestureDetector(
                    onTap: () async {
                      Navigator.pop(ctx);
                      await onSelect(p.id);
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 56,
                          height: 72,
                          decoration: BoxDecoration(
                            color: p.color,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: current == p.id
                                  ? const Color(0xFF25D366)
                                  : Colors.black26,
                              width: current == p.id ? 3 : 1,
                            ),
                          ),
                          child: current == p.id
                              ? const Icon(
                                  Icons.check_circle,
                                  color: Color(0xFF25D366),
                                )
                              : null,
                        ),
                        const SizedBox(height: 4),
                        Text(p.name, style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final picker = ImagePicker();
                      final file = await picker.pickImage(
                        source: ImageSource.gallery,
                        maxWidth: 1280,
                        imageQuality: 85,
                      );
                      if (file == null || !ctx.mounted) return;
                      final rawBytes = await file.readAsBytes();
                      if (!ctx.mounted) return;
                      final cropped = await _cropImageBytes(
                        ctx,
                        rawBytes,
                        circular: false,
                        aspectRatio: 0.56,
                      );
                      if (cropped == null) return;
                      if (ctx.mounted) Navigator.pop(ctx);
                      await onSelect('b64:${base64Encode(cropped)}');
                    },
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Choose from Photos'),
                  ),
                ),
                const SizedBox(width: 10),
                TextButton(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await onSelect('default');
                  },
                  child: const Text('Reset'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

Future<Uint8List?> _cropImageBytes(
  BuildContext context,
  Uint8List rawBytes, {
  bool circular = false,
  double aspectRatio = 1.0,
}) async {
  final boundaryKey = GlobalKey();
  final frameWidth = 260.0;
  final frameHeight = (frameWidth / aspectRatio).clamp(180.0, 400.0);

  return showDialog<Uint8List>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text(circular ? 'Crop Photo' : 'Crop Wallpaper'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Pinch to zoom and drag to position',
            style: TextStyle(fontSize: 12.5, color: Colors.grey),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(circular ? frameWidth / 2 : 12),
            child: Container(
              width: frameWidth,
              height: frameHeight,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(
                  circular ? frameWidth / 2 : 12,
                ),
                border: Border.all(color: const Color(0xFF25D366), width: 2),
              ),
              child: RepaintBoundary(
                key: boundaryKey,
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 4.0,
                  boundaryMargin: const EdgeInsets.all(80),
                  child: Image.memory(
                    rawBytes,
                    fit: BoxFit.cover,
                    width: frameWidth,
                    height: frameHeight,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF00A884),
          ),
          onPressed: () async {
            try {
              final boundary = boundaryKey.currentContext?.findRenderObject()
                  as RenderRepaintBoundary?;
              if (boundary == null) {
                Navigator.pop(ctx);
                return;
              }
              final img = await boundary.toImage(
                pixelRatio: circular ? 0.65 : 2.0,
              );
              final byteData = await img.toByteData(
                format: ImageByteFormat.png,
              );
              if (ctx.mounted) {
                Navigator.pop(ctx, byteData?.buffer.asUint8List());
              }
            } catch (_) {
              if (ctx.mounted) Navigator.pop(ctx);
            }
          },
          child: const Text('Crop & Save'),
        ),
      ],
    ),
  );
}

class NewChatScreen extends StatefulWidget {
  final List<LanPeer> peers;
  final VoidCallback onNewGroup;
  final VoidCallback onOpenBluetooth;
  final void Function(LanPeer) onSelectPeer;

  const NewChatScreen({
    super.key,
    required this.peers,
    required this.onNewGroup,
    required this.onOpenBluetooth,
    required this.onSelectPeer,
  });

  @override
  State<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends State<NewChatScreen> {
  String _query = '';
  bool _searching = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final filtered = widget.peers
        .where((p) => p.username.toLowerCase().contains(_query.toLowerCase()))
        .toList();

    return Scaffold(
      appBar: AppBar(
        backgroundColor: isDark
            ? const Color(0xFF202C33)
            : const Color(0xFF008069),
        foregroundColor: Colors.white,
        title: _searching
            ? TextField(
                autofocus: true,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  hintText: 'Search name...',
                  hintStyle: TextStyle(color: Colors.white70),
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _query = v),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Select contact',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${widget.peers.length} contacts',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) _query = '';
              });
            },
          ),
        ],
      ),
      body: ListView(
        children: [
          ListTile(
            leading: const CircleAvatar(
              radius: 22,
              backgroundColor: Color(0xFF00A884),
              foregroundColor: Colors.white,
              child: Icon(Icons.group_add),
            ),
            title: const Text(
              'New group',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
            ),
            onTap: () {
              Navigator.pop(context);
              widget.onNewGroup();
            },
          ),
          ListTile(
            leading: const CircleAvatar(
              radius: 22,
              backgroundColor: Color(0xFF00A884),
              foregroundColor: Colors.white,
              child: Icon(Icons.bluetooth_searching),
            ),
            title: const Text(
              'New Bluetooth chat',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
            ),
            subtitle: const Text('Scan & chat directly without WiFi'),
            onTap: () {
              Navigator.pop(context);
              widget.onOpenBluetooth();
            },
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Text(
              'Contacts on LAN Messenger',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.grey,
              ),
            ),
          ),
          if (filtered.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                child: Text(
                  'No LAN contacts found yet. Make sure both devices are connected to the same WiFi/LAN server.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
              ),
            )
          else
            for (final peer in filtered)
              ListTile(
                leading: ProfileAvatar(
                  avatar: peer.avatar,
                  fallbackName: peer.username,
                  radius: 22,
                ),
                title: Text(
                  peer.username,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  peer.online
                      ? 'Hey there! I am using LAN Messenger.'
                      : 'Offline (store & forward)',
                ),
                onTap: () {
                  Navigator.pop(context);
                  widget.onSelectPeer(peer);
                },
              ),
        ],
      ),
    );
  }
}

class _MapCardCanvas extends StatelessWidget {
  final double lat;
  final double lng;
  final String tileUrl;
  final double height;

  const _MapCardCanvas({
    required this.lat,
    required this.lng,
    required this.tileUrl,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(painter: _OfflineMapPainter()),
          Image.network(
            tileUrl,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.9),
                    shape: BoxShape.circle,
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                  ),
                  child: const Icon(Icons.location_on, color: Color(0xFFEA0038), size: 28),
                ),
              ],
            ),
          ),
          Positioned(
            right: 6,
            bottom: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${lat.toStringAsFixed(3)}, ${lng.toStringAsFixed(3)}',
                style: const TextStyle(color: Colors.white, fontSize: 10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OfflineMapPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFE6EFE8),
    );
    final parkPaint = Paint()..color = const Color(0xFFCDE7C9);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * 0.08, size.height * 0.14, size.width * 0.28, size.height * 0.34),
        const Radius.circular(8),
      ),
      parkPaint,
    );
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.65)
      ..strokeWidth = 1.2;
    for (var i = 1; i < 6; i++) {
      final x = size.width * (i / 6);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (var i = 1; i < 4; i++) {
      final y = size.height * (i / 4);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    final roadPaint = Paint()
      ..color = const Color(0xFFFDFDFD)
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(0, size.height * 0.68),
      Offset(size.width, size.height * 0.32),
      roadPaint,
    );
    canvas.drawLine(
      Offset(size.width * 0.35, 0),
      Offset(size.width * 0.62, size.height),
      roadPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
