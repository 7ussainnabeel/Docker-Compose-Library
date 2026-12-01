import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';

enum WsConnectionState { disconnected, connecting, connected, error }

class WsService {
  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _reconnectTimer;
  bool _shouldReconnect = false;
  bool _isConnected = false;
  String? _wsUrl;
  Map<String, dynamic>? _registerPayload;

  final _messageController = StreamController<Map<String, dynamic>>.broadcast();
  final _statusController = StreamController<WsConnectionState>.broadcast();

  Stream<Map<String, dynamic>> get messages => _messageController.stream;
  Stream<WsConnectionState> get status => _statusController.stream;
  bool get isConnected => _isConnected;

  static String toWsUrl(String serverUrl) {
    var clean = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      clean = 'http://$clean';
    }
    return '${clean
        .replaceFirst(RegExp(r'^http://', caseSensitive: false), 'ws://')
        .replaceFirst(RegExp(r'^https://', caseSensitive: false), 'wss://')}/ws';
  }

  static String toHttpUrl(String serverUrl) {
    var clean = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      clean = 'http://$clean';
    }
    return clean;
  }

  void connect(String serverUrl, Map<String, dynamic> registerPayload) {
    final nextUrl = toWsUrl(serverUrl);
    if (_wsUrl != null && _wsUrl != nextUrl) {
      disconnect();
    }
    _shouldReconnect = true;
    _wsUrl = nextUrl;
    _registerPayload = registerPayload;
    _open();
  }

  void _open() {
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close(1000, 'Reconnect');

    final url = _wsUrl;
    if (url == null) return;

    _statusController.add(WsConnectionState.connecting);
    try {
      final ch = WebSocketChannel.connect(Uri.parse(url));
      _channel = ch;
      _isConnected = true;
      _statusController.add(WsConnectionState.connected);

      if (_registerPayload != null) {
        send('register', _registerPayload!);
      }

      _sub = ch.stream.listen(
        (raw) {
          _isConnected = true;
          try {
            final parsed = jsonDecode(raw.toString()) as Map<String, dynamic>;
            _messageController.add(parsed);
          } catch (_) {
            // ignore malformed JSON
          }
        },
        onError: (_) {
          _isConnected = false;
          _statusController.add(WsConnectionState.error);
          _scheduleReconnect();
        },
        onDone: () {
          _isConnected = false;
          _statusController.add(WsConnectionState.disconnected);
          _scheduleReconnect();
        },
      );
    } catch (_) {
      _isConnected = false;
      _statusController.add(WsConnectionState.error);
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (!_shouldReconnect) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 3), _open);
  }

  bool send(String type, Map<String, dynamic> payload) {
    final ch = _channel;
    if (ch == null || !_isConnected) return false;
    try {
      ch.sink.add(jsonEncode({'type': type, 'payload': payload}));
      return true;
    } catch (_) {
      _isConnected = false;
      return false;
    }
  }

  void disconnect() {
    _shouldReconnect = false;
    _isConnected = false;
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
    _statusController.add(WsConnectionState.disconnected);
  }

  void dispose() {
    disconnect();
    _messageController.close();
    _statusController.close();
  }
}

