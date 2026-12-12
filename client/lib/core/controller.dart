import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'models.dart';
import 'settings_service.dart';
import 'ws_client.dart';

class DropDeckController extends ChangeNotifier {
  final SettingsService settingsService = SettingsService();
  final ApiClient api = ApiClient();
  final WsClient ws = WsClient();

  ConnectionSettings settings = const ConnectionSettings();
  PlayerState playerState = const PlayerState();
  bool connected = false;
  String? lastError;
  int libraryRevision = 0;

  StreamSubscription? _stateSub;
  StreamSubscription? _wsConnSub;
  StreamSubscription? _libSub;

  DropDeckController() {
    _stateSub = ws.playerStateStream.listen((st) {
      playerState = st;
      notifyListeners();
    });
    _wsConnSub = ws.connectedStream.listen((c) {
      connected = c;
      notifyListeners();
    });
    _libSub = ws.libraryUpdatedStream.listen((_) {
      libraryRevision++;
      notifyListeners();
    });
  }

  Future<void> init() async {
    settings = await settingsService.load();
    if (settings.isConfigured) {
      await connectWithSettings(settings);
    } else {
      notifyListeners();
    }
  }

  Future<bool> connectWithSettings(ConnectionSettings next) async {
    settings = next;
    await settingsService.save(next);
    api.baseUrl = next.baseUrl;
    lastError = null;

    try {
      final token = await api.login(next.username, next.password);
      ws.connect(next.baseUrl, token);
      connected = true;
      notifyListeners();
      return true;
    } catch (e) {
      connected = false;
      lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _wsConnSub?.cancel();
    _libSub?.cancel();
    ws.dispose();
    super.dispose();
  }
}
