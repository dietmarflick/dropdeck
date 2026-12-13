import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'background_sync_service.dart';
import 'local_library_service.dart';
import 'local_player_service.dart';
import 'models.dart';
import 'settings_service.dart';
import 'ws_client.dart';

class DropDeckController extends ChangeNotifier {
  final SettingsService settingsService = SettingsService();
  final ApiClient api = ApiClient();
  final WsClient ws = WsClient();
  final LocalLibraryService localLibrary = LocalLibraryService();
  late final BackgroundSyncService backgroundSync;
  late final LocalPlayerService localPlayer;

  ConnectionSettings settings = const ConnectionSettings();
  PlayerState remotePlayerState = const PlayerState();
  bool connected = false;
  String? lastError;
  int libraryRevision = 0;

  // Local library state
  List<LocalTrack> localTracks = const [];
  List<String> scannedDirectories = const [];
  bool scanningLocal = false;
  bool localPermissionDenied = false;

  // Playback target for the Library view & currently active player bar
  PlaybackTarget playbackTarget = PlaybackTarget.local;
  PlaybackTarget activePlayerTarget = PlaybackTarget.local;
  bool gapless = false;

  StreamSubscription? _stateSub;
  StreamSubscription? _wsConnSub;
  StreamSubscription? _libSub;

  DropDeckController({LocalPlaybackEngine? localEngine}) {
    backgroundSync = BackgroundSyncService(ApiSyncBackendClient(api));
    localPlayer = LocalPlayerService(engine: localEngine);

    backgroundSync.addListener(notifyListeners);
    localPlayer.addListener(notifyListeners);

    _stateSub = ws.playerStateStream.listen((st) {
      remotePlayerState = st;
      notifyListeners();
    });
    _wsConnSub = ws.connectedStream.listen((c) {
      connected = c;
      _updateBackgroundSync();
      notifyListeners();
    });
    _libSub = ws.libraryUpdatedStream.listen((_) {
      libraryRevision++;
      notifyListeners();
    });
  }

  /// Active player state displayed in [MiniPlayerBar] and [NowPlayingScreen].
  PlayerState get playerState =>
      activePlayerTarget == PlaybackTarget.local ? localPlayer.state : remotePlayerState;

  bool get isLocalActive => activePlayerTarget == PlaybackTarget.local;

  Future<void> init() async {
    settings = await settingsService.load();
    playbackTarget = settings.playbackTarget;
    activePlayerTarget = settings.playbackTarget;
    gapless = settings.gaplessPlayback;
    await localPlayer.setMode(gapless: gapless);

    // Start discovering local music right away in the background.
    unawaited(scanLocalLibrary());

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
        remotePlayerState = await api.getPlayerState();
        ws.connect(settings.baseUrl, settings.token);
        connected = true;
        if (gapless != remotePlayerState.gapless) {
          unawaited(api.setMode(gapless: gapless).catchError((_) => remotePlayerState));
        }
        _updateBackgroundSync();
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
    final prevBaseUrl = settings.baseUrl;
    settings = next;
    await settingsService.save(next);
    api.baseUrl = next.baseUrl;
    lastError = null;
    if (prevBaseUrl != next.baseUrl) {
      backgroundSync.reset();
    }

    try {
      final token = await api.login(next.username, next.password);
      settings = next.copyWith(token: token);
      await settingsService.save(settings);
      ws.connect(next.baseUrl, token);
      connected = true;
      unawaited(api.setMode(gapless: gapless).catchError((_) => remotePlayerState));
      _updateBackgroundSync();
      notifyListeners();
      return true;
    } catch (e) {
      connected = false;
      lastError = e.toString();
      _updateBackgroundSync();
      notifyListeners();
      return false;
    }
  }

  Future<void> scanLocalLibrary() async {
    if (scanningLocal) return;
    scanningLocal = true;
    localPermissionDenied = false;
    notifyListeners();

    try {
      final res = await localLibrary.scan(customFolders: settings.customMusicFolders);
      localPermissionDenied = res.permissionDenied;
      localTracks = res.tracks;
      scannedDirectories = res.scannedDirectories;
      backgroundSync.setTracks(localTracks);
      _updateBackgroundSync();
    } finally {
      scanningLocal = false;
      notifyListeners();
    }
  }

  Future<void> addCustomMusicFolder(String folderPath) async {
    final trimmed = folderPath.trim();
    if (trimmed.isEmpty || settings.customMusicFolders.contains(trimmed)) return;
    final nextFolders = [...settings.customMusicFolders, trimmed];
    settings = settings.copyWith(customMusicFolders: nextFolders);
    await settingsService.save(settings);
    notifyListeners();
    await scanLocalLibrary();
  }

  Future<void> removeCustomMusicFolder(String folderPath) async {
    final nextFolders = settings.customMusicFolders.where((f) => f != folderPath).toList();
    settings = settings.copyWith(customMusicFolders: nextFolders);
    await settingsService.save(settings);
    notifyListeners();
    await scanLocalLibrary();
  }

  Future<void> setPlaybackTarget(PlaybackTarget target) async {
    if (playbackTarget == target && activePlayerTarget == target) return;
    playbackTarget = target;
    activePlayerTarget = target;
    settings = settings.copyWith(playbackTarget: target);
    await settingsService.save(settings);

    if (target == PlaybackTarget.remote) {
      if (localPlayer.state.isPlaying) {
        await localPlayer.pause();
      }
      if (connected) {
        unawaited(api.setMode(gapless: gapless).catchError((_) => remotePlayerState));
      }
    }
    _updateBackgroundSync();
    notifyListeners();
  }

  Future<void> setGapless(bool enabled) async {
    gapless = enabled;
    settings = settings.copyWith(gaplessPlayback: enabled);
    await settingsService.save(settings);
    await localPlayer.setMode(gapless: enabled);
    if (connected) {
      try {
        remotePlayerState = await api.setMode(gapless: enabled);
      } catch (_) {}
    }
    notifyListeners();
  }

  /// Plays a local track according to [playbackTarget]:
  /// - Local: plays immediately on device via [LocalPlayerService] (with optional [contextQueue]).
  /// - Remote: prioritizes syncing the track to the server and starts remote playback.
  Future<void> playLocalTrack(LocalTrack track, {List<LocalTrack>? contextQueue}) async {
    if (playbackTarget == PlaybackTarget.local) {
      activePlayerTarget = PlaybackTarget.local;
      if (contextQueue != null && contextQueue.isNotEmpty) {
        final startIdx = contextQueue.indexWhere((t) => t.filePath == track.filePath);
        await localPlayer.playQueue(contextQueue, startIndex: startIdx >= 0 ? startIdx : 0);
      } else {
        await localPlayer.playTrack(track);
      }
      notifyListeners();
      return;
    }

    if (!connected) {
      throw StateError('Not connected to DropDeck server. Connect in Settings or switch to Local playback.');
    }

    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    activePlayerTarget = PlaybackTarget.remote;
    notifyListeners();

    final remoteTrack = await backgroundSync.ensureSynced(track);
    if (contextQueue != null && contextQueue.length > 1) {
      // If all tracks in contextQueue are already synced, atomically replace remote queue
      // so gapless playback works across the full album/list; otherwise play the track now
      // and prioritize syncing the remaining tracks in the background.
      final syncedIds = <String>[];
      var allSynced = true;
      var startIdx = 0;
      for (var i = 0; i < contextQueue.length; i++) {
        final lt = contextQueue[i];
        if (lt.filePath == track.filePath) {
          startIdx = i;
          syncedIds.add(remoteTrack.sha256);
        } else {
          final rt = backgroundSync.remoteTrackForPath(lt.filePath);
          if (rt == null) {
            allSynced = false;
            break;
          }
          syncedIds.add(rt.sha256);
        }
      }
      if (allSynced) {
        remotePlayerState = await api.replaceQueue(syncedIds, startIndex: startIdx);
      } else {
        remotePlayerState = await api.playTrack(remoteTrack.sha256);
        backgroundSync.prioritizeTracks(
          contextQueue.where((t) => t.filePath != track.filePath).toList(),
        );
      }
    } else {
      remotePlayerState = await api.playTrack(remoteTrack.sha256);
    }
    notifyListeners();
  }

  Future<void> queueLocalTrack(LocalTrack track, {bool playNext = false}) async {
    if (playbackTarget == PlaybackTarget.local) {
      if (playNext) {
        await localPlayer.queuePlayNext(track);
      } else {
        await localPlayer.queueAdd(track);
      }
      return;
    }

    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    final remoteTrack = await backgroundSync.ensureSynced(track);
    remotePlayerState = await api.queueAction(
      playNext ? 'play_next' : 'add',
      sha256: remoteTrack.sha256,
    );
    notifyListeners();
  }

  /// Plays a track from the Remote view (always targets the remote server).
  Future<void> playRemoteTrack(Track track) async {
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    activePlayerTarget = PlaybackTarget.remote;
    remotePlayerState = await api.playTrack(track.sha256);
    notifyListeners();
  }

  Future<void> playRemotePlaylist(String playlistId, {bool replaceQueue = true}) async {
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    activePlayerTarget = PlaybackTarget.remote;
    remotePlayerState = await api.playPlaylist(playlistId, replaceQueue: replaceQueue);
    notifyListeners();
  }

  // --- Unified Transport Controls (routed to activePlayerTarget) ---

  Future<void> pause() async {
    if (isLocalActive) {
      await localPlayer.pause();
    } else {
      remotePlayerState = await api.pause();
      notifyListeners();
    }
  }

  Future<void> resume() async {
    if (isLocalActive) {
      await localPlayer.resume();
    } else {
      remotePlayerState = await api.resume();
      notifyListeners();
    }
  }

  Future<void> next() async {
    if (isLocalActive) {
      await localPlayer.next();
    } else {
      remotePlayerState = await api.next();
      notifyListeners();
    }
  }

  Future<void> previous() async {
    if (isLocalActive) {
      await localPlayer.previous();
    } else {
      remotePlayerState = await api.previous();
      notifyListeners();
    }
  }

  Future<void> seek(int positionMs) async {
    if (isLocalActive) {
      await localPlayer.seek(positionMs);
    } else {
      remotePlayerState = await api.seek(positionMs);
      notifyListeners();
    }
  }

  Future<void> setVolume(double volume) async {
    if (isLocalActive) {
      await localPlayer.setVolume(volume);
    } else {
      await setRemoteVolume(volume);
    }
  }

  /// Directly adjusts the remote backend playback/mixer volume regardless of
  /// whether local or remote playback is currently active.
  Future<void> setRemoteVolume(double volume) async {
    if (!connected) return;
    remotePlayerState = await api.setVolume(volume.clamp(0.0, 1.0));
    notifyListeners();
  }

  Future<void> setMode({bool? shuffle, String? repeat, bool? gapless}) async {
    if (gapless != null) {
      await setGapless(gapless);
    }
    if (shuffle == null && repeat == null) return;
    if (isLocalActive) {
      await localPlayer.setMode(shuffle: shuffle, repeat: repeat);
    } else {
      remotePlayerState = await api.setMode(shuffle: shuffle, repeat: repeat);
      notifyListeners();
    }
  }

  Future<void> queueRemove(int index) async {
    if (isLocalActive) {
      await localPlayer.queueRemove(index);
    } else {
      remotePlayerState = await api.queueAction('remove', index: index);
      notifyListeners();
    }
  }

  Future<void> queueClear() async {
    if (isLocalActive) {
      await localPlayer.queueClear();
    } else {
      remotePlayerState = await api.queueAction('clear');
      notifyListeners();
    }
  }

  Future<void> playQueueIndex(int index) async {
    final q = playerState.queue;
    if (index < 0 || index >= q.length) return;
    if (isLocalActive) {
      final path = q[index].sha256; // LocalTrack.toTrack uses filePath as sha256
      final lt = localTracks.where((t) => t.filePath == path).firstOrNull;
      if (lt != null) {
        await localPlayer.playTrack(lt);
      }
    } else {
      remotePlayerState = await api.playTrack(q[index].sha256);
      notifyListeners();
    }
  }

  void _updateBackgroundSync() {
    final shouldSync = playbackTarget == PlaybackTarget.remote && connected;
    backgroundSync.setEnabled(shouldSync, tracks: localTracks);
  }

  @override
  void dispose() {
    backgroundSync.removeListener(notifyListeners);
    localPlayer.removeListener(notifyListeners);
    backgroundSync.dispose();
    localPlayer.dispose();
    _stateSub?.cancel();
    _wsConnSub?.cancel();
    _libSub?.cancel();
    ws.dispose();
    super.dispose();
  }
}
