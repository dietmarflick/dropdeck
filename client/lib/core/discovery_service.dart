import 'dart:async';
import 'dart:convert';
import 'dart:io';

class DiscoveredServer {
  final String name;
  final String host;
  final int port;
  final String audioMode;

  const DiscoveredServer({
    required this.name,
    required this.host,
    required this.port,
    required this.audioMode,
  });

  String get baseUrl => 'http://$host:$port';

  factory DiscoveredServer.fromJson(Map<String, dynamic> json, {required String host}) {
    return DiscoveredServer(
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : host,
      host: host,
      port: (json['port'] as num?)?.toInt() ?? 8877,
      audioMode: json['audio_mode'] as String? ?? 'unknown',
    );
  }
}

/// Pure-Dart UDP broadcast scanner that discovers DropDeck backends on the LAN.
class DiscoveryService {
  static const defaultPort = 8877;
  static const probePayload = 'DROPDECK_DISCOVER_V1';

  Future<List<DiscoveredServer>> scan({
    int port = defaultPort,
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final results = <String, DiscoveredServer>{};
    RawDatagramSocket? socket;

    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final targets = await _broadcastTargets();
      final probeBytes = utf8.encode(probePayload);

      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        try {
          final decoded = jsonDecode(utf8.decode(dg.data));
          if (decoded is Map<String, dynamic> && decoded['service'] == 'dropdeck') {
            final server = DiscoveredServer.fromJson(decoded, host: dg.address.address);
            results[server.baseUrl] = server;
          }
        } catch (_) {
          // Ignore malformed/unrelated UDP responses.
        }
      });

      for (final target in targets) {
        try {
          socket.send(probeBytes, target, port);
        } catch (_) {}
      }

      await Future.delayed(timeout);
      await sub.cancel();
    } catch (_) {
      // Return whatever was found before any socket error.
    } finally {
      socket?.close();
    }

    final list = results.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  Future<List<InternetAddress>> _broadcastTargets() async {
    final targets = <String, InternetAddress>{
      '255.255.255.255': InternetAddress('255.255.255.255'),
    };
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            final bcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
            targets.putIfAbsent(bcast, () => InternetAddress(bcast));
          }
        }
      }
    } catch (_) {}
    return targets.values.toList();
  }
}
