import 'dart:async';

import 'discovery_service_stub.dart' if (dart.library.io) 'discovery_service_io.dart';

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

/// Pure-Dart UDP broadcast scanner that discovers DropDeck backends on the LAN
/// (returns an empty list on Web).
class DiscoveryService {
  static const defaultPort = 8877;
  static const probePayload = 'DROPDECK_DISCOVER_V1';

  Future<List<DiscoveredServer>> scan({
    int port = defaultPort,
    Duration timeout = const Duration(milliseconds: 1500),
  }) {
    return scanLanServers(port: port, timeout: timeout);
  }
}
