import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'discovery_service.dart';

Future<List<DiscoveredServer>> scanLanServers({
  required int port,
  required Duration timeout,
}) async {
  final results = <String, DiscoveredServer>{};
  RawDatagramSocket? socket;

  try {
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;

    final targets = await _broadcastTargets();
    final probeBytes = utf8.encode(DiscoveryService.probePayload);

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
