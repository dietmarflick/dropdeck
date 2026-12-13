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
    if (!settings.isConfigured) {
      notifyListeners();
      return;
    }

    if (settings.token.isNotEmpty) {
      api.baseUrl = settings.baseUrl;
      api.token = settings.token;
      api.username = settings.username;
      lastError = null;
      try {
        playerState = await api.getPlayerState();
        ws.connect(settings.baseUrl, settings.token);
        connected = true;
        notifyListeners();
        return;
      } on ApiException catch (e) {
        if (e.statusCode != 401) {
          connected = false;
          lastError = e.toString();
          notifyListeners();
          return;
        }
      } catch (e) {
        connected = false;
        lastError = e.toString();
        notifyListeners();
        return;
      }
    }

    await connectWithSettings(settings.copyWith(token: ''));
  }

  Future<bool> connectWithSettings(ConnectionSettings next) async {
    settings = next;
    await settingsService.save(next);
    api.baseUrl = next.baseUrl;
    lastError = null;

    try {
      final token = await api.login(next.username, next.password);
      settings = next.copyWith(token: token);
      await settingsService.save(settings);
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
