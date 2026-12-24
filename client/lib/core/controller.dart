import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'api_client.dart';
import 'background_sync_service.dart';
import 'controller_stub.dart' if (dart.library.io) 'controller_io.dart';
import 'download_service.dart';
import 'local_library_service.dart';
import 'local_player_service.dart';
import 'local_tag_reader.dart';
import 'lyrics_parser.dart';
import 'models.dart';
import 'settings_service.dart';
import 'ws_client.dart';

const String minRequiredServerVersion = '0.9.0';

/// Returns true if [serverVersion] satisfies [minVersion] (semver major.minor.patch).
bool isServerVersionCompatible(
  String? serverVersion, {
  String minVersion = minRequiredServerVersion,
}) {
  final parsedServer = _parseSemver(serverVersion);
  final parsedMin = _parseSemver(minVersion);
  if (parsedServer == null || parsedMin == null) return false;
  for (var i = 0; i < 3; i++) {
    if (parsedServer[i] > parsedMin[i]) return true;
    if (parsedServer[i] < parsedMin[i]) return false;
  }
  return true;
}

List<int>? _parseSemver(String? raw) {
  if (raw == null) return null;
  var clean = raw.trim();
  if (clean.isEmpty) return null;
  if (clean.startsWith('v') || clean.startsWith('V')) {
    clean = clean.substring(1);
  }
  final dashIdx = clean.indexOf('-');
  if (dashIdx >= 0) clean = clean.substring(0, dashIdx);
  final plusIdx = clean.indexOf('+');
  if (plusIdx >= 0) clean = clean.substring(0, plusIdx);

  final parts = clean.split('.');
  if (parts.isEmpty || parts.length > 3) return null;
  final nums = <int>[0, 0, 0];
  for (var i = 0; i < parts.length; i++) {
    final parsed = int.tryParse(parts[i]);
    if (parsed == null || parsed < 0) return null;
    nums[i] = parsed;
  }
  return nums;
}

enum DeleteScope { local, remote, both }

class DropDeckController extends ChangeNotifier {
  final SettingsService settingsService = SettingsService();
  final ApiClient api;
  final WsClient ws;
  final bool isWeb;
  final LocalLibraryService localLibrary = LocalLibraryService();
  late final BackgroundSyncService backgroundSync;
  late final DownloadService downloadService;
  late final LocalPlayerService localPlayer;

  ConnectionSettings settings = const ConnectionSettings();
  PlayerState remotePlayerState = const PlayerState();
  bool initializing = false;
  bool connected = false;
  bool reconnecting = false;
  String? lastError;
  int libraryRevision = 0;

  // Local library state
  List<LocalTrack> localTracks = const [];
  List<String> scannedDirectories = const [];
  bool scanningLocal = false;
  bool localPermissionDenied = false;

  // Remote library state
  List<Track> remoteTracks = const [];
  bool loadingRemoteLibrary = false;
  int _remoteLibraryGen = 0;

  bool gapless = false;

  // On-demand 1-track-ahead prefetch context for Remote playback of mixed/local queues
  List<LibraryTrack> _remoteContextQueue = const [];
  int _remoteContextIndex = -1;
  String? _prefetchedNextId;
  int _remoteContextGen = 0;

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static bool _isRemoteSha(String value) => _sha256Pattern.hasMatch(value);

  static const int dynamicPlaylistLimit = 50;

  // Starred songs state (persisted locally + synced per-user on server)
  Set<String> starredSha256s = {};
  Set<String> starredLocalPaths = {};
  List<Track> remoteStarredTracks = const [];

  // Connected-only dynamic playlists
  List<Track> remoteNewAddedTracks = const [];
  List<Track> remoteMostPlayedTracks = const [];

  // Hidden items state (rule-based, persisted locally + synced per-user on server)
  List<HiddenItem> hiddenItems = const [];
  final Map<String, HiddenItem> _hiddenBySha = {};
  final Map<String, HiddenItem> _hiddenByLocalPath = {};
  final Map<String, HiddenItem> _hiddenByAlbumKey = {};
  final Map<String, HiddenItem> _hiddenByArtistKey = {};

  // Local-only track metadata overrides (persisted in SharedPreferences)
  Map<String, LocalMetadataOverride> localMetadataOverrides = {};
  final Map<String, String> _localShaCache = {};
  Map<String, CachedFileHash> _shaCacheEntries = {};
  bool _indexingHashes = false;
  bool _pendingHashReindex = false;
  Future<void>? _hashIndexFuture;
  String _defaultDownloadFolder = '';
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

  // Server-to-server sync & multi-room state (updated reactively via WebSocket)
  SyncStateSnapshot syncState = const SyncStateSnapshot();
  MultiRoomSnapshot multiRoomState = const MultiRoomSnapshot();

  StreamSubscription? _stateSub;
  StreamSubscription? _wsConnSub;
  StreamSubscription? _libSub;
  StreamSubscription? _cdSub;
  StreamSubscription? _syncSub;
  StreamSubscription? _mrSub;

  DropDeckController({
    ApiClient? apiClient,
    WsClient? wsClient,
    DownloadBackendClient? downloadClient,
    LocalPlaybackEngine? localEngine,
    Future<TrackLyrics> Function(Track track, {bool refresh})? lyricsFetcher,
    this.isWeb = kIsWeb,
  })  : api = apiClient ?? ApiClient(),
        ws = wsClient ?? WsClient(),
        _lyricsFetcher = lyricsFetcher {
    backgroundSync = BackgroundSyncService(ApiSyncBackendClient(api));
    downloadService = DownloadService(downloadClient ?? ApiDownloadBackendClient(api));
    localPlayer = LocalPlayerService(engine: localEngine);

    backgroundSync.addListener(notifyListeners);
    downloadService.addListener(notifyListeners);
    localPlayer.addListener(notifyListeners);

    _stateSub = ws.playerStateStream.listen((st) {
      remotePlayerState = st;
      _onRemotePlayerStateUpdated(st);
      notifyListeners();
    });
    _cdSub = ws.cdStateStream.listen((st) {
      cdState = st;
      notifyListeners();
    });
    _syncSub = ws.syncStateStream.listen((st) {
      syncState = st;
      notifyListeners();
    });
    _mrSub = ws.multiRoomStateStream.listen((st) {
      multiRoomState = st;
      notifyListeners();
    });
    _wsConnSub = ws.connectedStream.listen((c) {
      connected = c;
      reconnecting = !c && ws.shouldReconnect;
      _updateBackgroundSync();
      if (c) {
        if (localPlayer.state.isPlaying) {
          unawaited(localPlayer.pause());
        }
        unawaited(refreshRemotePlayerState());
        unawaited(refreshRemoteLibrary());
        unawaited(refreshStarredTracks());
        unawaited(refreshNewAddedTracks());
        unawaited(refreshMostPlayedTracks());
        unawaited(refreshHiddenItems());
        unawaited(refreshRadioFavorites());
        unawaited(refreshCdState());
        unawaited(loadCdSettings());
        unawaited(refreshSyncPeers());
      } else {
        _clearRemoteContextQueue();
        if (!reconnecting) {
          _remoteLibraryGen++;
          remoteTracks = const [];
          remoteNewAddedTracks = const [];
          remoteMostPlayedTracks = const [];
          loadingRemoteLibrary = false;
          cdState = const CdState();
          syncState = const SyncStateSnapshot();
          multiRoomState = const MultiRoomSnapshot();
          radioFavorites = const [];
          _radioFavoriteUuids = {};
        }
      }
      notifyListeners();
    });
    _libSub = ws.libraryUpdatedStream.listen((_) {
      libraryRevision++;
      unawaited(refreshRemoteLibrary());
      notifyListeners();
    });
  }

  /// Active playback target is driven strictly by server connection state.
  PlaybackTarget get playbackTarget =>
      connected ? PlaybackTarget.remote : PlaybackTarget.local;
  PlaybackTarget get activePlayerTarget =>
      connected ? PlaybackTarget.remote : PlaybackTarget.local;
  bool get isLocalActive => !connected;

  /// Active player state displayed in [MiniPlayerBar] and [NowPlayingScreen].
  PlayerState get playerState =>
      connected ? remotePlayerState : localPlayer.state;

  bool get hasRemoteConnection => connected || reconnecting;
  bool get showCdTab =>
      connected && cdState.driveAvailable && cdState.discPresent;

  Map<String, String> get localShaByPath {
    final map = <String, String>{..._localShaCache};
    for (final entry in backgroundSync.syncedRemoteTracksByPath.entries) {
      if (entry.value.sha256.isNotEmpty) {
        map[entry.key] = entry.value.sha256.toLowerCase();
      }
    }
    return map;
  }

  @visibleForTesting
  void setLocalShaForTest(String filePath, String sha256) {
    _localShaCache[filePath] = sha256.toLowerCase();
  }

  List<LibraryTrack> buildLibraryTracks({
    LibraryFilter filter = LibraryFilter.off,
    bool showHidden = false,
  }) {
    return LocalLibraryService.mergeLibraryTracks(
      localTracks: localTracks,
      remoteTracks: remoteTracks,
      localShaByPath: localShaByPath,
      syncedRemoteByPath: backgroundSync.syncedRemoteTracksByPath,
      connected: connected,
      filter: filter,
      currentUsername: settings.username,
      showHidden: showHidden,
      isHidden: isLibraryTrackHidden,
      localOverrides: localMetadataOverrides,
    );
  }

  /// Fetches the latest backend playback state and brings the UI in sync immediately
  /// (e.g., on app resume or WebSocket reconnect).
  Future<void> refreshRemotePlayerState() async {
    if (!settings.isConfigured || !settings.autoConnect) return;
    try {
      final st = await api.getPlayerState();
      remotePlayerState = st;
      final becameConnected = !connected;
      connected = true;
      reconnecting = false;
      lastError = null;
      if (becameConnected && localPlayer.state.isPlaying) {
        await localPlayer.pause();
      }
      _onRemotePlayerStateUpdated(st);
      _updateBackgroundSync();
      notifyListeners();
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        await connectWithSettings(settings.copyWith(token: ''));
      }
    } catch (_) {}
  }

  Future<void> refreshRemoteLibrary() async {
    if (!connected) return;
    final gen = ++_remoteLibraryGen;
    loadingRemoteLibrary = true;
    notifyListeners();
    try {
      final list = await api.listAllTracks();
      if (gen == _remoteLibraryGen && connected) {
        remoteTracks = list;
      }
    } catch (_) {
      // Preserve previously fetched remote tracks on transient fetch errors.
    } finally {
      if (gen == _remoteLibraryGen) {
        loadingRemoteLibrary = false;
      }
      notifyListeners();
    }
  }

  /// Re-establishes WebSocket connectivity and refreshes playback state when the app returns
  /// from background/sleep without discarding already loaded library/playlist/radio UI data.
  Future<void> handleAppResumed({Duration? awayDuration}) async {
    if (!settings.isConfigured || !settings.autoConnect) return;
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
      forceReconnect:
          awayDuration != null && awayDuration > const Duration(seconds: 5),
    );
    await refreshRemotePlayerState();
    if (connected) {
      unawaited(refreshRemoteLibrary());
      unawaited(refreshHiddenItems());
    }
  }

  Future<void> init() async {
    initializing = true;
    notifyListeners();
    try {
      settings = await settingsService.load();
      final savedStars = await settingsService.loadStars();
      starredSha256s = savedStars.sha256s;
      starredLocalPaths = savedStars.localPaths;
      hiddenItems = await settingsService.loadHiddenItems();
      _rebuildHiddenIndexes();
      localMetadataOverrides = await settingsService.loadLocalMetadataOverrides();
      _shaCacheEntries = await settingsService.loadLocalShaCache();
      for (final entry in _shaCacheEntries.entries) {
        _localShaCache[entry.key] = entry.value.sha256;
      }
      gapless = settings.gaplessPlayback;
      await localPlayer.setMode(gapless: gapless);
      _defaultDownloadFolder = await localLibrary.resolveDefaultDownloadDirectory();

      if (!isWeb) {
        // Start discovering local music right away in the background.
        unawaited(scanLocalLibrary());
      }

      if (!settings.isConfigured || !settings.autoConnect) {
        return;
      }

      if (settings.token.isNotEmpty) {
        api.baseUrl = settings.baseUrl;
        api.token = settings.token;
        api.username = settings.username;
        lastError = null;
        try {
          await _ensureCompatibleServerVersion();
          remotePlayerState = await api.getPlayerState();
          if (localPlayer.state.isPlaying) {
            await localPlayer.pause();
          }
          ws.connect(settings.baseUrl, settings.token);
          connected = true;
          reconnecting = false;
          if (gapless != remotePlayerState.gapless) {
            unawaited(
              api.setMode(gapless: gapless).catchError((_) => remotePlayerState),
            );
          }
          _updateBackgroundSync();
          unawaited(refreshRemoteLibrary());
          unawaited(refreshStarredTracks());
          unawaited(refreshNewAddedTracks());
          unawaited(refreshMostPlayedTracks());
          unawaited(refreshHiddenItems());
          unawaited(refreshRadioFavorites());
          unawaited(refreshCdState());
          unawaited(loadCdSettings());
          return;
        } on ApiException catch (e) {
          if (e.statusCode != 401) {
            connected = false;
            lastError = e.toString();
            return;
          }
        } catch (e) {
          connected = false;
          lastError = e.toString();
          return;
        }
      }

      await connectWithSettings(settings.copyWith(token: ''));
    } finally {
      initializing = false;
      notifyListeners();
    }
  }

  Future<bool> loginWeb({
    required String username,
    String password = '',
  }) {
    return connectWithSettings(
      settings.copyWith(
        baseUrl: kIsWeb ? SettingsService.defaultBaseUrl : settings.baseUrl,
        username: username.trim(),
        password: password,
        token: '',
        autoConnect: true,
      ),
    );
  }

  ServerProfile? get activeServer => settings.activeServer;

  String generateServerId() =>
      'srv_${DateTime.now().microsecondsSinceEpoch}';

  List<ServerProfile> _upsertServerInList(
    List<ServerProfile> list,
    ServerProfile profile,
  ) {
    final normalized = profile.copyWith(
      name: profile.name.trim(),
      baseUrl: ServerProfile.normalizeUrl(profile.baseUrl),
      username: profile.username.trim(),
    );
    final idx = list.indexWhere((s) => s.id == normalized.id);
    if (idx >= 0) {
      final copy = [...list];
      copy[idx] = normalized;
      return copy;
    }
    return [...list, normalized];
  }

  /// Adds or updates a saved server profile without switching connections.
  /// If updating the active server's display name only, changes apply live.
  Future<void> saveServerProfile(ServerProfile profile) async {
    final normalized = profile.copyWith(
      name: profile.name.trim(),
      baseUrl: ServerProfile.normalizeUrl(profile.baseUrl),
      username: profile.username.trim(),
    );
    final existing = settings.servers.cast<ServerProfile?>().firstWhere(
          (s) => s?.id == normalized.id,
          orElse: () => null,
        );
    final isActive = settings.activeServerId == normalized.id;
    final credsChanged = existing == null ||
        existing.normalizedUrl != normalized.normalizedUrl ||
        existing.username != normalized.username ||
        existing.password != normalized.password;
    final toSave = credsChanged
        ? normalized.copyWith(token: '')
        : normalized.copyWith(
            token: normalized.token.isNotEmpty
                ? normalized.token
                : existing.token,
          );
    final updatedServers = _upsertServerInList(settings.servers, toSave);
    if (isActive) {
      settings = settings.copyWith(
        servers: updatedServers,
        baseUrl: toSave.normalizedUrl,
        username: toSave.username,
        password: toSave.password,
        token: toSave.token,
      );
    } else {
      settings = settings.copyWith(servers: updatedServers);
    }
    await settingsService.save(settings);
    notifyListeners();
  }

  /// Deletes a saved server profile. If it is currently active and connected
  /// or reconnecting, disconnects cleanly first.
  Future<void> deleteServerProfile(String serverId) async {
    if (settings.activeServerId == serverId && (connected || reconnecting)) {
      await disconnect();
    }
    final updatedServers =
        settings.servers.where((s) => s.id != serverId).toList();
    if (settings.activeServerId == serverId) {
      settings = settings.copyWith(
        servers: updatedServers,
        activeServerId: '',
        token: '',
        autoConnect: false,
      );
    } else {
      settings = settings.copyWith(servers: updatedServers);
    }
    await settingsService.save(settings);
    notifyListeners();
  }

  /// Connects to a saved server profile, ensuring at most one server is active.
  /// If currently connected to a different server, cleanly disconnects from it first.
  Future<bool> connectToServer(
    String serverId, {
    bool stopRemotePlayback = false,
    bool logoutSource = true,
  }) async {
    final profile = settings.servers.cast<ServerProfile?>().firstWhere(
          (s) => s?.id == serverId,
          orElse: () => null,
        );
    if (profile == null) return false;

    final switchingFromOther =
        settings.activeServerId.isNotEmpty && settings.activeServerId != serverId;
    if (switchingFromOther && (connected || reconnecting)) {
      if (stopRemotePlayback && connected) {
        try {
          await api.stop();
        } catch (_) {}
      }
      if (logoutSource) {
        try {
          await api.logout();
        } catch (_) {}
      }
      ws.disconnect();
      // Clear token on previous active profile so it won't hold a stale token.
      if (logoutSource) {
        final oldId = settings.activeServerId;
        final cleanedServers = settings.servers
            .map((s) => s.id == oldId ? s.copyWith(token: '') : s)
            .toList();
        settings = settings.copyWith(servers: cleanedServers);
      }
      connected = false;
      reconnecting = false;
      _clearRemoteContextQueue();
    } else if (stopRemotePlayback && connected) {
      try {
        await api.stop();
      } catch (_) {}
    }

    return connectWithSettings(
      settings.copyWith(
        activeServerId: profile.id,
        baseUrl: profile.normalizedUrl,
        username: profile.username,
        password: profile.password,
        token: '',
        autoConnect: true,
      ),
    );
  }

  Future<bool> connectWithSettings(ConnectionSettings next) async {
    final prevBaseUrl = ServerProfile.normalizeUrl(settings.baseUrl);
    final prevUsername = settings.username.trim();
    final normalizedNextUrl = ServerProfile.normalizeUrl(next.baseUrl);
    var effective = isWeb
        ? next.copyWith(
            baseUrl: normalizedNextUrl,
            username: next.username.trim(),
            autoConnect: true,
          )
        : next.copyWith(
            baseUrl: normalizedNextUrl,
            username: next.username.trim(),
            autoConnect: true,
          );
    if (!isWeb && effective.activeServerId.isNotEmpty) {
      final existing = effective.servers.cast<ServerProfile?>().firstWhere(
            (s) => s?.id == effective.activeServerId,
            orElse: () => null,
          );
      if (existing != null) {
        effective = effective.copyWith(
          servers: _upsertServerInList(
            effective.servers,
            existing.copyWith(
              baseUrl: effective.baseUrl,
              username: effective.username,
              password: effective.password,
              token: effective.token,
            ),
          ),
        );
      }
    }
    if (!isWeb) {
      settings = effective;
      await settingsService.save(effective);
    }
    api.baseUrl = effective.baseUrl;
    lastError = null;
    final switchedUserOrServer =
        prevBaseUrl != effective.baseUrl || prevUsername != effective.username.trim();
    if (switchedUserOrServer) {
      hiddenItems = hiddenItems.where((it) => it.isLocalOnly).toList();
      _rebuildHiddenIndexes();
      unawaited(settingsService.saveHiddenItems(hiddenItems));
      starredSha256s = {};
      remoteStarredTracks = const [];
      remoteNewAddedTracks = const [];
      remoteMostPlayedTracks = const [];
      unawaited(settingsService.saveStars(const {}, starredLocalPaths));
      cdSettings = null;
    }
    if (prevBaseUrl != effective.baseUrl) {
      backgroundSync.reset();
      downloadService.reset();
      remoteTracks = const [];
      cdState = const CdState();
      radioFavorites = const [];
      _radioFavoriteUuids = {};
      _radioCountriesCache = null;
    }

    try {
      await _ensureCompatibleServerVersion();
      final token = await api.login(effective.username, effective.password);
      var syncedServers = effective.servers;
      if (!isWeb && effective.activeServerId.isNotEmpty) {
        syncedServers = effective.servers
            .map((s) => s.id == effective.activeServerId
                ? s.copyWith(
                    baseUrl: effective.baseUrl,
                    username: effective.username,
                    password: effective.password,
                    token: token,
                  )
                : s)
            .toList();
      }
      settings = isWeb
          ? effective.copyWith(token: token, password: '', autoConnect: true)
          : effective.copyWith(
              token: token,
              autoConnect: true,
              servers: syncedServers,
            );
      await settingsService.save(settings);
      if (localPlayer.state.isPlaying) {
        await localPlayer.pause();
      }
      ws.connect(effective.baseUrl, token);
      connected = true;
      reconnecting = false;
      unawaited(refreshRemotePlayerState());
      unawaited(refreshRemoteLibrary());
      unawaited(
        api.setMode(gapless: gapless).catchError((_) => remotePlayerState),
      );
      _updateBackgroundSync();
      unawaited(refreshStarredTracks());
      unawaited(refreshNewAddedTracks());
      unawaited(refreshMostPlayedTracks());
      unawaited(refreshHiddenItems());
      unawaited(refreshRadioFavorites());
      unawaited(refreshCdState());
      unawaited(loadCdSettings());
      notifyListeners();
      return true;
    } catch (e) {
      if (ws.isConnected || ws.shouldReconnect) {
        ws.disconnect();
      }
      connected = false;
      reconnecting = false;
      lastError = e.toString();
      if (isWeb && settings.token.isNotEmpty) {
        settings = settings.copyWith(token: '', password: '');
        await settingsService.save(settings);
      }
      _updateBackgroundSync();
      notifyListeners();
      return false;
    }
  }

  Future<void> _ensureCompatibleServerVersion() async {
    final health = await api.health();
    final version = (health['version'] as String?)?.trim() ?? '';
    if (!isServerVersionCompatible(version)) {
      final msg = version.isEmpty
          ? 'Server is outdated (missing version). Please update your DropDeck server to v$minRequiredServerVersion or newer.'
          : 'Server version v$version is outdated. Please update your DropDeck server to v$minRequiredServerVersion or newer.';
      throw ApiException(426, msg);
    }
  }

  Future<void> disconnect({
    bool stopRemotePlayback = false,
    bool clearCredentials = false,
  }) async {
    _remoteLibraryGen++;
    if (stopRemotePlayback && connected) {
      try {
        await api.stop();
      } catch (_) {}
    }
    try {
      await api.logout();
    } catch (_) {}

    ws.disconnect();
    final updatedServers = (!isWeb && settings.activeServerId.isNotEmpty)
        ? settings.servers
            .map((s) => s.id == settings.activeServerId
                ? s.copyWith(
                    token: '',
                    username: clearCredentials ? '' : s.username,
                    password: clearCredentials ? '' : s.password,
                  )
                : s)
            .toList()
        : settings.servers;
    settings = clearCredentials
        ? settings.copyWith(
            username: '',
            password: '',
            token: '',
            autoConnect: false,
            servers: updatedServers,
          )
        : settings.copyWith(
            token: '',
            autoConnect: false,
            servers: updatedServers,
          );
    await settingsService.save(settings);

    connected = false;
    reconnecting = false;
    lastError = null;
    remoteTracks = const [];
    loadingRemoteLibrary = false;
    remotePlayerState = const PlayerState();
    remoteStarredTracks = const [];
    remoteNewAddedTracks = const [];
    remoteMostPlayedTracks = const [];
    cdState = const CdState();
    radioFavorites = const [];
    _radioFavoriteUuids = {};
    if (clearCredentials) {
      starredSha256s = {};
      hiddenItems = hiddenItems.where((it) => it.isLocalOnly).toList();
      _rebuildHiddenIndexes();
      cdSettings = null;
      await settingsService.saveStars(const {}, starredLocalPaths);
      await settingsService.saveHiddenItems(hiddenItems);
    }
    _clearRemoteContextQueue();
    downloadService.reset();
    _updateBackgroundSync();
    notifyListeners();
  }

  String get effectiveDownloadFolder {
    final custom = settings.downloadFolder.trim();
    if (custom.isNotEmpty) return custom;
    if (_defaultDownloadFolder.isNotEmpty) return _defaultDownloadFolder;
    return localLibrary.defaultDownloadDirectorySync();
  }

  Future<void> setDownloadFolder(String folderPath) async {
    final trimmed = folderPath.trim();
    if (settings.downloadFolder == trimmed) return;
    settings = settings.copyWith(downloadFolder: trimmed);
    await settingsService.save(settings);
    notifyListeners();
    await scanLocalLibrary();
  }

  Future<void> scanLocalLibrary() async {
    if (scanningLocal) return;
    scanningLocal = true;
    localPermissionDenied = false;
    notifyListeners();

    try {
      final folders = <String>[
        ...settings.customMusicFolders,
        if (_defaultDownloadFolder.isNotEmpty) _defaultDownloadFolder,
        if (effectiveDownloadFolder.isNotEmpty) effectiveDownloadFolder,
      ];
      final res = await localLibrary.scan(customFolders: folders);
      localPermissionDenied = res.permissionDenied;
      localTracks = res.tracks;
      scannedDirectories = res.scannedDirectories;
      backgroundSync.setTracks(localTracks);
      _updateBackgroundSync();
      unawaited(_indexLocalTrackHashes());
    } finally {
      scanningLocal = false;
      notifyListeners();
    }
  }

  Future<void> _indexLocalTrackHashes() {
    if (_indexingHashes) {
      _pendingHashReindex = true;
      return _hashIndexFuture ?? Future.value();
    }
    _indexingHashes = true;
    final future = _runIndexLocalTrackHashes();
    _hashIndexFuture = future;
    return future;
  }

  Future<void> _runIndexLocalTrackHashes() async {
    try {
      do {
        _pendingHashReindex = false;
        final snapshot = List<LocalTrack>.from(localTracks);
        final updated = await LocalLibraryService.computeMissingSha256s(
          snapshot,
          _shaCacheEntries,
        );
        _shaCacheEntries = updated;
        for (final entry in updated.entries) {
          _localShaCache[entry.key] = entry.value.sha256;
        }
        await settingsService.saveLocalShaCache(updated);
        notifyListeners();
      } while (_pendingHashReindex);
    } catch (_) {
    } finally {
      _indexingHashes = false;
      _hashIndexFuture = null;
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
    final nextFolders =
        settings.customMusicFolders.where((f) => f != folderPath).toList();
    settings = settings.copyWith(customMusicFolders: nextFolders);
    await settingsService.save(settings);
    notifyListeners();
    await scanLocalLibrary();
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

  Future<void> setOptimize(bool enabled) async {
    if (!connected) return;
    try {
      remotePlayerState = await api.setMode(optimize: enabled);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setEQPreset(String preset, {bool enableOptimize = true}) async {
    if (!connected) return;
    try {
      remotePlayerState = await api.setEQPreset(preset, enableOptimize: enableOptimize);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setEQBands(EQBands bands, {bool enableOptimize = true}) async {
    if (!connected) return;
    try {
      remotePlayerState = await api.setEQBands(bands, enableOptimize: enableOptimize);
      notifyListeners();
    } catch (_) {}
  }

  Track? _resolveRemoteTrack(LibraryTrack item) {
    if (item.remoteTrack != null) return item.remoteTrack;
    final lt = item.localTrack;
    if (lt == null) return null;
    final synced = backgroundSync.remoteTrackForPath(lt.filePath);
    if (synced != null) return synced;
    final sha = localShaByPath[lt.filePath]?.toLowerCase();
    if (sha != null && sha.isNotEmpty) {
      return remoteTracks.where((r) => r.sha256.toLowerCase() == sha).firstOrNull;
    }
    return null;
  }

  /// Plays a unified [LibraryTrack]:
  /// - Disconnected: plays locally via [LocalPlayerService].
  /// - Connected: plays remotely (syncing local-only tracks on demand with 1-track prefetch).
  Future<void> playLibraryTrack(
    LibraryTrack track, {
    List<LibraryTrack>? contextQueue,
  }) async {
    if (!connected) {
      final lt = track.localTrack;
      if (lt == null) {
        throw StateError('Not connected to DropDeck server.');
      }
      final localQueue = contextQueue
              ?.where((t) => t.localTrack != null)
              .map((t) => t.localTrack!)
              .toList() ??
          const <LocalTrack>[];
      if (localQueue.isNotEmpty) {
        final startIdx =
            localQueue.indexWhere((t) => t.filePath == lt.filePath);
        await localPlayer.playQueue(
          localQueue,
          startIndex: startIdx >= 0 ? startIdx : 0,
        );
      } else {
        await localPlayer.playTrack(lt);
      }
      notifyListeners();
      return;
    }

    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    notifyListeners();

    final resolvedTarget = _resolveRemoteTrack(track) ??
        await backgroundSync.ensureSynced(track.localTrack!);

    if (contextQueue != null && contextQueue.isNotEmpty) {
      final syncableQueue = contextQueue
          .where((item) => item.isRemote || BackgroundSyncService.isSyncable(item.localTrack!))
          .toList();
      final targetIdx = syncableQueue.indexWhere((t) => t.id == track.id);

      final resolvedAll = <Track>[];
      var allRemote = syncableQueue.isNotEmpty;
      for (final item in syncableQueue) {
        final rt = item.id == track.id ? resolvedTarget : _resolveRemoteTrack(item);
        if (rt == null) {
          allRemote = false;
          break;
        }
        resolvedAll.add(rt);
      }

      if (allRemote) {
        remotePlayerState = await api.replaceQueue(
          resolvedAll.map((t) => t.sha256).toList(),
          startIndex: targetIdx >= 0 ? targetIdx : 0,
        );
        notifyListeners();
        return;
      }

      remotePlayerState =
          await api.replaceQueue([resolvedTarget.sha256], startIndex: 0);
      if (syncableQueue.length > 1 && targetIdx >= 0) {
        _remoteContextQueue = syncableQueue;
        _remoteContextIndex = targetIdx;
        unawaited(_prefetchNextContextTrack());
      }
      notifyListeners();
      return;
    }

    remotePlayerState = await api.playTrack(resolvedTarget.sha256);
    notifyListeners();
  }

  Future<void> queueLibraryTrack(
    LibraryTrack track, {
    bool playNext = false,
  }) async {
    if (!connected) {
      final lt = track.localTrack;
      if (lt == null) {
        throw StateError('Not connected to DropDeck server.');
      }
      if (playNext) {
        await localPlayer.queuePlayNext(lt);
      } else {
        await localPlayer.queueAdd(lt);
      }
      return;
    }

    final rt = _resolveRemoteTrack(track) ??
        await backgroundSync.ensureSynced(track.localTrack!);
    remotePlayerState = await api.queueAction(
      playNext ? 'play_next' : 'add',
      sha256: rt.sha256,
    );
    notifyListeners();
  }

  Future<void> playLocalTrack(
    LocalTrack track, {
    List<LocalTrack>? contextQueue,
  }) {
    return playLibraryTrack(
      LibraryTrack(localTrack: track),
      contextQueue: contextQueue?.map((t) => LibraryTrack(localTrack: t)).toList(),
    );
  }

  Future<void> queueLocalTrack(LocalTrack track, {bool playNext = false}) {
    return queueLibraryTrack(LibraryTrack(localTrack: track), playNext: playNext);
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

  /// Plays a track on the remote server.
  Future<void> playRemoteTrack(Track track, {List<Track>? contextQueue}) async {
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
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

  Future<void> playRemotePlaylist(
    String playlistId, {
    bool replaceQueue = true,
    int startIndex = 0,
  }) async {
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    remotePlayerState = await api.playPlaylist(
      playlistId,
      replaceQueue: replaceQueue,
      startIndex: startIndex,
    );
    notifyListeners();
  }

  /// Fetches lyrics for [track] from the backend API (for remote/synced tracks),
  /// a sidecar `.lrc` file (for local tracks), or lrclib.net directly.
  Future<TrackLyrics> fetchLyricsForTrack(
    Track track, {
    bool refresh = false,
  }) async {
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

  Future<TrackLyrics> _resolveTrackLyrics(
    Track track, {
    bool refresh = false,
  }) async {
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
        final remoteSha = localShaByPath[path];
        if (remoteSha != null && remoteSha.isNotEmpty) {
          try {
            return await api.getTrackLyrics(remoteSha, refresh: refresh);
          } catch (_) {}
        }
      }

      // Check for sidecar .lrc file next to local audio file
      try {
        final rawText = await readTextFileIfExists(p.setExtension(path, '.lrc'));
        final raw = rawText?.trim() ?? '';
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
      final resp =
          await http.get(getUri, headers: headers).timeout(const Duration(seconds: 8));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        return _lrcLibMapToLyrics(track.sha256, data);
      }
      if (resp.statusCode == 404) {
        final searchUri = Uri.https('lrclib.net', '/api/search', {
          'track_name': title,
          'artist_name': artist,
        });
        final sResp = await http
            .get(searchUri, headers: headers)
            .timeout(const Duration(seconds: 8));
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

  static TrackLyrics _lrcLibMapToLyrics(
    String sha256,
    Map<String, dynamic> data,
  ) {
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

  // --- Unified Transport Controls (routed by connection state) ---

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
          _prefetchedNextId = null;
          final targetItem = _remoteContextQueue[targetIdx];
          final remoteTrack = _resolveRemoteTrack(targetItem) ??
              await backgroundSync.ensureSynced(targetItem.localTrack!);
          remotePlayerState =
              await api.replaceQueue([remoteTrack.sha256], startIndex: 0);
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
        _prefetchedNextId = null;
        final targetItem = _remoteContextQueue[_remoteContextIndex];
        final remoteTrack = _resolveRemoteTrack(targetItem) ??
            await backgroundSync.ensureSynced(targetItem.localTrack!);
        remotePlayerState =
            await api.replaceQueue([remoteTrack.sha256], startIndex: 0);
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

  /// Directly adjusts the remote backend playback/mixer volume.
  Future<void> setRemoteVolume(double volume) async {
    if (!connected) return;
    remotePlayerState = await api.setVolume(volume.clamp(0.0, 1.0));
    notifyListeners();
  }

  Future<void> setMode({
    bool? shuffle,
    String? repeat,
    bool? gapless,
    bool? optimize,
  }) async {
    if (gapless != null) {
      await setGapless(gapless);
    }
    if (optimize != null) {
      await setOptimize(optimize);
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
    final localeCountry =
        (PlatformDispatcher.instance.locale.countryCode ?? '').trim().toUpperCase();
    if (localeCountry.length == 2) return localeCountry;
    return '';
  }

  String get radioSearchScope =>
      settings.radioSearchScope == 'international' ? 'international' : 'country';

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

  Future<List<RadioCountry>> listRadioCountries({
    bool forceRefresh = false,
  }) async {
    if (!connected) {
      throw StateError('Not connected to DropDeck server.');
    }
    if (!forceRefresh &&
        _radioCountriesCache != null &&
        _radioCountriesCache!.isNotEmpty) {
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
      radioFavorites =
          radioFavorites.where((s) => s.stationUuid != uuid).toList();
      _radioFavoriteUuids = {..._radioFavoriteUuids}..remove(uuid);
    } else {
      radioFavorites = [
        station,
        ...radioFavorites.where((s) => s.stationUuid != uuid),
      ];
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
      final existing =
          radioFavorites.where((s) => s.stationUuid == uuid).firstOrNull ??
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
    throw StateError(
      'Station stream details unavailable to favourite. Favourite it from Radio search.',
    );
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
    remotePlayerState =
        await api.playRadioStation(station, queueStations: queueStations);
    notifyListeners();
  }

  Future<void> playRadioFavoriteAt(int index) async {
    if (index < 0 || index >= radioFavorites.length) return;
    await playRadioStation(
      radioFavorites[index],
      queueStations: radioFavorites,
    );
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
    _prefetchedNextId = null;
  }

  void _onRemotePlayerStateUpdated(PlayerState st) {
    if (!connected || _remoteContextQueue.isEmpty) {
      return;
    }
    final currentSha = st.currentTrack?.sha256.toLowerCase();
    if (currentSha == null || currentSha.isEmpty) return;

    final nextIdx = _remoteContextIndex + 1;
    if (nextIdx >= 0 && nextIdx < _remoteContextQueue.length) {
      final nextItem = _remoteContextQueue[nextIdx];
      final resolvedNext = _resolveRemoteTrack(nextItem);
      if (resolvedNext != null &&
          resolvedNext.sha256.toLowerCase() == currentSha) {
        _remoteContextIndex = nextIdx;
        _prefetchedNextId = null;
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
    final nextItem = _remoteContextQueue[nextIdx];
    if (_prefetchedNextId == nextItem.id) return;
    _prefetchedNextId = nextItem.id;

    final remoteTrack = _resolveRemoteTrack(nextItem) ??
        (nextItem.localTrack != null
            ? await backgroundSync.prefetchTrack(nextItem.localTrack!)
            : null);
    if (remoteTrack == null) return;
    if (gen != _remoteContextGen ||
        _remoteContextIndex + 1 != nextIdx ||
        !connected) {
      return;
    }
    final nextQueueIdx = remotePlayerState.queueIndex + 1;
    final alreadyQueuedNext = nextQueueIdx >= 0 &&
        nextQueueIdx < remotePlayerState.queue.length &&
        remotePlayerState.queue[nextQueueIdx].sha256 == remoteTrack.sha256;
    if (!alreadyQueuedNext) {
      try {
        remotePlayerState =
            await api.queueAction('add', sha256: remoteTrack.sha256);
        notifyListeners();
      } catch (_) {}
    }
  }

  // --- Starred Songs & Dynamic Starred Playlist ---

  bool isTrackStarred(Track track) {
    if (!_isRemoteSha(track.sha256)) {
      if (starredLocalPaths.contains(track.sha256)) return true;
      final cachedSha = localShaByPath[track.sha256];
      return cachedSha != null &&
          starredSha256s.contains(cachedSha.toLowerCase());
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
      sha = localShaByPath[path];
      if (sha == null && connected) {
        try {
          sha = await api.computeFileSha256(path);
          _localShaCache[path] = sha.toLowerCase();
        } catch (_) {}
      }
    } else {
      sha = track.sha256.toLowerCase();
      // Also update any matching local path if synced or hashed
      for (final lt in localTracks) {
        final localSha = localShaByPath[lt.filePath]?.toLowerCase();
        if (localSha != null && localSha == sha) {
          if (nextStarred) {
            starredLocalPaths = {...starredLocalPaths, lt.filePath};
          } else {
            starredLocalPaths =
                starredLocalPaths.where((p) => p != lt.filePath).toSet();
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

  Future<void> refreshNewAddedTracks() async {
    if (!connected) {
      if (remoteNewAddedTracks.isNotEmpty) {
        remoteNewAddedTracks = const [];
        notifyListeners();
      }
      return;
    }
    try {
      final tracks = await api.listTracks(
        sort: 'uploaded_at',
        order: 'desc',
        limit: dynamicPlaylistLimit,
      );
      remoteNewAddedTracks = tracks;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshMostPlayedTracks() async {
    if (!connected) {
      if (remoteMostPlayedTracks.isNotEmpty) {
        remoteMostPlayedTracks = const [];
        notifyListeners();
      }
      return;
    }
    try {
      final tracks = await api.listMostPlayedTracks(limit: dynamicPlaylistLimit);
      remoteMostPlayedTracks = tracks;
      notifyListeners();
    } catch (_) {}
  }

  void _rebuildHiddenIndexes() {
    _hiddenBySha.clear();
    _hiddenByLocalPath.clear();
    _hiddenByAlbumKey.clear();
    _hiddenByArtistKey.clear();
    for (final it in hiddenItems) {
      switch (it.kind) {
        case HiddenItemKind.track:
          if (it.sha256.isNotEmpty) _hiddenBySha[it.sha256] = it;
          if (it.localPath.isNotEmpty) _hiddenByLocalPath[it.localPath] = it;
        case HiddenItemKind.album:
          _hiddenByAlbumKey[it.key] = it;
        case HiddenItemKind.artist:
          _hiddenByArtistKey[it.key] = it;
      }
    }
  }

  String _knownShaForLibraryTrack(LibraryTrack track) {
    final remoteSha = track.remoteTrack?.sha256.trim().toLowerCase() ?? '';
    if (_isRemoteSha(remoteSha)) return remoteSha;
    final lp = track.localTrack?.filePath;
    if (lp != null) {
      final cached = localShaByPath[lp]?.trim().toLowerCase() ?? '';
      if (_isRemoteSha(cached)) return cached;
    }
    return '';
  }

  /// Returns the rule currently hiding [track], checking track -> album -> artist.
  HiddenItem? hiddenRuleForTrack(LibraryTrack track) {
    final sha = _knownShaForLibraryTrack(track);
    if (sha.isNotEmpty) {
      final rule = _hiddenBySha[sha];
      if (rule != null) return rule;
    }
    final lp = track.localTrack?.filePath;
    if (lp != null && lp.isNotEmpty) {
      final rule = _hiddenByLocalPath[lp];
      if (rule != null) return rule;
    }
    final aKey = HiddenItem.albumKey(track.album, track.albumArtist);
    final albumRule = _hiddenByAlbumKey[aKey];
    if (albumRule != null) return albumRule;
    final arKey = HiddenItem.artistKey(track.artist);
    return _hiddenByArtistKey[arKey];
  }

  bool isLibraryTrackHidden(LibraryTrack track) => hiddenRuleForTrack(track) != null;

  bool isAlbumHidden(LibraryAlbumSummary album) {
    final aa = album.tracks.isNotEmpty ? album.tracks.first.albumArtist : '';
    final key = HiddenItem.albumKey(album.album, aa);
    return _hiddenByAlbumKey.containsKey(key);
  }

  HiddenItem? hiddenRuleForAlbum(String album, String albumArtist) =>
      _hiddenByAlbumKey[HiddenItem.albumKey(album, albumArtist)];

  HiddenItem? hiddenRuleForArtist(String artist) =>
      _hiddenByArtistKey[HiddenItem.artistKey(artist)];

  bool isArtistHidden(String artist) =>
      _hiddenByArtistKey.containsKey(HiddenItem.artistKey(artist));

  Future<void> _upsertHiddenLocal(HiddenItem item) async {
    final next = hiddenItems
        .where((it) => !(it.kind == item.kind && it.key == item.key))
        .toList()
      ..insert(0, item);
    hiddenItems = next;
    _rebuildHiddenIndexes();
    await settingsService.saveHiddenItems(hiddenItems);
    notifyListeners();
  }

  Future<void> _removeHiddenLocal(HiddenItem item) async {
    hiddenItems = hiddenItems
        .where((it) => !(it.kind == item.kind && it.key == item.key))
        .toList();
    _rebuildHiddenIndexes();
    await settingsService.saveHiddenItems(hiddenItems);
    notifyListeners();
  }

  Future<HiddenItem> hideTrack(LibraryTrack track) async {
    final sha = _knownShaForLibraryTrack(track);
    final lp = track.localTrack?.filePath ?? '';
    final item = HiddenItem.forTrack(
      sha256: sha,
      localPath: sha.isEmpty ? lp : '',
      label: track.title,
      subLabel: track.artist,
      pendingSync: sha.isNotEmpty,
    );
    await _upsertHiddenLocal(item);
    if (connected && !item.isLocalOnly) {
      try {
        final stored = await api.addHiddenItem(item);
        await _upsertHiddenLocal(stored.copyWith(pendingSync: false));
        return stored;
      } catch (_) {}
    }
    return item;
  }

  Future<HiddenItem> hideAlbum(LibraryAlbumSummary album) async {
    final aa = album.tracks.isNotEmpty ? album.tracks.first.albumArtist : '';
    final item = HiddenItem.forAlbum(
      album: album.album,
      albumArtist: aa,
      label: album.album,
      subLabel: album.artist,
      pendingSync: true,
    );
    await _upsertHiddenLocal(item);
    if (connected) {
      try {
        final stored = await api.addHiddenItem(item);
        await _upsertHiddenLocal(stored.copyWith(pendingSync: false));
        return stored;
      } catch (_) {}
    }
    return item;
  }

  Future<HiddenItem> hideArtist(String artist) async {
    final item = HiddenItem.forArtist(
      artist: artist,
      pendingSync: true,
    );
    await _upsertHiddenLocal(item);
    if (connected) {
      try {
        final stored = await api.addHiddenItem(item);
        await _upsertHiddenLocal(stored.copyWith(pendingSync: false));
        return stored;
      } catch (_) {}
    }
    return item;
  }

  Future<void> unhideItem(HiddenItem item) async {
    await _removeHiddenLocal(item);
    if (connected && !item.isLocalOnly) {
      try {
        await api.deleteHiddenItem(item);
      } catch (_) {}
    }
  }

  Future<List<HiddenItem>> hideTracksBatch(List<LibraryTrack> tracks) async {
    final added = <HiddenItem>[];
    for (final t in tracks) {
      added.add(await hideTrack(t));
    }
    return added;
  }

  Future<void> refreshHiddenItems() async {
    if (!connected) return;
    final pendingFailed = <HiddenItem>[];
    for (final it in hiddenItems.where((e) => e.pendingSync && !e.isLocalOnly).toList()) {
      try {
        await api.addHiddenItem(it);
      } on ApiException catch (e) {
        if (e.statusCode == 404) {
          // Older server without /api/hidden — keep local rules silently.
          return;
        }
        pendingFailed.add(it);
      } catch (_) {
        pendingFailed.add(it);
      }
    }
    try {
      final remote = await api.listHiddenItems();
      final localOnly = hiddenItems.where((e) => e.isLocalOnly).toList();
      final merged = <HiddenItem>[...remote];
      for (final p in pendingFailed) {
        final exists = merged.any((m) => m.kind == p.kind && m.key == p.key);
        if (!exists) merged.add(p);
      }
      merged.addAll(localOnly);
      hiddenItems = merged;
      _rebuildHiddenIndexes();
      await settingsService.saveHiddenItems(hiddenItems);
      notifyListeners();
    } on ApiException catch (e) {
      if (e.statusCode == 404) return;
    } catch (_) {}
  }

  void _applyShaReplacements(Map<String, String> replacements) {
    if (replacements.isEmpty) return;

    var starsChanged = false;
    final nextStars = <String>{};
    for (final sha in starredSha256s) {
      final rep = replacements[sha.toLowerCase()];
      if (rep != null) {
        nextStars.add(rep);
        starsChanged = true;
      } else {
        nextStars.add(sha);
      }
    }
    if (starsChanged) {
      starredSha256s = nextStars;
      unawaited(settingsService.saveStars(starredSha256s, starredLocalPaths));
    }

    var hiddenChanged = false;
    hiddenItems = hiddenItems.map((it) {
      if (it.kind == HiddenItemKind.track && it.sha256.isNotEmpty) {
        final rep = replacements[it.sha256.toLowerCase()];
        if (rep != null) {
          hiddenChanged = true;
          return it.copyWith(sha256: rep, key: rep);
        }
      }
      return it;
    }).toList();
    if (hiddenChanged) {
      _rebuildHiddenIndexes();
      unawaited(settingsService.saveHiddenItems(hiddenItems));
    }

    for (final entry in _localShaCache.entries.toList()) {
      final rep = replacements[entry.value.toLowerCase()];
      if (rep != null) {
        _localShaCache[entry.key] = rep;
      }
    }
  }

  Future<Track?> editTrackMetadata(
    LibraryTrack track, {
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
  }) async {
    final rt = track.remoteTrack;
    if (rt != null && connected) {
      final res = await api.updateTrackMetadata(
        rt.sha256,
        title: title,
        artist: artist,
        album: album,
        albumArtist: albumArtist,
      );
      if (res.oldSha256 != res.newSha256) {
        _applyShaReplacements({res.oldSha256: res.newSha256});
      }
      remoteTracks = remoteTracks
          .map((t) => t.sha256.toLowerCase() == res.oldSha256 ? res.track : t)
          .toList();
      if (track.localTrack != null) {
        localMetadataOverrides.remove(track.localTrack!.filePath);
        await settingsService.saveLocalMetadataOverrides(localMetadataOverrides);
      }
      notifyListeners();
      return res.track;
    }

    final lt = track.localTrack;
    if (lt == null) return null;
    final prev = localMetadataOverrides[lt.filePath] ?? const LocalMetadataOverride();
    localMetadataOverrides[lt.filePath] = prev.merge(
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
    );
    await settingsService.saveLocalMetadataOverrides(localMetadataOverrides);
    notifyListeners();
    return null;
  }

  Future<({int updated, int failed, String? firstError})> batchEditTrackMetadata(
    List<LibraryTrack> tracks, {
    String? artist,
    String? album,
    String? albumArtist,
  }) async {
    var updatedCount = 0;
    var failedCount = 0;
    String? firstError;

    final remoteShas = <String>[];
    final localOnly = <LocalTrack>[];
    final localForRemote = <String, String>{};

    for (final t in tracks) {
      final rt = t.remoteTrack;
      if (rt != null && connected) {
        final sha = rt.sha256.toLowerCase();
        remoteShas.add(sha);
        if (t.localTrack != null) {
          localForRemote[sha] = t.localTrack!.filePath;
        }
      } else if (t.localTrack != null) {
        localOnly.add(t.localTrack!);
      }
    }

    if (remoteShas.isNotEmpty) {
      final res = await api.batchUpdateTrackMetadata(
        remoteShas,
        artist: artist,
        album: album,
        albumArtist: albumArtist,
      );
      if (res.replacements.isNotEmpty) {
        _applyShaReplacements(res.replacements);
      }
      final byNewSha = {for (final tr in res.updated) tr.sha256.toLowerCase(): tr};
      final oldByNew = {
        for (final entry in res.replacements.entries) entry.value: entry.key,
      };
      final updatedByOld = <String, Track>{};
      for (final entry in byNewSha.entries) {
        final old = oldByNew[entry.key] ?? entry.key;
        updatedByOld[old] = entry.value;
        final lp = localForRemote[old];
        if (lp != null) {
          localMetadataOverrides.remove(lp);
        }
      }
      remoteTracks = remoteTracks
          .map((t) => updatedByOld[t.sha256.toLowerCase()] ?? t)
          .toList();
      updatedCount += res.updated.length;
      failedCount += res.failed.length;
      if (res.failed.isNotEmpty) {
        firstError = res.failed.first;
      }
    }

    for (final lt in localOnly) {
      final prev = localMetadataOverrides[lt.filePath] ?? const LocalMetadataOverride();
      localMetadataOverrides[lt.filePath] = prev.merge(
        artist: artist,
        album: album,
        albumArtist: albumArtist,
      );
      updatedCount++;
    }

    if (localOnly.isNotEmpty || localForRemote.isNotEmpty) {
      await settingsService.saveLocalMetadataOverrides(localMetadataOverrides);
    }
    notifyListeners();
    return (updated: updatedCount, failed: failedCount, firstError: firstError);
  }

  /// Dynamic list of starred tracks for the active mode.
  List<Track> get starredPlaylistTracks {
    if (!connected) {
      final result = <Track>[];
      final seenPaths = <String>{};
      for (final lt in localTracks) {
        if (!isSupportedAudioExt(lt.ext)) continue;
        final cachedSha = localShaByPath[lt.filePath];
        final isStarred = starredLocalPaths.contains(lt.filePath) ||
            (cachedSha != null &&
                starredSha256s.contains(cachedSha.toLowerCase()));
        if (isStarred && seenPaths.add(lt.filePath)) {
          result.add(lt.toTrack());
        }
      }
      return result;
    }
    return remoteStarredTracks
        .where((t) => isSupportedAudioExt(t.ext))
        .toList();
  }

  /// Dynamic list of most recently added tracks (connected-only, capped at 50).
  List<Track> get newAddedPlaylistTracks {
    if (!connected) return const [];
    return remoteNewAddedTracks
        .where((t) => isSupportedAudioExt(t.ext))
        .take(dynamicPlaylistLimit)
        .toList();
  }

  /// Dynamic list of the authenticated user's most played tracks (connected-only, capped at 50).
  List<Track> get mostPlayedPlaylistTracks {
    if (!connected) return const [];
    return remoteMostPlayedTracks
        .where((t) => isSupportedAudioExt(t.ext))
        .take(dynamicPlaylistLimit)
        .toList();
  }

  Future<void> playDynamicPlaylist(List<Track> tracks, {int startIndex = 0}) async {
    if (!connected || tracks.isEmpty) return;
    final idx = startIndex.clamp(0, tracks.length - 1);
    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    remotePlayerState = await api.replaceQueue(
      tracks.map((t) => t.sha256).toList(),
      startIndex: idx,
    );
    notifyListeners();
  }

  Future<void> playNewAddedPlaylist({int startIndex = 0}) =>
      playDynamicPlaylist(newAddedPlaylistTracks, startIndex: startIndex);

  Future<void> playMostPlayedPlaylist({int startIndex = 0}) =>
      playDynamicPlaylist(mostPlayedPlaylistTracks, startIndex: startIndex);

  Future<void> playStarredPlaylist({int startIndex = 0}) async {
    final tracks = starredPlaylistTracks;
    if (tracks.isEmpty) return;
    final idx = startIndex.clamp(0, tracks.length - 1);

    if (!connected) {
      final localQueue = <LocalTrack>[];
      for (final t in tracks) {
        final match =
            localTracks.where((lt) => lt.filePath == t.sha256).firstOrNull;
        if (match != null) localQueue.add(match);
      }
      if (localQueue.isEmpty) return;
      await localPlayer.playQueue(
        localQueue,
        startIndex: idx.clamp(0, localQueue.length - 1),
      );
      notifyListeners();
      return;
    }

    if (localPlayer.state.isPlaying) {
      await localPlayer.pause();
    }
    _clearRemoteContextQueue();
    remotePlayerState = await api.replaceQueue(
      tracks.map((t) => t.sha256).toList(),
      startIndex: idx,
    );
    notifyListeners();
  }

  /// Queues all syncable local-only tracks in [tracks] for immediate background sync.
  /// Returns the number of tracks queued.
  int syncLibraryTracks(List<LibraryTrack> tracks) {
    if (!connected) return 0;
    final toSync = <LocalTrack>[];
    final seenPaths = <String>{};
    for (final t in tracks) {
      final lt = t.localTrack;
      if (lt == null || t.remoteTrack != null) continue;
      if (!BackgroundSyncService.isSyncable(lt)) continue;
      if (backgroundSync.remoteTrackForPath(lt.filePath) != null) continue;
      if (seenPaths.add(lt.filePath)) {
        toSync.add(lt);
      }
    }
    if (toSync.isNotEmpty) {
      backgroundSync.prioritizeTracks(toSync);
    }
    return toSync.length;
  }

  /// Returns true if a local copy matching [sha256] is already present on this device.
  bool isTrackDownloaded(String sha256) => localTrackForSha(sha256) != null;

  /// Returns the [LocalTrack] matching [sha256], if one exists locally.
  LocalTrack? localTrackForSha(String sha256) {
    final target = sha256.trim().toLowerCase();
    if (target.isEmpty) return null;
    final map = localShaByPath;
    for (final lt in localTracks) {
      if (map[lt.filePath]?.toLowerCase() == target) {
        return lt;
      }
    }
    return null;
  }

  /// Downloads missing remote [tracks] into [effectiveDownloadFolder], skipping any
  /// already present locally by SHA-256 and registering newly downloaded files in-place.
  Future<({int queued, int alreadyLocal, String? error})> downloadTracks(
    List<Track> tracks,
  ) async {
    if (kIsWeb) {
      return (
        queued: 0,
        alreadyLocal: 0,
        error: 'Downloads are disabled on Web.',
      );
    }
    if (!connected) {
      return (
        queued: 0,
        alreadyLocal: 0,
        error: 'Connect to a DropDeck server first.',
      );
    }

    var targetDir = effectiveDownloadFolder;
    if (targetDir.isEmpty) {
      _defaultDownloadFolder = await localLibrary.resolveDefaultDownloadDirectory();
      targetDir = effectiveDownloadFolder;
    }
    if (targetDir.isEmpty) {
      return (
        queued: 0,
        alreadyLocal: 0,
        error: 'Download folder is not configured.',
      );
    }

    if (_hashIndexFuture != null) {
      await _hashIndexFuture;
    }

    try {
      await downloadService.verifyDirectoryWritable(targetDir);
    } catch (e) {
      if (isFileSystemError(e)) {
        if (isAndroidPlatform && settings.downloadFolder.trim().isNotEmpty) {
          return (
            queued: 0,
            alreadyLocal: 0,
            error:
                'Selected download folder is not writable on Android. Reset to the default DropDeck folder in Settings.',
          );
        }
        final detail = describeFileSystemError(e, isAndroid: isAndroidPlatform);
        return (
          queued: 0,
          alreadyLocal: 0,
          error: 'Download folder is not writable: $detail',
        );
      }
      return (
        queued: 0,
        alreadyLocal: 0,
        error: 'Download folder is not writable: $e',
      );
    }

    final res = downloadService.enqueueTracks(
      tracks,
      targetDir: targetDir,
      isAlreadyLocal: isTrackDownloaded,
      onTrackDownloaded: _registerDownloadedLocalTrack,
    );
    return (queued: res.queued, alreadyLocal: res.alreadyLocal, error: null);
  }

  Future<void> _registerDownloadedLocalTrack(
    Track remoteTrack,
    String filePath,
    String verifiedSha,
  ) async {
    final canonical = p.normalize(filePath);
    final normalizedSha = verifiedSha.trim().toLowerCase();

    var size = remoteTrack.fileSize;
    var modifiedMs = DateTime.now().millisecondsSinceEpoch;
    ParsedAudioMetadata? meta;

    try {
      final stat = statFileSyncIfExists(canonical);
      if (stat != null) {
        size = stat.size;
        modifiedMs = stat.modifiedMs;
        meta = await LocalTagReader.readFilePath(canonical);
      }
    } catch (_) {}

    if (normalizedSha.isNotEmpty) {
      _shaCacheEntries[canonical] = CachedFileHash(
        size: size,
        modifiedMs: modifiedMs,
        sha256: normalizedSha,
      );
      _localShaCache[canonical] = normalizedSha;
      await settingsService.saveLocalShaCache(_shaCacheEntries);
    }

    final ext = remoteTrack.ext.trim().isNotEmpty
        ? remoteTrack.ext.trim().toLowerCase()
        : p.extension(canonical).toLowerCase();
    final localTrack = LocalTrack(
      filePath: canonical,
      filename: p.basename(canonical),
      ext: ext,
      fileSize: size,
      tagTitle: meta?.title ?? remoteTrack.title,
      tagArtist: meta?.artist ?? remoteTrack.artist,
      tagAlbum: meta?.album ?? remoteTrack.album,
      tagAlbumArtist: meta?.albumArtist ??
          (remoteTrack.albumArtist.isNotEmpty ? remoteTrack.albumArtist : null),
      trackNumber:
          (meta != null && meta.trackNumber > 0) ? meta.trackNumber : remoteTrack.trackNumber,
      durationMs:
          (meta != null && meta.durationMs > 0) ? meta.durationMs : remoteTrack.durationMs,
    );

    final nextTracks = localTracks.where((t) => t.filePath != canonical).toList()
      ..add(localTrack)
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    localTracks = nextTracks;
    backgroundSync.setTracks(localTracks);
    libraryRevision++;
    notifyListeners();
  }

  Future<int> deleteRemoteTracks(List<String> sha256s) async {
    if (!connected) return 0;
    final shas = sha256s
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    if (shas.isEmpty) return 0;

    List<String> deleted;
    if (shas.length == 1) {
      await api.deleteTrack(shas.first);
      deleted = shas;
    } else {
      deleted = await api.deleteTracks(shas);
      if (deleted.isEmpty) {
        deleted = shas;
      }
    }
    _applyRemoteDeleted(deleted);
    unawaited(refreshRemoteLibrary());
    unawaited(refreshStarredTracks());
    return deleted.length;
  }

  Future<int> deleteRemoteAlbum(LibraryAlbumSummary album) async {
    if (!connected) return 0;
    final remoteShas = album.tracks
        .map((t) => t.remoteTrack?.sha256)
        .whereType<String>()
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    if (remoteShas.isEmpty) return 0;

    final albumArtist = album.tracks
            .map((t) => t.remoteTrack?.albumArtist.trim() ?? '')
            .firstWhere((a) => a.isNotEmpty, orElse: () => '');

    final deleted = albumArtist.isNotEmpty
        ? await api.deleteAlbum(album.album, albumArtist: albumArtist)
        : await api.deleteTracks(remoteShas);

    _applyRemoteDeleted(deleted.isNotEmpty ? deleted : remoteShas);
    unawaited(refreshRemoteLibrary());
    unawaited(refreshStarredTracks());
    return deleted.isNotEmpty ? deleted.length : remoteShas.length;
  }

  void _applyRemoteDeleted(List<String> sha256s) {
    final removedSet = sha256s
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet();
    if (removedSet.isEmpty) return;

    remoteTracks = remoteTracks
        .where((t) => !removedSet.contains(t.sha256.toLowerCase()))
        .toList();
    remoteStarredTracks = remoteStarredTracks
        .where((t) => !removedSet.contains(t.sha256.toLowerCase()))
        .toList();
    starredSha256s = starredSha256s.difference(removedSet);
    backgroundSync.markDeletedBySha256(removedSet);
    libraryRevision++;
    notifyListeners();
  }

  Future<({int deleted, List<String> failedPaths, String? failureReason})>
      deleteLocalTracks(
    List<LocalTrack> tracks, {
    Future<void> Function(String filePath)? deleteFile,
    Future<bool> Function()? ensureLegacyWritePermission,
    bool? isAndroidOverride,
  }) async {
    final deletedPaths = <String>{};
    final failedPaths = <String>[];
    final seen = <String>{};
    final uniqueTracks = <LocalTrack>[];
    for (final lt in tracks) {
      if (seen.add(lt.filePath)) {
        uniqueTracks.add(lt);
      }
    }

    if (uniqueTracks.isEmpty) {
      return (deleted: 0, failedPaths: const <String>[], failureReason: null);
    }

    // Release any active playback handles before deleting files from disk.
    await localPlayer.removeFilePaths(uniqueTracks.map((t) => t.filePath).toSet());

    final isAndroid = isAndroidOverride ?? isAndroidPlatform;
    var checkedLegacyPermission = false;
    String? failureReason;

    Future<void> performDelete(String filePath) async {
      if (deleteFile != null) {
        await deleteFile(filePath);
      } else {
        await deleteFileIfExists(filePath);
      }
    }

    for (final lt in uniqueTracks) {
      try {
        await performDelete(lt.filePath);
        deletedPaths.add(lt.filePath);
      } catch (e) {
        if (!isFileSystemError(e)) {
          failedPaths.add(lt.filePath);
          failureReason ??= e.toString();
          continue;
        }
        var retriedSuccess = false;
        if (!checkedLegacyPermission &&
            (isAndroid || ensureLegacyWritePermission != null)) {
          checkedLegacyPermission = true;
          final granted = await (ensureLegacyWritePermission ??
              localLibrary.ensureLegacyWritePermission)();
          if (granted) {
            try {
              await performDelete(lt.filePath);
              deletedPaths.add(lt.filePath);
              retriedSuccess = true;
            } catch (retryErr) {
              failureReason ??= isFileSystemError(retryErr)
                  ? _describeDeleteError(retryErr, isAndroid: isAndroid)
                  : retryErr.toString();
            }
          }
        }
        if (!retriedSuccess) {
          failedPaths.add(lt.filePath);
          failureReason ??= _describeDeleteError(e, isAndroid: isAndroid);
        }
      }
    }

    if (deletedPaths.isNotEmpty) {
      localTracks = localTracks
          .where((t) => !deletedPaths.contains(t.filePath))
          .toList();
      for (final path in deletedPaths) {
        _localShaCache.remove(path);
        _shaCacheEntries.remove(path);
        starredLocalPaths.remove(path);
      }
      unawaited(settingsService.saveLocalShaCache(_shaCacheEntries));
      unawaited(settingsService.saveStars(starredSha256s, starredLocalPaths));
      backgroundSync.setTracks(localTracks);
      libraryRevision++;
      notifyListeners();
    }

    return (
      deleted: deletedPaths.length,
      failedPaths: failedPaths,
      failureReason: failureReason,
    );
  }

  static String _describeDeleteError(
    Object e, {
    required bool isAndroid,
  }) =>
      describeFileSystemError(e, isAndroid: isAndroid);

  Future<
      ({
        int localDeleted,
        int remoteDeleted,
        List<String> failedLocalPaths,
        String? localFailureReason,
      })> deleteLibraryTracks(
    List<LibraryTrack> tracks,
    DeleteScope scope, {
    Future<void> Function(String filePath)? deleteFile,
    Future<bool> Function()? ensureLegacyWritePermission,
    bool? isAndroidOverride,
  }) async {
    var remoteDeleted = 0;
    var localDeleted = 0;
    var failedLocalPaths = <String>[];
    String? localFailureReason;

    if (scope == DeleteScope.remote || scope == DeleteScope.both) {
      final shas = tracks
          .map((t) => t.remoteTrack?.sha256)
          .whereType<String>()
          .toList();
      if (shas.isNotEmpty && connected) {
        remoteDeleted = await deleteRemoteTracks(shas);
      }
    }

    if (scope == DeleteScope.local || scope == DeleteScope.both) {
      final locals = tracks.map((t) => t.localTrack).whereType<LocalTrack>().toList();
      if (locals.isNotEmpty) {
        final res = await deleteLocalTracks(
          locals,
          deleteFile: deleteFile,
          ensureLegacyWritePermission: ensureLegacyWritePermission,
          isAndroidOverride: isAndroidOverride,
        );
        localDeleted = res.deleted;
        failedLocalPaths = res.failedPaths;
        localFailureReason = res.failureReason;
      }
    }

    return (
      localDeleted: localDeleted,
      remoteDeleted: remoteDeleted,
      failedLocalPaths: failedLocalPaths,
      localFailureReason: localFailureReason,
    );
  }

  void _updateBackgroundSync() {
    backgroundSync.setEnabled(connected, tracks: localTracks);
  }

  Future<void> refreshSyncPeers() async {
    if (!connected) return;
    try {
      syncState = await api.getSyncPeers();
      notifyListeners();
    } catch (_) {}
  }

  /// Finds the sync peer entry matching [profile] (checks current server's sync list).
  SyncPeer? syncPeerForProfile(ServerProfile profile) {
    return syncState.peerByIdOrUrl(profile.id, profile.normalizedUrl);
  }

  /// Starts a one-way server-to-server pull sync from the active server into [target].
  /// Authenticates to [target] directly, then asks [target] to pull from the active server.
  Future<void> startSyncToProfile(
    ServerProfile target, {
    SyncOptions options = const SyncOptions(),
  }) async {
    if (!connected) {
      throw StateError('Connect to a source server before syncing');
    }
    final active = settings.activeServer;
    final sourceUrl = settings.baseUrl;
    final sourceToken = settings.token;
    final sourceName = active?.displayName ?? sourceUrl;
    final sourceId = active?.id ?? sourceUrl;

    // Login to the target server using a temporary client so we don't disrupt the active session.
    final targetApi = ApiClient(baseUrl: target.normalizedUrl);
    final targetToken = await targetApi.login(target.username, target.password);

    // Start pull on the target server (source = active server).
    await api.startPullSync(
      targetBaseUrl: target.normalizedUrl,
      targetToken: targetToken,
      peerId: sourceId,
      sourceUrl: sourceUrl,
      sourceToken: sourceToken,
      sourceName: sourceName,
      options: options,
    );

    // Also record the target as a known peer on the active server by initiating a
    // metadata-light refresh or optimistic state so Settings can show status immediately.
    syncState = SyncStateSnapshot(
      job: SyncJobState(
        status: 'transferring',
        peerId: target.id,
        peerName: target.displayName,
        peerUrl: target.normalizedUrl,
      ),
      peers: syncState.peers,
    );
    notifyListeners();

    // Poll target server briefly until completed so the active server can track completion.
    unawaited(_watchTargetSync(targetApi, target, sourceId, sourceUrl, sourceToken, sourceName));
  }

  Future<void> _watchTargetSync(
    ApiClient targetApi,
    ServerProfile target,
    String sourceId,
    String sourceUrl,
    String sourceToken,
    String sourceName,
  ) async {
    for (var i = 0; i < 600; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      try {
        final snap = await targetApi.getSyncPeers();
        final job = snap.job;
        syncState = SyncStateSnapshot(
          job: SyncJobState(
            status: job.status,
            peerId: target.id,
            peerName: target.displayName,
            peerUrl: target.normalizedUrl,
            totalTracks: job.totalTracks,
            syncedTracks: job.syncedTracks,
            skippedTracks: job.skippedTracks,
            hiddenTracks: job.hiddenTracks,
            deletedTracks: job.deletedTracks,
            totalBytes: job.totalBytes,
            transferredBytes: job.transferredBytes,
            currentTrack: job.currentTrack,
            error: job.error,
          ),
          peers: [
            ...syncState.peers.where((p) => p.id != target.id),
            SyncPeer(
              id: target.id,
              name: target.displayName,
              baseUrl: target.normalizedUrl,
              lastStatus: job.status == 'completed' ? 'completed' : job.status,
              lastSyncedAt: job.status == 'completed' ? DateTime.now().toUtc() : null,
              syncedCount: job.syncedTracks,
              totalCount: job.totalTracks,
              lastError: job.error,
            ),
          ],
        );
        notifyListeners();
        if (!job.isActive) {
          // If completed, also register target on active server as a ready multi-room peer.
          if (job.status == 'completed' && connected) {
            try {
              await api.startPullSync(
                targetBaseUrl: settings.baseUrl,
                targetToken: settings.token,
                peerId: target.id,
                sourceUrl: target.normalizedUrl,
                sourceToken: targetApi.token ?? '',
                sourceName: target.displayName,
                options: const SyncOptions(
                  includePlaylists: false,
                  includeStars: false,
                  includeHidden: false,
                  deletionMode: SyncDeletionMode.skip,
                ),
              );
            } catch (_) {}
          }
          break;
        }
      } catch (_) {
        break;
      }
    }
  }

  Future<void> toggleMultiRoomPeer(String peerId, bool enabled) async {
    if (!connected) return;
    multiRoomState = await api.setMultiRoom([peerId], enabled);
    await refreshSyncPeers();
    notifyListeners();
  }

  Future<TransferPlaybackResult?> switchAndTransferPlayback(
    ServerProfile target, {
    required bool resumeOnTarget,
    required bool keepPlayingSource,
  }) async {
    final prevState = remotePlayerState;
    final prevProfile = settings.activeServer;
    final prevToken = settings.token;
    final shas = prevState.queue.map((t) => t.sha256).toList();
    final startIdx = prevState.queueIndex < 0 ? 0 : prevState.queueIndex;
    final posMs = prevState.positionMs;
    final startedAt = DateTime.now();

    final ok = await connectToServer(
      target.id,
      stopRemotePlayback: !keepPlayingSource,
      logoutSource: !keepPlayingSource,
    );
    if (!ok || !connected) return null;
    if (shas.isEmpty) return null;

    final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
    final adjustedPos = prevState.isPlaying ? posMs + elapsedMs : posMs;
    try {
      final result = await api.transferPlayback(
        trackSha256s: shas,
        startIndex: startIdx,
        positionMs: adjustedPos < 0 ? 0 : adjustedPos,
        resume: resumeOnTarget,
        shuffle: prevState.shuffle,
        repeat: prevState.repeat,
        gapless: prevState.gapless,
        optimize: prevState.optimize,
        eqPreset: prevState.eqPreset,
        eqBands: prevState.eqBands.toJson(),
      );
      remotePlayerState = result.state;
      // When choosing "Play on Both", pair & enable multi-room on the new active
      // server pointing back to the previous server so next/prev/pause/stop stay linked.
      if (keepPlayingSource && prevProfile != null) {
        try {
          multiRoomState = await api.setMultiRoom(
            [prevProfile.id],
            true,
            peerName: prevProfile.displayName,
            peerUrl: prevProfile.normalizedUrl,
            peerToken: prevToken,
          );
          await refreshSyncPeers();
        } catch (_) {}
      }
      notifyListeners();
      return result;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    backgroundSync.removeListener(notifyListeners);
    downloadService.removeListener(notifyListeners);
    localPlayer.removeListener(notifyListeners);
    backgroundSync.dispose();
    downloadService.dispose();
    localPlayer.dispose();
    _stateSub?.cancel();
    _wsConnSub?.cancel();
    _libSub?.cancel();
    _cdSub?.cancel();
    _syncSub?.cancel();
    _mrSub?.cancel();
    ws.dispose();
    super.dispose();
  }
}
