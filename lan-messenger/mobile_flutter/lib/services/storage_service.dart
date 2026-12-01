import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_models.dart';

class StorageService {
  static const _profileKey = 'lan_messenger_profile_v1';
  static const _messagesKey = 'lan_messenger_messages_v1';
  static const _groupsKey = 'lan_messenger_groups_v1';
  static const _themeKey = 'lan_messenger_dark_v1';
  static const _wallpaperKey = 'lan_messenger_wallpaper_v1';
  static const _privacyKey = 'lan_messenger_privacy_v1';

  static Future<String> loadWallpaper() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_wallpaperKey) ?? 'default';
  }

  static Future<void> saveWallpaper(String wallpaper) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_wallpaperKey, wallpaper);
  }

  static Future<Map<String, dynamic>> loadPrivacy() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_privacyKey);
    final defaults = <String, dynamic>{
      'readReceipts': true,
      'showOnline': true,
      'showTyping': true,
      'hidePreviews': false,
      'appLock': false,
      'disappearing': 'Off',
    };
    if (raw == null) {
      return defaults;
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return {...defaults, ...decoded};
    } catch (_) {
      return defaults;
    }
  }

  static Future<void> savePrivacy(Map<String, dynamic> privacy) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_privacyKey, jsonEncode(privacy));
  }

  static Future<Set<String>> loadStarredIds() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('lan_messenger_starred_v1');
    return raw == null ? <String>{} : raw.toSet();
  }

  static Future<void> saveStarredIds(Set<String> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('lan_messenger_starred_v1', ids.toList());
  }

  static Future<UserProfile> loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_profileKey);
    if (raw != null) {
      return UserProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    }
    return UserProfile(
      id: const Uuid().v4(),
      username: '',
      avatar: '',
      sharedKey: 'lan-secret-key',
      serverUrl: 'http://192.168.1.50:3000',
      onboarded: false,
    );
  }

  static Future<void> saveProfile(UserProfile profile) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileKey, jsonEncode(profile.toJson()));
  }

  static Future<bool> loadDarkTheme() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_themeKey) ?? false;
  }

  static Future<void> saveDarkTheme(bool isDark) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_themeKey, isDark);
  }

  static Future<List<ChatMessage>> loadMessages() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_messagesKey);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
        .toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  }

  static Future<void> saveMessages(List<ChatMessage> messages) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = messages.length > 500
        ? messages.sublist(messages.length - 500)
        : messages;
    await prefs.setString(
      _messagesKey,
      jsonEncode(trimmed.map((m) => m.toJson()).toList()),
    );
  }

  static Future<List<ChatGroup>> loadGroups() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_groupsKey);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => ChatGroup.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  static Future<void> saveGroups(List<ChatGroup> groups) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _groupsKey,
      jsonEncode(groups.map((g) => g.toJson()).toList()),
    );
  }

  static Future<String> saveVoiceBytes(
    String noteId,
    Uint8List bytes, {
    String mimeType = 'audio/mp4',
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final voiceDir = Directory('${dir.path}/voice_notes');
    if (!await voiceDir.exists()) {
      await voiceDir.create(recursive: true);
    }
    final lower = mimeType.toLowerCase();
    final ext = lower.contains('webm')
        ? 'webm'
        : lower.contains('ogg')
            ? 'ogg'
            : lower.contains('wav')
                ? 'wav'
                : 'm4a';
    final file = File('${voiceDir.path}/$noteId.$ext');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }
}

