import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'api_client.dart';
import 'background_sync_service.dart';
import 'local_library_service.dart';
import 'local_player_service.dart';
import 'lyrics_parser.dart';
import 'models.dart';
import 'settings_service.dart';
import 'ws_client.dart';

class DropDeckController extends ChangeNotifier {
  final SettingsService settingsService = SettingsService();
  final ApiClient api;
  final WsClient ws = WsClient();
  final LocalLibraryService localLibrary = LocalLibraryService();
  late final BackgroundSyncService backgroundSync;
  late final LocalPlayerService localPlayer;

  ConnectionSettings settings = const ConnectionSettings();
  PlayerState remotePlayerState = const PlayerState();
  bool connected = false;
  bool reconnecting = false;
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

  // On-demand 1-track-ahead prefetch context for Remote playback of local lists
  List<LocalTrack> _remoteContextQueue = const [];
  int _remoteContextIndex = -1;
  String? _prefetchedNextPath;
  int _remoteContextGen = 0;

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static bool _isRemoteSha(String value) => _sha256Pattern.hasMatch(value);

  // Starred songs state (persisted locally + synced per-user on server)
  Set<String> starredSha256s = {};
  Set<String> starredLocalPaths = {};
  List<Track> remoteStarredTracks = const [];
  final Map<String, String> _localShaCache = {};
  final LinkedHashMap<String, TrackLyrics> _lyricsCache = LinkedHashMap();
  final Future<TrackLyrics> Function(Track track, {bool refresh})? _lyricsFetcher;

  // Audio CD state (updated reactively via WebSocket)
  CdState cdState = const CdState();
  CdImportSettings? cdSettings;

  // Internet Radio favourites & station metadata cache
  List<RadioStation> radioFavorites = const [];
  Set<String> _radioFavoriteUuids = {};
  final Map<String, RadioStation> _knownRadioStations = {};
  List<RadioCountry>? _radioCountriesCache;

  StreamSubscription? _stateSub;
  StreamSubscription? _wsConnSub;
  StreamSubscription? _libSub;
  StreamSubscription? _cdSub;

  DropDeckController({
    ApiClient? apiClient,
    LocalPlaybackEngine? localEngine,
    Future<TrackLyrics> Function(Track track, {bool refresh})? lyricsFetcher,
  })  : api = apiClient ?? ApiClient(),
        _lyricsFetcher = lyricsFetcher {
    backgroundSync = BackgroundSyncService(ApiSyncBackendClient(api));
    localPlayer = LocalPlayerService(engine: localEngine);

    backgroundSync.addListener(notifyListeners);
    localPlayer.addListener(notifyListeners);

    _stateSub = ws.playerStateStream.listen((st) {
      remotePlayerState = st;
      _onRemotePlayerStateUpdated(st);
      _syncActiveTargetForRemoteState(st);
      notifyListeners();
    });
    _cdSub = ws.cdStateStream.listen((st) {
      cdState = st;
      notifyListeners();
    });
    _wsConnSub = ws.connectedStream.listen((c) {
      connected = c;
      reconnecting = !c && ws.shouldReconnect;
      _updateBackgroundSync();
      if (c) {
        unawaited(refreshRemotePlayerState());
        unawaited(refreshStarredTracks());
        unawaited(refreshRadioFavorites());
        unawaited(refreshCdState());
        unawaited(loadCdSettings());
      } else if (!reconnecting) {
        cdState = const CdState();
        radioFavorites = const [];
        _radioFavoriteUuids = {};
      }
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
  bool get hasRemoteConnection => connected || reconnecting;
  bool get showCdTab => hasRemoteConnection && cdState.driveAvailable && cdState.discPresent;

  void _syncActiveTargetForRemoteState(PlayerState st) {
    if (localPlayer.state.isPlaying) return;
    if (st.isPlaying) {
      activePlayerTarget = PlaybackTarget.remote;
    } else if (localPlayer.state.currentTrack == null &&
        localPlayer.state.queue.isEmpty &&
        st.currentTrack != null) {
      activePlayerTarget = PlaybackTarget.remote;
    }
  }

  /// Fetches the latest backend playback state and brings the UI in sync immediately
  /// (e.g., on app resume or WebSocket reconnect).
  Future<void> refreshRemotePlayerState() async {
    if (!settings.isConfigured) return;
    try {
      final st = await api.getPlayerState();
      remotePlayerState = st;
      connected = true;
      reconnecting = false;
      lastError = null;
      _onRemotePlayerStateUpdated(st);
      _syncActiveTargetForRemoteState(st);
      _updateBackgroundSync();
      notifyListeners();
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        await connectWithSettings(settings.copyWith(token: ''));
      }
    } catch (_) {}
  }

  /// Re-establishes WebSocket connectivity and refreshes playback state when the app returns
  /// from background/sleep without discarding already loaded library/playlist/radio UI data.
  Future<void> handleAppResumed({Duration? awayDuration}) async {
    if (!settings.isConfigured) return;
    if (settings.token.isEmpty) {
      if (!connected) {
        await connectWithSettings(settings);
      }
      return;
    }
    api.baseUrl = settings.baseUrl;
    api.token = settings.token;
    api.username = settings.username;
    ws.ensureConnected(
      forceReconnect: awayDuration != null && awayDuration > const Duration(seconds: 5),
    );
    await refreshRemotePlayerState();
  }

  Future<void> init() async {
    settings = await settingsService.load();
    final savedStars = await settingsService.loadStars();
    starredSha256s = savedStars.sha256s;
    starredLocalPaths = savedStars.localPaths;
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
        _syncActiveTargetForRemoteState(remotePlayerState);
        ws.connect(settings.baseUrl, settings.token);
        connected = true;
        reconnecting = false;
        if (gapless != remotePlayerState.gapless) {
          unawaited(api.setMode(gapless: gapless).catchError((_) => remotePlayerState));
        }
        _updateBackgroundSync();
        unawaited(refreshStarredTracks());
        unawaited(refreshRadioFavorites());
        unawaited(refreshCdState());
        unawaited(loadCdSettings());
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
      cdState = const CdState();
      radioFavorites = const [];
      _radioFavoriteUuids = {};
      _radioCountriesCache = null;
    }

    try {
      final token = await api.login(next.username, next.password);
      settings = next.copyWith(token: token);
      await settingsService.save(settings);
      ws.connect(next.baseUrl, token);
      connected = true;
      reconnecting = false;
      unawaited(refreshRemotePlayerState());
      unawaited(api.setMode(gapless: gapless).catchError((_) => remotePlayerState));
      _updateBackgroundSync();
      unawaited(refreshStarredTracks());
      unawaited(refreshRadioFavorites());
      unawaited(refreshCdState());
      unawaited(loadCdSettings());
      notifyListeners();
      return true;
    } catch (e) {
      connected = false;
      reconnecting = false;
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
    } else {
      _clearRemoteContextQueue();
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
    if (!BackgroundSyncService.isSyncable(track)) {
      throw StateError('WAV files are local-only and cannot be synced to the remote server.');
    }

    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    activePlayerTarget = PlaybackTarget.remote;
    _clearRemoteContextQueue();
    notifyListeners();

    final remoteTrack = await backgroundSync.ensureSynced(track);
    remotePlayerState = await api.replaceQueue([remoteTrack.sha256], startIndex: 0);

    if (contextQueue != null && contextQueue.length > 1) {
      final syncableQueue = contextQueue.where(BackgroundSyncService.isSyncable).toList();
      final idx = syncableQueue.indexWhere((t) => t.filePath == track.filePath);
      if (idx >= 0) {
        _remoteContextQueue = syncableQueue;
        _remoteContextIndex = idx;
        unawaited(_prefetchNextContextTrack());
      }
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
    if (!BackgroundSyncService.isSyncable(track)) {
      throw StateError('WAV files are local-only and cannot be synced to the remote server.');
    }
    final remoteTrack = await backgroundSync.ensureSynced(track);
    remotePlayerState = await api.queueAction(
      playNext ? 'play_next' : 'add',
      sha256: remoteTrack.sha256,
    );
    notifyListeners();
  }

  Future<void> queueRemoteTrack(Track track, {bool playNext = false}) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    remotePlayerState = await api.queueAction(
      playNext ? 'play_next' : 'add',
      sha256: track.sha256,
    );
    notifyListeners();
  }

  /// Plays a track from the Remote view (always targets the remote server).
  /// When [contextQueue] is provided, replaces the remote queue with those tracks
  /// starting at [track] so Next/Previous jump through the list or album.
  Future<void> playRemoteTrack(Track track, {List<Track>? contextQueue}) async {
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    activePlayerTarget = PlaybackTarget.remote;
    if (contextQueue != null && contextQueue.isNotEmpty) {
      final startIdx = contextQueue.indexWhere((t) => t.sha256 == track.sha256);
      remotePlayerState = await api.replaceQueue(
        contextQueue.map((t) => t.sha256).toList(),
        startIndex: startIdx >= 0 ? startIdx : 0,
      );
    } else {
      remotePlayerState = await api.playTrack(track.sha256);
    }
    notifyListeners();
  }

  Future<void> playRemotePlaylist(String playlistId, {bool replaceQueue = true, int startIndex = 0}) async {
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    activePlayerTarget = PlaybackTarget.remote;
    remotePlayerState = await api.playPlaylist(
      playlistId,
      replaceQueue: replaceQueue,
      startIndex: startIndex,
    );
    notifyListeners();
  }

  /// Fetches lyrics for [track] from the backend API (for remote/synced tracks),
  /// a sidecar `.lrc` file (for local tracks), or lrclib.net directly.
  Future<TrackLyrics> fetchLyricsForTrack(Track track, {bool refresh = false}) async {
    final cacheKey = track.sha256;
    if (!refresh && _lyricsCache.containsKey(cacheKey)) {
      final cached = _lyricsCache.remove(cacheKey)!;
      _lyricsCache[cacheKey] = cached;
      if (cached.status != 'error') {
        return cached;
      }
    }

    TrackLyrics result;
    final fetcher = _lyricsFetcher;
    if (fetcher != null) {
      result = await fetcher(track, refresh: refresh);
    } else {
      result = await _resolveTrackLyrics(track, refresh: refresh);
    }

    _lyricsCache.remove(cacheKey);
    _lyricsCache[cacheKey] = result;
    while (_lyricsCache.length > 100) {
      _lyricsCache.remove(_lyricsCache.keys.first);
    }
    return result;
  }

  Future<TrackLyrics> _resolveTrackLyrics(Track track, {bool refresh = false}) async {
    if (!track.isCdTrack && _isRemoteSha(track.sha256) && connected) {
      try {
        return await api.getTrackLyrics(track.sha256, refresh: refresh);
      } catch (_) {
        return TrackLyrics(sha256: track.sha256, status: 'error');
      }
    }

    if (!track.isCdTrack) {
      final path = track.sha256;
      if (connected) {
        final remoteSha = _localShaCache[path] ?? backgroundSync.remoteTrackForPath(path)?.sha256;
        if (remoteSha != null && remoteSha.isNotEmpty) {
          try {
            return await api.getTrackLyrics(remoteSha, refresh: refresh);
          } catch (_) {}
        }
      }

      // Check for sidecar .lrc file next to local audio file
      try {
        final lrcFile = File(p.setExtension(path, '.lrc'));
        if (await lrcFile.exists()) {
          final raw = (await lrcFile.readAsString()).trim();
          if (raw.isNotEmpty) {
            final isSynced = LrcParser.hasSyncedTimestamps(raw);
            return TrackLyrics(
              sha256: path,
              syncedLyrics: isSynced ? raw : '',
              plainLyrics: isSynced ? '' : raw,
              source: 'sidecar',
              status: 'found',
            );
          }
        }
      } catch (_) {}
    }

    return _fetchDirectFromLrcLib(track);
  }

  Future<TrackLyrics> _fetchDirectFromLrcLib(Track track) async {
    final title = track.title.trim();
    final artist = track.artist.trim();
    if (title.isEmpty ||
        artist.isEmpty ||
        title.toLowerCase() == 'unknown track' ||
        artist.toLowerCase() == 'unknown artist') {
      return TrackLyrics(sha256: track.sha256, status: 'not_found');
    }

    const headers = {
      'User-Agent': 'DropDeck/1.0 (https://github.com/dropdeck/dropdeck)',
      'Accept': 'application/json',
    };
    final query = <String, String>{
      'track_name': title,
      'artist_name': artist,
    };
    final album = track.album.trim();
    if (album.isNotEmpty && album.toLowerCase() != 'unknown album') {
      query['album_name'] = album;
    }
    if (track.durationMs > 0) {
      final sec = (track.durationMs / 1000).round();
      if (sec >= 1 && sec <= 3600) {
        query['duration'] = '$sec';
      }
    }

    try {
      final getUri = Uri.https('lrclib.net', '/api/get', query);
      final resp = await http.get(getUri, headers: headers).timeout(const Duration(seconds: 8));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        return _lrcLibMapToLyrics(track.sha256, data);
      }
      if (resp.statusCode == 404) {
        final searchUri = Uri.https('lrclib.net', '/api/search', {
          'track_name': title,
          'artist_name': artist,
        });
        final sResp = await http.get(searchUri, headers: headers).timeout(const Duration(seconds: 8));
        if (sResp.statusCode == 200) {
          final list = jsonDecode(sResp.body) as List<dynamic>;
          for (final item in list) {
            if (item is! Map<String, dynamic>) continue;
            final candidate = _lrcLibMapToLyrics(track.sha256, item);
            if (candidate.hasAnyLyrics || candidate.instrumental) {
              return candidate;
            }
          }
          return TrackLyrics(sha256: track.sha256, status: 'not_found');
        }
      }
      return TrackLyrics(sha256: track.sha256, status: 'error');
    } catch (_) {
      return TrackLyrics(sha256: track.sha256, status: 'error');
    }
  }

  static TrackLyrics _lrcLibMapToLyrics(String sha256, Map<String, dynamic> data) {
    final synced = (data['syncedLyrics'] as String? ?? '').trim();
    final plain = (data['plainLyrics'] as String? ?? '').trim();
    final inst = data['instrumental'] as bool? ?? false;
    var status = 'not_found';
    if (synced.isNotEmpty || plain.isNotEmpty) {
      status = 'found';
    } else if (inst) {
      status = 'instrumental';
    }
    return TrackLyrics(
      sha256: sha256,
      syncedLyrics: synced,
      plainLyrics: plain,
      instrumental: inst,
      source: 'lrclib',
      status: status,
    );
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
      if (_remoteContextQueue.isNotEmpty &&
          remotePlayerState.queueIndex + 1 >= remotePlayerState.queue.length) {
        int? targetIdx;
        if (_remoteContextIndex + 1 < _remoteContextQueue.length) {
          targetIdx = _remoteContextIndex + 1;
        } else if (remotePlayerState.repeat == 'all') {
          targetIdx = 0;
        }
        if (targetIdx != null) {
          _remoteContextGen++;
          _remoteContextIndex = targetIdx;
          _prefetchedNextPath = null;
          final remoteTrack = await backgroundSync.ensureSynced(_remoteContextQueue[targetIdx]);
          remotePlayerState = await api.replaceQueue([remoteTrack.sha256], startIndex: 0);
          unawaited(_prefetchNextContextTrack());
          notifyListeners();
          return;
        }
      }
      remotePlayerState = await api.next();
      _onRemotePlayerStateUpdated(remotePlayerState);
      notifyListeners();
    }
  }

  Future<void> previous() async {
    if (isLocalActive) {
      await localPlayer.previous();
    } else {
      if (_remoteContextQueue.isNotEmpty &&
          remotePlayerState.positionMs <= 3000 &&
          remotePlayerState.queueIndex <= 0 &&
          _remoteContextIndex > 0) {
        _remoteContextGen++;
        _remoteContextIndex--;
        _prefetchedNextPath = null;
        final remoteTrack = await backgroundSync.ensureSynced(_remoteContextQueue[_remoteContextIndex]);
        remotePlayerState = await api.replaceQueue([remoteTrack.sha256], startIndex: 0);
        unawaited(_prefetchNextContextTrack());
        notifyListeners();
        return;
      }
      remotePlayerState = await api.previous();
      _onRemotePlayerStateUpdated(remotePlayerState);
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
      _clearRemoteContextQueue();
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
      final item = q[index];
      if (item.isCdTrack) {
        remotePlayerState = await api.playCdTrack(item.trackNumber);
      } else {
        remotePlayerState = await api.playTrack(item.sha256);
      }
      notifyListeners();
    }
  }

  // --- Internet Radio Controls ---

  String get effectiveRadioCountryCode {
    final override = settings.radioCountryCode.trim().toUpperCase();
    if (override.length == 2) return override;
    final localeCountry = (PlatformDispatcher.instance.locale.countryCode ?? '').trim().toUpperCase();
    if (localeCountry.length == 2) return localeCountry;
    return '';
  }

  String get radioSearchScope => settings.radioSearchScope == 'international' ? 'international' : 'country';

  Future<void> setRadioCountryCode(String code) async {
    final normalized = code.trim().toUpperCase();
    if (settings.radioCountryCode == normalized) return;
    settings = settings.copyWith(radioCountryCode: normalized);
    await settingsService.save(settings);
    notifyListeners();
  }

  Future<void> setRadioSearchScope(String scope) async {
    final normalized = scope == 'international' ? 'international' : 'country';
    if (settings.radioSearchScope == normalized) return;
    settings = settings.copyWith(radioSearchScope: normalized);
    await settingsService.save(settings);
    notifyListeners();
  }

  Future<List<RadioStation>> searchRadioStations({
    String query = '',
    String? scope,
    String? countryCode,
    int limit = 40,
    int offset = 0,
  }) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    final activeScope = scope ?? radioSearchScope;
    final activeCountry = countryCode ?? effectiveRadioCountryCode;
    final stations = await api.searchRadioStations(
      query: query,
      scope: activeScope,
      countryCode: activeScope == 'country' ? activeCountry : '',
      limit: limit,
      offset: offset,
    );
    for (final st in stations) {
      _knownRadioStations[st.stationUuid] = st;
    }
    return stations;
  }

  Future<List<RadioCountry>> listRadioCountries({bool forceRefresh = false}) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    if (!forceRefresh && _radioCountriesCache != null && _radioCountriesCache!.isNotEmpty) {
      return _radioCountriesCache!;
    }
    final list = await api.listRadioCountries();
    _radioCountriesCache = list;
    return list;
  }

  Future<void> refreshRadioFavorites() async {
    if (!connected) return;
    try {
      final list = await api.listRadioFavorites();
      radioFavorites = list;
      _radioFavoriteUuids = list.map((s) => s.stationUuid).toSet();
      for (final st in list) {
        _knownRadioStations[st.stationUuid] = st;
      }
      notifyListeners();
    } catch (_) {}
  }

  bool isRadioStationFavorite(String? stationUuid) {
    if (stationUuid == null || stationUuid.isEmpty) return false;
    return _radioFavoriteUuids.contains(stationUuid);
  }

  Future<void> toggleRadioFavorite(RadioStation station) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    final uuid = station.stationUuid;
    _knownRadioStations[uuid] = station;
    final wasFav = _radioFavoriteUuids.contains(uuid);

    if (wasFav) {
      radioFavorites = radioFavorites.where((s) => s.stationUuid != uuid).toList();
      _radioFavoriteUuids = {..._radioFavoriteUuids}..remove(uuid);
    } else {
      radioFavorites = [station, ...radioFavorites.where((s) => s.stationUuid != uuid)];
      _radioFavoriteUuids = {..._radioFavoriteUuids, uuid};
    }
    notifyListeners();

    try {
      if (wasFav) {
        await api.removeRadioFavorite(uuid);
      } else {
        await api.addRadioFavorite(station);
      }
      await refreshRadioFavorites();
    } catch (e) {
      await refreshRadioFavorites();
      rethrow;
    }
  }

  Future<void> togglePlayingRadioFavorite(Track track) async {
    final uuid = track.radioStationUuid;
    if (uuid == null || uuid.isEmpty) return;

    if (isRadioStationFavorite(uuid)) {
      final existing = radioFavorites.where((s) => s.stationUuid == uuid).firstOrNull ??
          _knownRadioStations[uuid] ??
          RadioStation(stationUuid: uuid, name: track.title, streamUrl: '');
      await toggleRadioFavorite(existing);
      return;
    }

    final known = _knownRadioStations[uuid];
    if (known != null && known.streamUrl.isNotEmpty) {
      await toggleRadioFavorite(known);
      return;
    }
    throw StateError('Station stream details unavailable to favourite. Favourite it from Radio search.');
  }

  Future<void> playRadioStation(
    RadioStation station, {
    List<RadioStation>? queueStations,
  }) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    _knownRadioStations[station.stationUuid] = station;
    if (queueStations != null) {
      for (final qs in queueStations) {
        _knownRadioStations[qs.stationUuid] = qs;
      }
    }
    activePlayerTarget = PlaybackTarget.remote;
    remotePlayerState = await api.playRadioStation(station, queueStations: queueStations);
    notifyListeners();
  }

  Future<void> playRadioFavoriteAt(int index) async {
    if (index < 0 || index >= radioFavorites.length) return;
    await playRadioStation(radioFavorites[index], queueStations: radioFavorites);
  }

  // --- Audio CD Controls ---

  Future<void> refreshCdState() async {
    if (!connected) return;
    try {
      cdState = await api.getCdState();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> loadCdSettings() async {
    if (!connected) return;
    try {
      cdSettings = await api.getCdSettings();
      notifyListeners();
    } catch (_) {}
  }

  Future<CdImportSettings> saveCdSettings(CdImportSettings next) async {
    final saved = await api.updateCdSettings(next);
    cdSettings = saved;
    notifyListeners();
    return saved;
  }

  Future<void> playCdTrack(int trackNumber) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    activePlayerTarget = PlaybackTarget.remote;
    remotePlayerState = await api.playCdTrack(trackNumber);
    notifyListeners();
  }

  Future<void> refreshCdLookup({String? releaseId}) async {
    cdState = await api.refreshCdLookup(releaseId: releaseId);
    notifyListeners();
  }

  Future<void> resetCdMetadata() async {
    cdState = await api.resetCdMetadata();
    notifyListeners();
  }

  Future<void> importCdTracks({
    List<int>? trackNumbers,
    String? artist,
    String? album,
    String? year,
    String? tag,
    String? releaseId,
  }) async {
    cdState = await api.importCdTracks(
      trackNumbers: trackNumbers,
      artist: artist,
      album: album,
      year: year,
      tag: tag,
      releaseId: releaseId,
    );
    notifyListeners();
  }

  Future<void> cancelCdImport() async {
    cdState = await api.cancelCdImport();
    notifyListeners();
  }

  Future<void> ejectCd() async {
    await api.ejectCd();
    await refreshCdState();
  }

  void _clearRemoteContextQueue() {
    _remoteContextGen++;
    _remoteContextQueue = const [];
    _remoteContextIndex = -1;
    _prefetchedNextPath = null;
  }

  void _onRemotePlayerStateUpdated(PlayerState st) {
    if (activePlayerTarget != PlaybackTarget.remote || _remoteContextQueue.isEmpty) {
      return;
    }
    final currentSha = st.currentTrack?.sha256;
    if (currentSha == null || currentSha.isEmpty) return;

    final nextIdx = _remoteContextIndex + 1;
    if (nextIdx >= 0 && nextIdx < _remoteContextQueue.length) {
      final nextTrack = _remoteContextQueue[nextIdx];
      final syncedNext = backgroundSync.remoteTrackForPath(nextTrack.filePath);
      if (syncedNext != null && syncedNext.sha256 == currentSha) {
        _remoteContextIndex = nextIdx;
        _prefetchedNextPath = null;
        unawaited(_prefetchNextContextTrack());
      }
    }
  }

  Future<void> _prefetchNextContextTrack() async {
    final gen = _remoteContextGen;
    final nextIdx = _remoteContextIndex + 1;
    if (!connected || nextIdx < 0 || nextIdx >= _remoteContextQueue.length) {
      return;
    }
    final nextTrack = _remoteContextQueue[nextIdx];
    if (_prefetchedNextPath == nextTrack.filePath) return;
    _prefetchedNextPath = nextTrack.filePath;

    final remoteTrack = await backgroundSync.prefetchTrack(nextTrack);
    if (remoteTrack == null) return;
    // Ensure context hasn't changed while uploading
    if (gen != _remoteContextGen || _remoteContextIndex + 1 != nextIdx || !connected) return;
    final nextQueueIdx = remotePlayerState.queueIndex + 1;
    final alreadyQueuedNext = nextQueueIdx >= 0 &&
        nextQueueIdx < remotePlayerState.queue.length &&
        remotePlayerState.queue[nextQueueIdx].sha256 == remoteTrack.sha256;
    if (!alreadyQueuedNext) {
      try {
        remotePlayerState = await api.queueAction('add', sha256: remoteTrack.sha256);
        notifyListeners();
      } catch (_) {}
    }
  }

  // --- Starred Songs & Dynamic Starred Playlist ---

  bool isTrackStarred(Track track) {
    if (!_isRemoteSha(track.sha256)) {
      if (starredLocalPaths.contains(track.sha256)) return true;
      final cachedSha = _localShaCache[track.sha256] ??
          backgroundSync.remoteTrackForPath(track.sha256)?.sha256;
      return cachedSha != null && starredSha256s.contains(cachedSha.toLowerCase());
    }
    return starredSha256s.contains(track.sha256.toLowerCase());
  }

  Future<void> toggleTrackStar(Track track) async {
    final currentlyStarred = isTrackStarred(track);
    final nextStarred = !currentlyStarred;

    String? sha;
    if (!_isRemoteSha(track.sha256)) {
      final path = track.sha256; // LocalTrack.toTrack uses filePath as sha256
      if (nextStarred) {
        starredLocalPaths = {...starredLocalPaths, path};
      } else {
        starredLocalPaths = starredLocalPaths.where((p) => p != path).toSet();
      }
      sha = _localShaCache[path] ?? backgroundSync.remoteTrackForPath(path)?.sha256;
      if (sha == null && connected) {
        try {
          sha = await api.computeFileSha256(File(path));
          _localShaCache[path] = sha.toLowerCase();
        } catch (_) {}
      }
    } else {
      sha = track.sha256.toLowerCase();
      // Also update any matching local path if synced or hashed
      for (final lt in localTracks) {
        final localSha = _localShaCache[lt.filePath] ??
            backgroundSync.remoteTrackForPath(lt.filePath)?.sha256.toLowerCase();
        if (localSha != null && localSha == sha) {
          if (nextStarred) {
            starredLocalPaths = {...starredLocalPaths, lt.filePath};
          } else {
            starredLocalPaths = starredLocalPaths.where((p) => p != lt.filePath).toSet();
          }
        }
      }
    }

    if (sha != null && sha.isNotEmpty) {
      final normalized = sha.toLowerCase();
      if (nextStarred) {
        starredSha256s = {...starredSha256s, normalized};
      } else {
        starredSha256s = starredSha256s.where((s) => s != normalized).toSet();
      }
    }

    await settingsService.saveStars(starredSha256s, starredLocalPaths);
    notifyListeners();

    if (connected && sha != null && sha.isNotEmpty) {
      try {
        await api.setTrackStar(sha, nextStarred);
        await refreshStarredTracks();
      } on ApiException catch (e) {
        if (e.statusCode != 404) {
          lastError = e.toString();
        }
      } catch (_) {}
    }
  }

  Future<void> refreshStarredTracks() async {
    if (!connected) return;
    try {
      final tracks = await api.listStarredTracks();
      remoteStarredTracks = tracks;
      starredSha256s = tracks.map((t) => t.sha256.toLowerCase()).toSet();
      await settingsService.saveStars(starredSha256s, starredLocalPaths);
      notifyListeners();
    } catch (_) {}
  }

  /// Dynamic list of starred tracks for the active playback mode.
  List<Track> get starredPlaylistTracks {
    if (playbackTarget == PlaybackTarget.local) {
      final result = <Track>[];
      final seenPaths = <String>{};
      for (final lt in localTracks) {
        final cachedSha = _localShaCache[lt.filePath] ??
            backgroundSync.remoteTrackForPath(lt.filePath)?.sha256;
        final isStarred = starredLocalPaths.contains(lt.filePath) ||
            (cachedSha != null && starredSha256s.contains(cachedSha.toLowerCase()));
        if (isStarred && seenPaths.add(lt.filePath)) {
          result.add(lt.toTrack());
        }
      }
      return result;
    }
    return remoteStarredTracks
        .where((t) => t.ext.toLowerCase() != '.wav')
        .toList();
  }

  Future<void> playStarredPlaylist({int startIndex = 0}) async {
    final tracks = starredPlaylistTracks;
    if (tracks.isEmpty) return;
    final idx = startIndex.clamp(0, tracks.length - 1);

    if (playbackTarget == PlaybackTarget.local) {
      final localQueue = <LocalTrack>[];
      for (final t in tracks) {
        final match = localTracks.where((lt) => lt.filePath == t.sha256).firstOrNull;
        if (match != null) localQueue.add(match);
      }
      if (localQueue.isEmpty) return;
      activePlayerTarget = PlaybackTarget.local;
      await localPlayer.playQueue(localQueue, startIndex: idx.clamp(0, localQueue.length - 1));
      notifyListeners();
      return;
    }

    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    activePlayerTarget = PlaybackTarget.remote;
    remotePlayerState = await api.replaceQueue(
      tracks.map((t) => t.sha256).toList(),
      startIndex: idx,
    );
    notifyListeners();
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
    _cdSub?.cancel();
    ws.dispose();
    super.dispose();
  }
}
