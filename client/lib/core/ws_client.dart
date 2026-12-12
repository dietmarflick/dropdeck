import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'models.dart';

class WsClient {
  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  final _stateController = StreamController<PlayerState>.broadcast();
  final _libraryUpdates = StreamController<String>.broadcast();
  final _connectedController = StreamController<bool>.broadcast();

  Stream<PlayerState> get playerStateStream => _stateController.stream;
  Stream<String> get libraryUpdatedStream => _libraryUpdates.stream;
  Stream<bool> get connectedStream => _connectedController.stream;

  void connect(String baseUrl, String token) {
    disconnect();
    final uri = Uri.parse(baseUrl.replaceAll(RegExp(r'/+$'), ''));
    final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
    final wsUri = uri.replace(
      scheme: wsScheme,
      path: '${uri.path}/api/ws',
      queryParameters: {'token': token},
    );

    _channel = WebSocketChannel.connect(wsUri);
    _connectedController.add(true);

    _sub = _channel!.stream.listen(
      (event) {
        try {
          final map = jsonDecode(event as String) as Map<String, dynamic>;
          final type = map['type'] as String?;
          final data = map['data'] as Map<String, dynamic>?;
          if (type == 'player_state' && data != null) {
            _stateController.add(PlayerState.fromJson(data));
          } else if (type == 'library_updated' && data != null) {
            final sha = data['sha256'] as String? ?? '';
            if (sha.isNotEmpty) _libraryUpdates.add(sha);
          }
        } catch (_) {}
      },
      onDone: () => _connectedController.add(false),
      onError: (_) => _connectedController.add(false),
    );
  }

  void disconnect() {
    _sub?.cancel();
    _sub = null;
    _channel?.sink.close();
    _channel = null;
    _connectedController.add(false);
  }

  void dispose() {
    disconnect();
    _stateController.close();
    _libraryUpdates.close();
    _connectedController.close();
  }
}
