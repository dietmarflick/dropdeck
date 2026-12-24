import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'api_client_stub.dart' if (dart.library.io) 'api_client_io.dart';
import 'models.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;
  ApiException(this.statusCode, this.message);

  @override
  String toString() => 'ApiException($statusCode): $message';
}

class DownloadCancelledException implements Exception {
  const DownloadCancelledException();

  @override
  String toString() => 'Download cancelled';
}

class CheckTrackResult {
  final bool exists;
  final Track? track;
  CheckTrackResult({required this.exists, this.track});
}

class ApiClient {
  String baseUrl;
  String? token;
  String? username;

  ApiClient({this.baseUrl = 'http://localhost:8877', this.token, this.username});

  Map<String, String> get authHeaders => {
        if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        ...authHeaders,
      };

  String coverUrl(String sha256) => _uri('/api/tracks/$sha256/cover').toString();
  String downloadUrl(String sha256) => _uri('/api/tracks/$sha256/download').toString();
  String cdCoverUrl(String discId) => _uri('/api/cd/cover', {'disc_id': discId}).toString();
  String radioFaviconUrl(String stationUuid) => _uri('/api/radio/stations/$stationUuid/favicon').toString();

  Uri _uri(String path, [Map<String, String>? query]) {
    final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$cleanBase$path').replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> health() async {
    final resp = await http.get(_uri('/api/health'));
    return _decode(resp);
  }

  Future<LibraryStats> getLibraryStats() async {
    final resp = await http.get(_uri('/api/library/stats'), headers: _headers);
    return LibraryStats.fromJson(_decode(resp));
  }

  Future<String> login(String username, String password) async {
    final resp = await http.post(
      _uri('/api/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'username': username, 'password': password}),
    );
    final data = _decode(resp);
    token = data['token'] as String;
    this.username = data['username'] as String;
    return token!;
  }

  Future<void> logout() async {
    if (token != null && token!.isNotEmpty) {
      await http.post(_uri('/api/auth/logout'), headers: _headers);
    }
    token = null;
  }

  Future<PlayerState> getPlayerState() async {
    final resp = await http.get(_uri('/api/player/state'), headers: _headers);
    return PlayerState.fromJson(_decode(resp));
  }

  Future<CheckTrackResult> checkTrack(String sha256Hex, String filename) async {
    final resp = await http.post(
      _uri('/api/tracks/check'),
      headers: _headers,
      body: jsonEncode({'sha256': sha256Hex, 'original_filename': filename}),
    );
    final data = _decode(resp);
    final exists = data['exists'] as bool? ?? false;
    return CheckTrackResult(
      exists: exists,
      track: exists && data['track'] != null
          ? Track.fromJson(data['track'] as Map<String, dynamic>)
          : null,
    );
  }

  String computeBytesSha256(List<int> bytes) {
    return sha256.convert(bytes).toString();
  }

  Future<Track> uploadBytes(
    String filename,
    Uint8List bytes, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.1);
    final resp = await http.post(
      _uri('/api/tracks/upload'),
      headers: {
        ...authHeaders,
        'X-Filename': p.basename(filename),
        'Content-Type': 'application/octet-stream',
      },
      body: bytes,
    );
    onProgress?.call(1.0);
    final data = _decode(resp);
    return Track.fromJson(data['track'] as Map<String, dynamic>);
  }

  Future<String> computeFileSha256(String filePath) =>
      computeFileSha256Impl(filePath);

  Future<Track> uploadFile(
    String filePath, {
    void Function(double progress)? onProgress,
  }) async {
    final data = await uploadFileImpl(
      filePath,
      uri: _uri('/api/tracks/upload'),
      authHeaders: authHeaders,
      filename: p.basename(filePath),
      decodeBody: _decodeRaw,
      onProgress: onProgress,
    );
    return Track.fromJson(data['track'] as Map<String, dynamic>);
  }

  /// Streams a stored track 1:1 from `/api/tracks/{sha256}/download` into a temporary
  /// `.part` file, verifies SHA-256 incrementally, and atomically renames to [destinationPath].
  Future<String> downloadTrack(
    String sha256Hex,
    String destinationPath, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) {
    final expectedSha = sha256Hex.trim().toLowerCase();
    return downloadTrackImpl(
      expectedSha,
      destinationPath,
      uri: _uri('/api/tracks/$expectedSha/download'),
      authHeaders: authHeaders,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  Future<List<Track>> listTracks({
    String sort = 'uploaded_at',
    String order = 'desc',
    String? uploadedBy,
    int? limit,
    int? offset,
    bool includeHidden = false,
  }) async {
    final q = <String, String>{'sort': sort, 'order': order};
    if (uploadedBy != null && uploadedBy.isNotEmpty) q['uploaded_by'] = uploadedBy;
    if (limit != null) q['limit'] = '$limit';
    if (offset != null) q['offset'] = '$offset';
    if (includeHidden) q['include_hidden'] = 'true';
    final resp = await http.get(_uri('/api/tracks', q), headers: _headers);
    final data = _decode(resp);
    return (data['tracks'] as List<dynamic>? ?? const [])
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<Track>> listAllTracks({
    String sort = 'title',
    String order = 'asc',
    bool includeHidden = true,
  }) async {
    const pageSize = 500;
    const maxPages = 200;
    final all = <Track>[];
    for (var page = 0; page < maxPages; page++) {
      final batch = await listTracks(
        sort: sort,
        order: order,
        limit: pageSize,
        offset: page * pageSize,
        includeHidden: includeHidden,
      );
      all.addAll(batch);
      if (batch.length < pageSize) break;
    }
    return all;
  }

  Future<List<ArtistSummary>> listArtists() async {
    final resp = await http.get(_uri('/api/artists'), headers: _headers);
    final data = _decode(resp);
    return (data['artists'] as List<dynamic>? ?? const [])
        .map((e) => ArtistSummary.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<AlbumSummary>> listAlbums({String? artist}) async {
    final q = artist != null && artist.isNotEmpty ? {'artist': artist} : null;
    final resp = await http.get(_uri('/api/albums', q), headers: _headers);
    final data = _decode(resp);
    return (data['albums'] as List<dynamic>? ?? const [])
        .map((e) => AlbumSummary.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> deleteTrack(String sha256) async {
    final resp = await http.delete(
      _uri('/api/tracks/$sha256'),
      headers: _headers,
    );
    _decode(resp);
  }

  Future<List<String>> deleteTracks(List<String> sha256s) async {
    final resp = await http.post(
      _uri('/api/tracks/delete'),
      headers: {
        ..._headers,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'sha256s': sha256s}),
    );
    final data = _decode(resp);
    return (data['sha256s'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
  }

  Future<List<String>> deleteAlbum(String album, {String? albumArtist}) async {
    final resp = await http.post(
      _uri('/api/albums/delete'),
      headers: {
        ..._headers,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'album': album,
        if (albumArtist != null && albumArtist.isNotEmpty)
          'album_artist': albumArtist,
      }),
    );
    final data = _decode(resp);
    return (data['sha256s'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
  }

  Future<SearchResult> search({String q = '', String? artist, String? album, String? uploadedBy}) async {
    final params = <String, String>{};
    if (q.isNotEmpty) params['q'] = q;
    if (artist != null && artist.isNotEmpty) params['artist'] = artist;
    if (album != null && album.isNotEmpty) params['album'] = album;
    if (uploadedBy != null && uploadedBy.isNotEmpty) params['uploaded_by'] = uploadedBy;
    final resp = await http.get(_uri('/api/search', params), headers: _headers);
    return SearchResult.fromJson(_decode(resp));
  }

  Future<List<PlaylistSummary>> listPlaylists({String q = ''}) async {
    final params = q.isNotEmpty ? {'q': q} : null;
    final resp = await http.get(_uri('/api/playlists', params), headers: _headers);
    final data = _decode(resp);
    return (data['playlists'] as List<dynamic>? ?? const [])
        .map((e) => PlaylistSummary.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<PlaylistDetail> createPlaylist(String name, List<String> trackSha256s) async {
    final resp = await http.post(
      _uri('/api/playlists'),
      headers: _headers,
      body: jsonEncode({'name': name, 'track_sha256s': trackSha256s}),
    );
    return PlaylistDetail.fromJson(_decode(resp));
  }

  Future<PlaylistDetail> getPlaylist(String id) async {
    final resp = await http.get(_uri('/api/playlists/$id'), headers: _headers);
    return PlaylistDetail.fromJson(_decode(resp));
  }

  Future<PlaylistDetail> updatePlaylist(String id, {String? name, List<String>? trackSha256s}) async {
    final resp = await http.put(
      _uri('/api/playlists/$id'),
      headers: _headers,
      body: jsonEncode({
        if (name != null) 'name': name,
        if (trackSha256s != null) 'track_sha256s': trackSha256s,
      }),
    );
    return PlaylistDetail.fromJson(_decode(resp));
  }

  Future<void> deletePlaylist(String id) async {
    final resp = await http.delete(_uri('/api/playlists/$id'), headers: _headers);
    _decode(resp);
  }

  Future<PlayerState> playPlaylist(String id, {bool replaceQueue = true, int startIndex = 0}) async {
    final resp = await http.post(
      _uri('/api/playlists/$id/play'),
      headers: _headers,
      body: jsonEncode({'replace_queue': replaceQueue, 'start_index': startIndex}),
    );
    return PlayerState.fromJson(_decode(resp));
  }

  Future<TrackLyrics> getTrackLyrics(String sha256, {bool refresh = false}) async {
    final q = refresh ? {'refresh': '1'} : null;
    final resp = await http.get(_uri('/api/tracks/$sha256/lyrics', q), headers: _headers);
    return TrackLyrics.fromJson(_decode(resp));
  }

  Future<PlayerState> playTrack(String sha256) async {
    final resp = await http.post(
      _uri('/api/player/play'),
      headers: _headers,
      body: jsonEncode({'sha256': sha256}),
    );
    return PlayerState.fromJson(_decode(resp));
  }

  Future<PlayerState> pause() async => _playerAction('/api/player/pause');
  Future<PlayerState> resume() async => _playerAction('/api/player/resume');
  Future<PlayerState> stop() async => _playerAction('/api/player/stop');
  Future<PlayerState> next() async => _playerAction('/api/player/next');
  Future<PlayerState> previous() async => _playerAction('/api/player/previous');

  Future<PlayerState> seek(int positionMs) async =>
      _playerAction('/api/player/seek', {'position_ms': positionMs});

  Future<PlayerState> setVolume(double volume) async =>
      _playerAction('/api/player/volume', {'volume': volume});

  Future<PlayerState> setMode({
    bool? shuffle,
    String? repeat,
    bool? gapless,
    bool? optimize,
  }) async =>
      _playerAction('/api/player/mode', {
        if (shuffle != null) 'shuffle': shuffle,
        if (repeat != null) 'repeat': repeat,
        if (gapless != null) 'gapless': gapless,
        if (optimize != null) 'optimize': optimize,
      });

  Future<PlayerState> setEQPreset(String preset, {bool enableOptimize = true}) async =>
      _playerAction('/api/player/mode', {
        'eq_preset': preset,
        if (enableOptimize) 'optimize': true,
      });

  Future<PlayerState> setEQBands(EQBands bands, {bool enableOptimize = true}) async =>
      _playerAction('/api/player/mode', {
        'eq_preset': 'custom',
        'eq_bands': bands.toJson(),
        if (enableOptimize) 'optimize': true,
      });

  Future<PlayerState> queueAction(String action, {String? sha256, int? index}) async =>
      _playerAction('/api/player/queue', {
        'action': action,
        if (sha256 != null) 'sha256': sha256,
        if (index != null) 'index': index,
      });

  Future<PlayerState> replaceQueue(List<String> trackSha256s, {int startIndex = 0}) async =>
      _playerAction('/api/player/queue', {
        'action': 'replace',
        'track_sha256s': trackSha256s,
        'start_index': startIndex,
      });

  Future<List<Track>> listStarredTracks() async {
    final resp = await http.get(_uri('/api/stars'), headers: _headers);
    final data = _decode(resp);
    return (data['tracks'] as List<dynamic>? ?? [])
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<Track>> listMostPlayedTracks({int limit = 50}) async {
    final resp = await http.get(
      _uri('/api/tracks/most-played', {'limit': '$limit'}),
      headers: _headers,
    );
    final data = _decode(resp);
    return (data['tracks'] as List<dynamic>? ?? const [])
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> setTrackStar(String sha256, bool starred) async {
    final resp = await http.put(
      _uri('/api/stars/$sha256'),
      headers: _headers,
      body: jsonEncode({'starred': starred}),
    );
    _decode(resp);
  }

  Future<List<HiddenItem>> listHiddenItems() async {
    final resp = await http.get(_uri('/api/hidden'), headers: _headers);
    final data = _decode(resp);
    return (data['items'] as List<dynamic>? ?? const [])
        .map((e) => HiddenItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<HiddenItem> addHiddenItem(HiddenItem item) async {
    final resp = await http.put(
      _uri('/api/hidden'),
      headers: {
        ..._headers,
        'Content-Type': 'application/json',
      },
      body: jsonEncode(item.toJson(includeLocalFields: false)),
    );
    return HiddenItem.fromJson(_decode(resp));
  }

  Future<void> deleteHiddenItem(HiddenItem item) async {
    final q = <String, String>{'kind': item.kindString};
    switch (item.kind) {
      case HiddenItemKind.track:
        q['sha256'] = item.sha256.isNotEmpty ? item.sha256 : item.key;
      case HiddenItemKind.album:
        q['album'] = item.album;
        if (item.albumArtist.isNotEmpty) q['album_artist'] = item.albumArtist;
      case HiddenItemKind.artist:
        q['artist'] = item.artist.isNotEmpty ? item.artist : item.label;
    }
    final resp = await http.delete(_uri('/api/hidden', q), headers: _headers);
    _decode(resp);
  }

  Future<({String oldSha256, String newSha256, Track track})> updateTrackMetadata(
    String sha256, {
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
  }) async {
    final body = <String, dynamic>{
      if (title != null) 'title': title,
      if (artist != null) 'artist': artist,
      if (album != null) 'album': album,
      if (albumArtist != null) 'album_artist': albumArtist,
    };
    final resp = await http.patch(
      _uri('/api/tracks/${sha256.trim().toLowerCase()}'),
      headers: {
        ..._headers,
        'Content-Type': 'application/json',
      },
      body: jsonEncode(body),
    );
    final data = _decode(resp);
    return (
      oldSha256: (data['old_sha256'] as String? ?? sha256).toLowerCase(),
      newSha256: (data['new_sha256'] as String? ?? sha256).toLowerCase(),
      track: Track.fromJson(data['track'] as Map<String, dynamic>),
    );
  }

  Future<({List<Track> updated, Map<String, String> replacements, List<String> failed})>
      batchUpdateTrackMetadata(
    List<String> sha256s, {
    String? artist,
    String? album,
    String? albumArtist,
  }) async {
    final body = <String, dynamic>{
      'sha256s': sha256s,
      if (artist != null) 'artist': artist,
      if (album != null) 'album': album,
      if (albumArtist != null) 'album_artist': albumArtist,
    };
    final resp = await http.post(
      _uri('/api/tracks/metadata'),
      headers: {
        ..._headers,
        'Content-Type': 'application/json',
      },
      body: jsonEncode(body),
    );
    final data = _decode(resp);
    final updated = (data['updated'] as List<dynamic>? ?? const [])
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
    final replacements = <String, String>{};
    final rawRep = data['replacements'];
    if (rawRep is Map<String, dynamic>) {
      for (final entry in rawRep.entries) {
        replacements[entry.key.toLowerCase()] = entry.value.toString().toLowerCase();
      }
    }
    final failed = (data['failed'] as List<dynamic>? ?? const [])
        .map((e) => (e is Map<String, dynamic> ? (e['error']?.toString() ?? 'error') : e.toString()))
        .toList();
    return (updated: updated, replacements: replacements, failed: failed);
  }

  Future<CdState> getCdState() async {
    final resp = await http.get(_uri('/api/cd/state'), headers: _headers);
    return CdState.fromJson(_decode(resp));
  }

  Future<CdState> refreshCdLookup({String? releaseId}) async {
    final resp = await http.post(
      _uri('/api/cd/lookup'),
      headers: _headers,
      body: jsonEncode({
        if (releaseId != null && releaseId.isNotEmpty) 'release_id': releaseId,
      }),
    );
    return CdState.fromJson(_decode(resp));
  }

  Future<CdState> resetCdMetadata() async {
    final resp = await http.post(_uri('/api/cd/reset'), headers: _headers);
    return CdState.fromJson(_decode(resp));
  }

  Future<PlayerState> playCdTrack(int trackNumber) async {
    final resp = await http.post(
      _uri('/api/cd/play'),
      headers: _headers,
      body: jsonEncode({'track_number': trackNumber}),
    );
    return PlayerState.fromJson(_decode(resp));
  }

  Future<void> ejectCd() async {
    final resp = await http.post(_uri('/api/cd/eject'), headers: _headers);
    _decode(resp);
  }

  Future<CdState> importCdTracks({
    List<int>? trackNumbers,
    String? artist,
    String? album,
    String? year,
    String? tag,
    String? releaseId,
  }) async {
    final resp = await http.post(
      _uri('/api/cd/import'),
      headers: _headers,
      body: jsonEncode({
        if (trackNumbers != null) 'track_numbers': trackNumbers,
        if (artist != null) 'artist': artist,
        if (album != null) 'album': album,
        if (year != null) 'year': year,
        if (tag != null) 'tag': tag,
        if (releaseId != null && releaseId.isNotEmpty) 'release_id': releaseId,
      }),
    );
    return CdState.fromJson(_decode(resp));
  }

  Future<CdState> cancelCdImport() async {
    final resp = await http.post(_uri('/api/cd/import/cancel'), headers: _headers);
    return CdState.fromJson(_decode(resp));
  }

  Future<CdImportSettings> getCdSettings() async {
    final resp = await http.get(_uri('/api/cd/settings'), headers: _headers);
    return CdImportSettings.fromJson(_decode(resp));
  }

  Future<CdImportSettings> updateCdSettings(CdImportSettings settings) async {
    final resp = await http.put(
      _uri('/api/cd/settings'),
      headers: _headers,
      body: jsonEncode(settings.toJson()),
    );
    return CdImportSettings.fromJson(_decode(resp));
  }

  Future<List<RadioStation>> searchRadioStations({
    String query = '',
    String scope = 'country',
    String countryCode = '',
    int limit = 40,
    int offset = 0,
  }) async {
    final params = <String, String>{
      'scope': scope,
      'limit': '$limit',
      'offset': '$offset',
    };
    if (query.trim().isNotEmpty) params['q'] = query.trim();
    if (countryCode.trim().isNotEmpty) params['country'] = countryCode.trim().toUpperCase();
    final resp = await http.get(_uri('/api/radio/search', params), headers: _headers);
    final data = _decode(resp);
    return (data['stations'] as List<dynamic>? ?? const [])
        .map((e) => RadioStation.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<RadioCountry>> listRadioCountries() async {
    final resp = await http.get(_uri('/api/radio/countries'), headers: _headers);
    final data = _decode(resp);
    return (data['countries'] as List<dynamic>? ?? const [])
        .map((e) => RadioCountry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<RadioStation>> listRadioFavorites() async {
    final resp = await http.get(_uri('/api/radio/favorites'), headers: _headers);
    final data = _decode(resp);
    return (data['stations'] as List<dynamic>? ?? const [])
        .map((e) => RadioStation.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<RadioStation> addRadioFavorite(RadioStation station) async {
    final resp = await http.put(
      _uri('/api/radio/favorites/${Uri.encodeComponent(station.stationUuid)}'),
      headers: _headers,
      body: jsonEncode(station.toJson()),
    );
    final data = _decode(resp);
    return RadioStation.fromJson(data['station'] as Map<String, dynamic>);
  }

  Future<void> removeRadioFavorite(String stationUuid) async {
    final resp = await http.delete(
      _uri('/api/radio/favorites/${Uri.encodeComponent(stationUuid)}'),
      headers: _headers,
    );
    _decode(resp);
  }

  Future<PlayerState> playRadioStation(
    RadioStation station, {
    List<RadioStation>? queueStations,
  }) async {
    final resp = await http.post(
      _uri('/api/radio/play'),
      headers: _headers,
      body: jsonEncode({
        'station': station.toJson(),
        if (queueStations != null && queueStations.isNotEmpty)
          'queue_stations': queueStations.map((s) => s.toJson()).toList(),
      }),
    );
    return PlayerState.fromJson(_decode(resp));
  }

  Future<PlayerState> _playerAction(String path, [Map<String, dynamic>? body]) async {
    final resp = await http.post(
      _uri(path),
      headers: _headers,
      body: body != null ? jsonEncode(body) : null,
    );
    return PlayerState.fromJson(_decode(resp));
  }

  Future<SyncStateSnapshot> getSyncPeers() async {
    final resp = await http.get(_uri('/api/sync/peers'), headers: _headers);
    return SyncStateSnapshot.fromJson(_decode(resp));
  }

  Future<void> deleteSyncPeer(String peerId) async {
    final resp = await http.delete(
      _uri('/api/sync/peers/${Uri.encodeComponent(peerId)}'),
      headers: _headers,
    );
    _decode(resp);
  }

  Future<SyncJobState> startPullSync({
    required String targetBaseUrl,
    required String targetToken,
    required String peerId,
    required String sourceUrl,
    required String sourceToken,
    required String sourceName,
    SyncOptions options = const SyncOptions(),
  }) async {
    final cleanTarget = targetBaseUrl.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanTarget/api/sync/pull');
    final resp = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        if (targetToken.isNotEmpty) 'Authorization': 'Bearer $targetToken',
      },
      body: jsonEncode({
        'peer_id': peerId,
        'source_url': sourceUrl.replaceAll(RegExp(r'/+$'), ''),
        'source_token': sourceToken,
        'source_name': sourceName,
        'include_playlists': options.includePlaylists,
        'include_stars': options.includeStars,
        'include_hidden': options.includeHidden,
        'include_radio': options.includeRadio,
        'include_analysis': options.includeAnalysis,
        'deletion_mode': options.deletionMode.value,
      }),
    );
    return SyncJobState.fromJson(_decode(resp));
  }

  Future<void> cancelSync() async {
    final resp = await http.post(_uri('/api/sync/cancel'), headers: _headers);
    _decode(resp);
  }

  Future<MultiRoomSnapshot> setMultiRoom(
    List<String> peerIds,
    bool enabled, {
    String? peerName,
    String? peerUrl,
    String? peerToken,
  }) async {
    final resp = await http.post(
      _uri('/api/sync/multiroom'),
      headers: _headers,
      body: jsonEncode({
        'peer_ids': peerIds,
        'enabled': enabled,
        if (peerName != null && peerName.isNotEmpty) 'peer_name': peerName,
        if (peerUrl != null && peerUrl.isNotEmpty) 'peer_url': peerUrl,
        if (peerToken != null && peerToken.isNotEmpty) 'peer_token': peerToken,
      }),
    );
    return MultiRoomSnapshot.fromJson(_decode(resp));
  }

  Future<TransferPlaybackResult> transferPlayback({
    required List<String> trackSha256s,
    required int startIndex,
    required int positionMs,
    required bool resume,
    bool? shuffle,
    String? repeat,
    bool? gapless,
    bool? optimize,
    String? eqPreset,
    Map<String, dynamic>? eqBands,
  }) async {
    final resp = await http.post(
      _uri('/api/player/transfer'),
      headers: _headers,
      body: jsonEncode({
        'track_sha256s': trackSha256s,
        'start_index': startIndex,
        'position_ms': positionMs,
        'resume': resume,
        if (shuffle != null) 'shuffle': shuffle,
        if (repeat != null) 'repeat': repeat,
        if (gapless != null) 'gapless': gapless,
        if (optimize != null) 'optimize': optimize,
        if (eqPreset != null) 'eq_preset': eqPreset,
        if (eqBands != null) 'eq_bands': eqBands,
      }),
    );
    return TransferPlaybackResult.fromJson(_decode(resp));
  }

  Map<String, dynamic> _decode(http.Response resp) =>
      _decodeRaw(resp.statusCode, resp.body);

  Map<String, dynamic> _decodeRaw(int statusCode, String body) {
    final decoded = body.isNotEmpty ? jsonDecode(body) : <String, dynamic>{};
    if (statusCode >= 400) {
      final msg = decoded is Map<String, dynamic> ? (decoded['error']?.toString() ?? body) : body;
      throw ApiException(statusCode, msg);
    }
    return decoded as Map<String, dynamic>;
  }
}
