import 'package:dropdeck_client/core/discovery_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DiscoveredServer.fromJson', () {
    test('parses valid discovery response', () {
      final srv = DiscoveredServer.fromJson(
        {
          'service': 'dropdeck',
          'name': 'raspberrypi',
          'port': 8877,
          'audio_mode': 'hardware',
        },
        host: '192.168.1.42',
      );
      expect(srv.name, 'raspberrypi');
      expect(srv.host, '192.168.1.42');
      expect(srv.port, 8877);
      expect(srv.audioMode, 'hardware');
      expect(srv.baseUrl, 'http://192.168.1.42:8877');
    });

    test('falls back to host and default port 8877 when fields are omitted', () {
      final srv = DiscoveredServer.fromJson({}, host: '10.0.0.5');
      expect(srv.name, '10.0.0.5');
      expect(srv.port, 8877);
      expect(srv.baseUrl, 'http://10.0.0.5:8877');
    });
  });
}
