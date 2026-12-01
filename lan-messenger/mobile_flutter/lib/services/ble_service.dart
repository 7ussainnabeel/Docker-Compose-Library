import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

class BlePeer {
  final String id;
  final String name;
  final int rssi;
  final bool isMessengerApp;
  final BluetoothDevice? device;
  final String? userUuid;

  const BlePeer({
    required this.id,
    required this.name,
    required this.rssi,
    required this.isMessengerApp,
    this.device,
    this.userUuid,
  });

  BlePeer copyWith({String? name, String? userUuid}) => BlePeer(
        id: id,
        name: name ?? this.name,
        rssi: rssi,
        isMessengerApp: isMessengerApp,
        device: device,
        userUuid: userUuid ?? this.userUuid,
      );
}

class MeshStats {
  final bool active;
  final int connectedNeighbors;
  final int discoveredNodes;
  final int relayedPackets;

  const MeshStats({
    this.active = false,
    this.connectedNeighbors = 0,
    this.discoveredNodes = 0,
    this.relayedPackets = 0,
  });
}

class BleService {
  static const String serviceUuid = 'bf27730d-860a-4e09-889c-2d8b6a9e0fe7';
  static const String txCharUuid = 'bf27730d-860a-4e09-889c-2d8b6a9e0fe8';
  static const String rxCharUuid = 'bf27730d-860a-4e09-889c-2d8b6a9e0fe9';
  static const int defaultTtl = 5;

  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();
  final _peersController = StreamController<List<BlePeer>>.broadcast();
  final _incomingController = StreamController<Map<String, dynamic>>.broadcast();
  final _relayToLanController = StreamController<Map<String, dynamic>>.broadcast();
  final _statusController = StreamController<String>.broadcast();
  final _meshStatsController = StreamController<MeshStats>.broadcast();

  final Map<String, BlePeer> _discovered = {};
  final Map<String, BluetoothDevice> _connected = {};
  final Set<String> _connecting = {};
  final Map<String, BluetoothCharacteristic> _rxChars = {};
  final Map<String, String> _bleToUserUuid = {};
  final Set<String> _seenMsgIds = {};
  Future<void> _txQueue = Future<void>.value();

  String? userUuidForBlePeer(String bleId) => _bleToUserUuid[bleId];

  String? bleIdForUserUuid(String userUuid) {
    for (final e in _bleToUserUuid.entries) {
      if (e.value == userUuid) return e.key;
    }
    return null;
  }
  final List<String> _seenOrder = [];
  final List<Map<String, dynamic>> _meshCache = [];
  final StringBuffer _peripheralRxBuffer = StringBuffer();

  StreamSubscription? _scanSub;
  StreamSubscription? _peripheralRxSub;
  Timer? _meshLoopTimer;

  bool _isScanning = false;
  bool _isAdvertising = false;
  bool _meshActive = false;
  int _relayedCount = 0;
  String _myUserId = '';
  String _myUsername = 'Peer';

  Stream<List<BlePeer>> get peers => _peersController.stream;
  Stream<Map<String, dynamic>> get incomingMessages => _incomingController.stream;
  Stream<Map<String, dynamic>> get relayToLan => _relayToLanController.stream;
  Stream<String> get status => _statusController.stream;
  Stream<MeshStats> get meshStats => _meshStatsController.stream;

  bool get isScanning => _isScanning;
  bool get isAdvertising => _isAdvertising;
  bool get isMeshActive => _meshActive;

  void _emitStats() {
    if (_meshStatsController.isClosed) return;
    _meshStatsController.add(MeshStats(
      active: _meshActive,
      connectedNeighbors: _connected.length,
      discoveredNodes: _discovered.values.where((p) => p.isMessengerApp).length,
      relayedPackets: _relayedCount,
    ));
  }

  Future<bool> requestPermissions() async {
    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.bluetoothAdvertise,
        Permission.locationWhenInUse,
      ].request();
      return statuses.values.every((s) => s.isGranted || s.isLimited);
    }
    final bt = await Permission.bluetooth.request();
    return bt.isGranted || bt.isLimited;
  }

  bool _markSeen(String msgId) {
    if (_seenMsgIds.contains(msgId)) return false;
    _seenMsgIds.add(msgId);
    _seenOrder.add(msgId);
    if (_seenOrder.length > 1000) {
      final oldest = _seenOrder.removeAt(0);
      _seenMsgIds.remove(oldest);
    }
    return true;
  }

  void _cacheMeshPacket(Map<String, dynamic> packet) {
    _meshCache.add(packet);
    if (_meshCache.length > 50) {
      _meshCache.removeAt(0);
    }
  }

  Future<void> _onRawPacketReceived(Map<String, dynamic> packet, {String? fromPeerId}) async {
    final payload = (packet['payload'] as Map<String, dynamic>?) ?? {};
    final remoteUid = (payload['userId'] as String?) ?? (payload['senderId'] as String?);
    if (fromPeerId != null && remoteUid != null && remoteUid.isNotEmpty) {
      _bleToUserUuid[fromPeerId] = remoteUid;
      final existing = _discovered[fromPeerId];
      if (existing != null) {
        final remoteName = (payload['username'] as String?) ??
            (payload['senderUsername'] as String?);
        _discovered[fromPeerId] = existing.copyWith(
          userUuid: remoteUid,
          name: (remoteName != null && remoteName.isNotEmpty) ? remoteName : null,
        );
        _peersController.add(_discovered.values.toList());
      }
    }
    if (packet['type'] == 'ble:hello') {
      // Reply on peripheral notify path so a Central that only connected one-way
      // also learns our userId and receives any cached mesh packets.
      if (fromPeerId == null && _isAdvertising && _myUserId.isNotEmpty) {
        unawaited(_sendPeripheralPacket({
          'type': 'ble:hello',
          'payload': {
            'userId': _myUserId,
            'username': _myUsername,
            'reply': true,
          },
        }));
        for (final cached in _meshCache) {
          unawaited(_sendPeripheralPacket(cached));
        }
      }
      return;
    }
    final msgId = (packet['meshId'] as String?) ?? (payload['msgId'] as String?) ?? '';
    if (msgId.isNotEmpty && !_markSeen(msgId)) {
      return; // Duplicate packet already seen in mesh
    }

    final targetId = packet['targetId'] as String?;
    final ttl = (packet['ttl'] as num?)?.toInt() ?? defaultTtl;
    final hops = (packet['hops'] as num?)?.toInt() ?? 0;

    // Deliver locally if addressed to us or mesh broadcast
    if (targetId == null || targetId == 'broadcast' || targetId == _myUserId) {
      _incomingController.add({
        ...packet,
        'meshHops': hops,
      });
    }

    // Bridge onto LAN if this node has WiFi/LAN connectivity
    if (packet['type'] == 'chat:message' && targetId != _myUserId) {
      _relayToLanController.add(packet);
    }

    // Multi-hop flood to other BLE neighbors if TTL > 1
    if (ttl > 1 && targetId != _myUserId) {
      final forwarded = {
        ...packet,
        'ttl': ttl - 1,
        'hops': hops + 1,
      };
      _cacheMeshPacket(forwarded);
      _relayedCount += 1;
      _emitStats();
      await _broadcastToNeighbors(forwarded, excludePeerId: fromPeerId);
    }
  }

  void _handleChunkedLineStream(StringBuffer buffer, List<int> bytes, {String? fromPeerId}) {
    buffer.write(utf8.decode(bytes, allowMalformed: true));
    final content = buffer.toString();
    if (!content.contains('\n')) return;
    final lines = content.split('\n');
    buffer.clear();
    if (lines.last.isNotEmpty) buffer.write(lines.last);
    for (var i = 0; i < lines.length - 1; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      try {
        final decoded = jsonDecode(line) as Map<String, dynamic>;
        _onRawPacketReceived(decoded, fromPeerId: fromPeerId);
      } catch (_) {}
    }
  }

  Future<void> startMesh(String myUserId, String myUsername) async {
    _myUserId = myUserId;
    _myUsername = myUsername;
    _meshActive = true;
    await startAdvertising(myUsername);
    await startScan();
    _meshLoopTimer?.cancel();
    _meshLoopTimer = Timer.periodic(const Duration(seconds: 20), (_) async {
      if (!_meshActive) return;
      await startScan();
      await _autoConnectMeshNeighbors();
    });
    _emitStats();
  }

  Future<void> stopMesh() async {
    _meshActive = false;
    _meshLoopTimer?.cancel();
    _meshLoopTimer = null;
    await stopScan();
    await stopAdvertising();
    _emitStats();
  }

  Future<void> _autoConnectMeshNeighbors() async {
    final candidates = _discovered.values
        .where((p) => p.isMessengerApp && !_connected.containsKey(p.id))
        .take(5 - _connected.length);
    for (final peer in candidates) {
      await connectPeer(peer);
    }
  }

  Future<void> startAdvertising(String username) async {
    try {
      final supported = await _peripheral.isSupported;
      if (!supported) {
        _statusController.add('BLE Peripheral advertising unsupported on this device');
        return;
      }
      final safeName = username.trim().isEmpty ? 'Peer' : username.trim();
      final advertiseData = Platform.isAndroid
          ? AndroidAdvertiseData(
              serviceUuid: serviceUuid,
              includeDeviceName: true,
            )
          : AdvertiseDataCore(
              serviceUuid: serviceUuid,
              localName: 'LM:$safeName',
            );

      await _peripheralRxSub?.cancel();
      _peripheralRxSub = _peripheral.onDataReceived.listen((bytes) {
        _handleChunkedLineStream(_peripheralRxBuffer, bytes);
      });

      await _peripheral.start(
        advertiseData: advertiseData,
        gattServer: GattServerSettings(
          serviceUuid: serviceUuid,
          txCharacteristicUuid: txCharUuid,
          rxCharacteristicUuid: rxCharUuid,
        ),
      );
      _isAdvertising = true;
      _statusController.add('Mesh node active: LM:$safeName');
      _emitStats();
    } catch (e) {
      _isAdvertising = false;
      _statusController.add('BLE advertise error: $e');
    }
  }

  Future<void> stopAdvertising() async {
    await _peripheralRxSub?.cancel();
    _peripheralRxSub = null;
    try {
      await _peripheral.stop();
    } catch (_) {}
    _isAdvertising = false;
    _emitStats();
  }

  Future<void> startScan() async {
    final ok = await requestPermissions();
    if (!ok) {
      _statusController.add('Bluetooth permissions denied');
      return;
    }

    try {
      final adapterState = await FlutterBluePlus.adapterState.first;
      if (adapterState != BluetoothAdapterState.on) {
        _statusController.add('Please turn on Bluetooth');
        return;
      }

      _isScanning = true;
      _statusController.add('Scanning BLE mesh nodes...');

      await _scanSub?.cancel();
      _scanSub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          final advName = r.advertisementData.advName;
          final platName = r.device.platformName;
          final name = advName.isNotEmpty
              ? advName
              : (platName.isNotEmpty ? platName : 'Unknown (${r.device.remoteId.str})');
          final hasService = r.advertisementData.serviceUuids
              .any((g) => g.str.toLowerCase() == serviceUuid);
          final isApp = hasService || name.startsWith('LM:');

          if (isApp || advName.isNotEmpty || platName.isNotEmpty) {
            final id = r.device.remoteId.str;
            final cleanName = name.replaceFirst('LM:', '').trim();
            final lowerName = cleanName.toLowerCase();
            String? inheritedUuid = _discovered[id]?.userUuid ?? _bleToUserUuid[id];
            var effectiveIsApp = isApp || (_discovered[id]?.isMessengerApp ?? false);
            if (cleanName.isNotEmpty && !cleanName.startsWith('Unknown (')) {
              final staleKeys = _discovered.entries
                  .where(
                    (e) =>
                        e.key != id &&
                        e.value.name.trim().toLowerCase() == lowerName &&
                        !_connected.containsKey(e.key),
                  )
                  .map((e) => e.key)
                  .toList();
              for (final k in staleKeys) {
                inheritedUuid ??= _discovered[k]?.userUuid ?? _bleToUserUuid[k];
                effectiveIsApp = effectiveIsApp || _discovered[k]!.isMessengerApp;
                _discovered.remove(k);
              }
            }
            final peer = BlePeer(
              id: id,
              name: cleanName,
              rssi: r.rssi,
              isMessengerApp: effectiveIsApp,
              device: r.device,
              userUuid: inheritedUuid,
            );
            _discovered[id] = peer;
            if (_meshActive &&
                effectiveIsApp &&
                !_connected.containsKey(id) &&
                !_connecting.contains(id) &&
                _connected.length < 5) {
              unawaited(connectPeer(peer));
            }
          }
        }
        final sorted = _discovered.values.toList()
          ..sort((a, b) {
            if (a.isMessengerApp != b.isMessengerApp) {
              return a.isMessengerApp ? -1 : 1;
            }
            return b.rssi.compareTo(a.rssi);
          });
        final seenNames = <String>{};
        final deduped = <BlePeer>[];
        for (final p in sorted) {
          final key = p.name.trim().toLowerCase();
          if (key.isEmpty || key.startsWith('unknown (') || seenNames.add(key)) {
            deduped.add(p);
          }
        }
        _peersController.add(deduped);
        _emitStats();
      });

      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      _isScanning = false;
      _statusController.add('Mesh scan: ${_discovered.length} nearby devices');
      if (_meshActive) {
        await _autoConnectMeshNeighbors();
      }
    } catch (e) {
      _isScanning = false;
      _statusController.add('Bluetooth scan error: $e');
    }
  }

  Future<void> stopScan() async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    _isScanning = false;
  }

  Future<bool> connectPeer(BlePeer peer) async {
    final device = peer.device;
    if (device == null) return false;
    if (_connected.containsKey(peer.id)) return true;
    if (_connecting.contains(peer.id)) return false;
    _connecting.add(peer.id);
    try {
      if (_isScanning) {
        await stopScan();
      }
      _statusController.add('Linking mesh node ${peer.name}...');
      await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 8));
      if (Platform.isAndroid) {
        try {
          await device.requestMtu(512);
        } catch (_) {}
      }
      _connected[peer.id] = device;
      device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _connected.remove(peer.id);
          _rxChars.remove(peer.id);
          _emitStats();
        }
      });
      final services = await device.discoverServices();
      for (final svc in services) {
        if (svc.uuid.str.toLowerCase() == serviceUuid) {
          for (final ch in svc.characteristics) {
            final cuuid = ch.uuid.str.toLowerCase();
            if (cuuid == rxCharUuid &&
                (ch.properties.write || ch.properties.writeWithoutResponse)) {
              _rxChars[peer.id] = ch;
            } else if (cuuid == txCharUuid && ch.properties.notify) {
              await ch.setNotifyValue(true);
              final buffer = StringBuffer();
              ch.onValueReceived.listen((bytes) {
                _handleChunkedLineStream(buffer, bytes, fromPeerId: peer.id);
              });
            }
          }
        }
      }

      // Exchange MeshChat user UUID so BLE & LAN share the same chat thread
      if (_myUserId.isNotEmpty) {
        await _writeToDevice(device, {
          'type': 'ble:hello',
          'payload': {
            'userId': _myUserId,
            'username': _myUsername,
          },
        });
        if (!_bleToUserUuid.containsKey(peer.id)) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }

      // Sync recent cached mesh packets to newly joined neighbor (delay-tolerant store & forward)
      for (final cached in _meshCache) {
        await _writeToDevice(device, cached);
      }

      _statusController.add('Mesh linked: ${peer.name} (${_connected.length} neighbors)');
      _emitStats();
      return true;
    } catch (e) {
      _connected.remove(peer.id);
      _statusController.add('BLE link failed: $e');
      _emitStats();
      return false;
    } finally {
      _connecting.remove(peer.id);
    }
  }

  Future<T> _enqueueTx<T>(Future<T> Function() fn) {
    final completer = Completer<T>();
    _txQueue = _txQueue.then((_) async {
      try {
        completer.complete(await fn());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<bool> _writeToDevice(BluetoothDevice device, Map<String, dynamic> packet) {
    return _enqueueTx(() async {
      if (!device.isConnected) {
        _connected.remove(device.remoteId.str);
        _rxChars.remove(device.remoteId.str);
        return false;
      }
      final encoded = Uint8List.fromList(utf8.encode('${jsonEncode(packet)}\n'));
      final mtuChunk = (device.mtuNow - 5).clamp(20, 180);
      try {
        var ch = _rxChars[device.remoteId.str];
        if (ch == null) {
          final services = await device.discoverServices();
          for (final svc in services) {
            if (svc.uuid.str.toLowerCase() == serviceUuid) {
              for (final c in svc.characteristics) {
                if (c.uuid.str.toLowerCase() == rxCharUuid &&
                    (c.properties.write || c.properties.writeWithoutResponse)) {
                  ch = c;
                  _rxChars[device.remoteId.str] = c;
                  break;
                }
              }
            }
          }
        }
        if (ch != null) {
          final useWithoutResp = !ch.properties.write;
          for (var offset = 0; offset < encoded.length; offset += mtuChunk) {
            final end = (offset + mtuChunk).clamp(0, encoded.length);
            await ch.write(
              encoded.sublist(offset, end),
              withoutResponse: useWithoutResp,
            );
            if (useWithoutResp && end < encoded.length) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          }
          return true;
        }
      } catch (_) {
        _rxChars.remove(device.remoteId.str);
      }
      return false;
    });
  }

  Future<void> _sendPeripheralPacket(Map<String, dynamic> packet) {
    return _enqueueTx(() async {
      if (!_isAdvertising) return;
      final encoded = Uint8List.fromList(utf8.encode('${jsonEncode(packet)}\n'));
      const periphChunk = 20;
      try {
        for (var offset = 0; offset < encoded.length; offset += periphChunk) {
          final end = (offset + periphChunk).clamp(0, encoded.length);
          await _peripheral.sendData(encoded.sublist(offset, end));
          if (end < encoded.length) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
      } catch (_) {}
    });
  }

  Future<void> _broadcastToNeighbors(
    Map<String, dynamic> packet, {
    String? excludePeerId,
  }) async {
    for (final entry in _connected.entries.toList()) {
      if (entry.key == excludePeerId) continue;
      await _writeToDevice(entry.value, packet);
    }

    if (_isAdvertising) {
      await _sendPeripheralPacket(packet);
    }
  }

  Future<bool> sendPacket(
    String peerId,
    Map<String, dynamic> packet, {
    bool forceBroadcastTarget = false,
  }) async {
    final payload = (packet['payload'] as Map<String, dynamic>?) ?? {};
    final meshId = (payload['msgId'] as String?) ?? DateTime.now().microsecondsSinceEpoch.toString();
    _markSeen(meshId);

    final meshPacket = {
      ...packet,
      'meshId': meshId,
      'ttl': defaultTtl,
      'hops': 0,
      'targetId': (peerId == 'mesh' || forceBroadcastTarget) ? 'broadcast' : peerId,
      'originName': _myUsername,
    };
    _cacheMeshPacket(meshPacket);

    if (peerId == 'mesh') {
      await _broadcastToNeighbors(meshPacket);
      return _connected.isNotEmpty || _isAdvertising;
    }

    var sentDirect = false;
    final device = _connected[peerId];
    if (device != null) {
      sentDirect = await _writeToDevice(device, meshPacket);
    }
    if (!sentDirect) {
      await _broadcastToNeighbors(meshPacket);
    } else if (_isAdvertising) {
      unawaited(_sendPeripheralPacket(meshPacket));
    }
    return sentDirect || _connected.isNotEmpty || _isAdvertising;
  }

  void dispose() {
    _scanSub?.cancel();
    _peripheralRxSub?.cancel();
    _meshLoopTimer?.cancel();
    stopScan();
    stopAdvertising();
    for (final d in _connected.values) {
      d.disconnect().catchError((_) {});
    }
    _peersController.close();
    _incomingController.close();
    _relayToLanController.close();
    _statusController.close();
    _meshStatsController.close();
  }
}
