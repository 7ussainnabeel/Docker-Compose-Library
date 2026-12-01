import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:bonsoir/bonsoir.dart';

class DiscoveredServer {
  final String name;
  final String host;
  final int port;

  const DiscoveredServer({
    required this.name,
    required this.host,
    required this.port,
  });

  String get url => 'http://$host:$port';
}

class LanDiscoveryService {
  BonsoirDiscovery? _discovery;
  StreamSubscription? _sub;
  final Map<String, DiscoveredServer> _servers = {};
  final _controller = StreamController<List<DiscoveredServer>>.broadcast();

  Stream<List<DiscoveredServer>> get servers => _controller.stream;

  Future<void> start() async {
    await stop();
    try {
      final discovery = BonsoirDiscovery(type: '_lan-messenger._tcp');
      _discovery = discovery;
      await discovery.initialize();

      _sub = discovery.eventStream?.listen((event) {
        if (event is BonsoirDiscoveryServiceFoundEvent) {
          event.service.resolve(discovery.serviceResolver);
        } else if (event is BonsoirDiscoveryServiceResolvedEvent) {
          final svc = event.service;
          final host = svc.toJson()['host'] as String?;
          if (host != null && host.isNotEmpty) {
            final cleanHost = host.endsWith('.') ? host.substring(0, host.length - 1) : host;
            _servers['$cleanHost:${svc.port}'] = DiscoveredServer(
              name: svc.name,
              host: cleanHost,
              port: svc.port,
            );
            _controller.add(_servers.values.toList());
          }
        }
      });

      await discovery.start();
    } catch (_) {
      // mDNS may be unavailable on emulators or restricted networks
    }
  }

  Future<void> scanNetwork({int port = 3000}) async {
    unawaited(start());
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final subnets = <String>{};
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            subnets.add('${parts[0]}.${parts[1]}.${parts[2]}');
          }
        }
      }
      if (subnets.isEmpty) {
        return;
      }

      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 550);
      try {
        for (final prefix in subnets) {
          const batchSize = 32;
          for (var startIp = 1; startIp <= 254; startIp += batchSize) {
            final futures = <Future<void>>[];
            for (var i = startIp; i < startIp + batchSize && i <= 254; i++) {
              final host = '$prefix.$i';
              futures.add(_probeHost(client, host, port));
            }
            await Future.wait(futures);
          }
        }
      } finally {
        client.close(force: true);
      }
    } catch (_) {}
  }

  Future<void> _probeHost(HttpClient client, String host, int port) async {
    try {
      final req = await client
          .getUrl(Uri.parse('http://$host:$port/api/discovery'))
          .timeout(const Duration(milliseconds: 600));
      final res = await req.close().timeout(const Duration(milliseconds: 600));
      if (res.statusCode == 200) {
        final body = await utf8.decodeStream(res);
        final json = jsonDecode(body) as Map<String, dynamic>;
        final name = (json['hostname'] as String?) ?? 'MeshChat ($host)';
        _servers['$host:$port'] = DiscoveredServer(
          name: name,
          host: host,
          port: port,
        );
        if (!_controller.isClosed) {
          _controller.add(_servers.values.toList());
        }
      } else {
        await res.drain<void>();
      }
    } catch (_) {}
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _discovery?.stop();
    } catch (_) {}
    _discovery = null;
  }

  void dispose() {
    stop();
    _controller.close();
  }
}
