class UserProfile {
  final String id;
  final String username;
  final String avatar;
  final String sharedKey;
  final String serverUrl;
  final bool onboarded;

  const UserProfile({
    required this.id,
    required this.username,
    required this.avatar,
    required this.sharedKey,
    required this.serverUrl,
    required this.onboarded,
  });

  UserProfile copyWith({
    String? id,
    String? username,
    String? avatar,
    String? sharedKey,
    String? serverUrl,
    bool? onboarded,
  }) {
    return UserProfile(
      id: id ?? this.id,
      username: username ?? this.username,
      avatar: avatar ?? this.avatar,
      sharedKey: sharedKey ?? this.sharedKey,
      serverUrl: serverUrl ?? this.serverUrl,
      onboarded: onboarded ?? this.onboarded,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'avatar': avatar,
        'sharedKey': sharedKey,
        'serverUrl': serverUrl,
        'onboarded': onboarded,
      };

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        id: json['id'] as String? ?? '',
        username: json['username'] as String? ?? '',
        avatar: json['avatar'] as String? ?? '',
        sharedKey: json['sharedKey'] as String? ?? 'lan-secret-key',
        serverUrl: json['serverUrl'] as String? ?? 'http://192.168.1.50:3000',
        onboarded: json['onboarded'] as bool? ?? false,
      );
}

class LanPeer {
  final String id;
  final String username;
  final String avatar;
  final bool online;
  final int lastSeen;

  const LanPeer({
    required this.id,
    required this.username,
    required this.avatar,
    required this.online,
    required this.lastSeen,
  });

  factory LanPeer.fromJson(Map<String, dynamic> json) => LanPeer(
        id: json['id'] as String? ?? '',
        username: json['username'] as String? ?? 'User',
        avatar: json['avatar'] as String? ?? '',
        online: json['online'] as bool? ?? false,
        lastSeen: (json['last_seen'] as num?)?.toInt() ?? 0,
      );
}

class ChatGroup {
  final String id;
  final String name;
  final String avatar;
  final String createdBy;
  final int createdAt;
  final List<String> memberIds;

  const ChatGroup({
    required this.id,
    required this.name,
    this.avatar = '',
    required this.createdBy,
    required this.createdAt,
    required this.memberIds,
  });

  ChatGroup copyWith({
    String? name,
    String? avatar,
    String? createdBy,
    List<String>? memberIds,
  }) =>
      ChatGroup(
        id: id,
        name: name ?? this.name,
        avatar: avatar ?? this.avatar,
        createdBy: createdBy ?? this.createdBy,
        createdAt: createdAt,
        memberIds: memberIds ?? this.memberIds,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatar': avatar,
        'createdBy': createdBy,
        'createdAt': createdAt,
        'memberIds': memberIds,
      };

  factory ChatGroup.fromJson(Map<String, dynamic> json) => ChatGroup(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? 'Group',
        avatar: json['avatar'] as String? ?? '',
        createdBy: json['createdBy'] as String? ?? '',
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
        memberIds: (json['memberIds'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
      );
}

class ChatMessage {
  final String msgId;
  final String chatId;
  final String senderId;
  final String? recipientId;
  final String? groupId;
  final String kind; // 'text' | 'voice'
  final String text;
  final String? localAudioPath;
  final int durationMs;
  final int timestamp;

  const ChatMessage({
    required this.msgId,
    required this.chatId,
    required this.senderId,
    this.recipientId,
    this.groupId,
    required this.kind,
    this.text = '',
    this.localAudioPath,
    this.durationMs = 0,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'msgId': msgId,
        'chatId': chatId,
        'senderId': senderId,
        'recipientId': recipientId,
        'groupId': groupId,
        'kind': kind,
        'text': text,
        'localAudioPath': localAudioPath,
        'durationMs': durationMs,
        'timestamp': timestamp,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        msgId: json['msgId'] as String? ?? '',
        chatId: json['chatId'] as String? ?? '',
        senderId: json['senderId'] as String? ?? '',
        recipientId: json['recipientId'] as String?,
        groupId: json['groupId'] as String?,
        kind: json['kind'] as String? ?? 'text',
        text: json['text'] as String? ?? '',
        localAudioPath: json['localAudioPath'] as String?,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      );
}

