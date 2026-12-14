import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'models.dart';

class WsClient {
  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _reconnectTimer;
  String? _baseUrl;
  String? _token;
  int _reconnectAttempt = 0;
  bool _shouldReconnect = false;
  bool _disposed = false;

  final _stateController = StreamController<PlayerState>.broadcast();
  final _cdStateController = StreamController<CdState>.broadcast();
  final _libraryUpdates = StreamController<String>.broadcast();
  final _connectedController = StreamController<bool>.broadcast();

  Stream<PlayerState> get playerStateStream => _stateController.stream;
  Stream<CdState> get cdStateStream => _cdStateController.stream;
  Stream<String> get libraryUpdatedStream => _libraryUpdates.stream;
  Stream<bool> get connectedStream => _connectedController.stream;

  void connect(String baseUrl, String token) {
    _cleanupSocket();
    _baseUrl = baseUrl;
    _token = token;
    _shouldReconnect = true;
    _reconnectAttempt = 0;
    _open();
  }

  void _open() {
    if (_disposed || !_shouldReconnect || _baseUrl == null || _token == null) {
      return;
    }
    _cleanupSocket();

    final uri = Uri.parse(_baseUrl!.replaceAll(RegExp(r'/+$'), ''));
    final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
    final wsUri = uri.replace(
      scheme: wsScheme,
      path: '${uri.path}/api/ws',
      queryParameters: {'token': _token!},
    );

    final channel = WebSocketChannel.connect(wsUri);
    _channel = channel;

    channel.ready.then((_) {
      if (_disposed || _channel != channel) return;
      _reconnectAttempt = 0;
      _connectedController.add(true);
    }).catchError((_) {
      if (_disposed || _channel != channel) return;
      _handleDisconnect(channel);
    });

    _sub = channel.stream.listen(
      (event) {
        try {
          final map = jsonDecode(event as String) as Map<String, dynamic>;
          final type = map['type'] as String?;
          final data = map['data'] as Map<String, dynamic>?;
          if (type == 'player_state' && data != null) {
            _stateController.add(PlayerState.fromJson(data));
          } else if (type == 'cd_state' && data != null) {
            _cdStateController.add(CdState.fromJson(data));
          } else if (type == 'library_updated' && data != null) {
            final sha = data['sha256'] as String? ?? '';
            if (sha.isNotEmpty) _libraryUpdates.add(sha);
          }
        } catch (_) {}
      },
      onDone: () => _handleDisconnect(channel),
      onError: (_) => _handleDisconnect(channel),
    );
  }

  void _handleDisconnect(WebSocketChannel channel) {
    if (_disposed || _channel != channel) return;
    _cleanupSocket();
    _connectedController.add(false);
    if (!_shouldReconnect) return;

    final delaySec = (1 << _reconnectAttempt).clamp(1, 30);
    _reconnectAttempt = (_reconnectAttempt + 1).clamp(0, 5);
    _reconnectTimer = Timer(Duration(seconds: delaySec), _open);
  }

  void _cleanupSocket() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _sub?.cancel();
    _sub = null;
    _channel?.sink.close();
    _channel = null;
  }

  void disconnect() {
    _shouldReconnect = false;
    _cleanupSocket();
    if (!_disposed) {
      _connectedController.add(false);
    }
  }

  void dispose() {
    _disposed = true;
    disconnect();
    _stateController.close();
    _cdStateController.close();
    _libraryUpdates.close();
    _connectedController.close();
  }
}
