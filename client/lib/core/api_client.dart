import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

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

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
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

  Future<String> computeFileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  Future<Track> uploadFile(File file, {void Function(double progress)? onProgress}) async {
    final totalBytes = await file.length();
    final req = http.StreamedRequest('POST', _uri('/api/tracks/upload'));
    if (token != null && token!.isNotEmpty) {
      req.headers['Authorization'] = 'Bearer $token';
    }
    req.headers['X-Filename'] = p.basename(file.path);
    req.contentLength = totalBytes;

    var sent = 0;
    file.openRead().listen(
      (chunk) {
        sent += chunk.length;
        req.sink.add(chunk);
        if (totalBytes > 0 && onProgress != null) {
          onProgress((sent / totalBytes).clamp(0.0, 1.0));
        }
      },
      onDone: () => req.sink.close(),
      onError: (e) => req.sink.addError(e),
    );

    final streamedResp = await req.send();
    final resp = await http.Response.fromStream(streamedResp);
    final data = _decode(resp);
    return Track.fromJson(data['track'] as Map<String, dynamic>);
  }

  /// Streams a stored track 1:1 from `/api/tracks/{sha256}/download` into a temporary
  /// `.part` file, verifies SHA-256 incrementally, and atomically renames to [destinationFile].
  Future<String> downloadTrack(
    String sha256Hex,
    File destinationFile, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final expectedSha = sha256Hex.trim().toLowerCase();
    final client = http.Client();
    final partFile = File('${destinationFile.path}.part');
    IOSink? sink;
    var sinkClosed = false;

    try {
      if (isCancelled?.call() == true) {
        throw const DownloadCancelledException();
      }
      final req = http.Request('GET', _uri('/api/tracks/$expectedSha/download'));
      req.headers.addAll(authHeaders);

      final streamedResp = await client.send(req);
      if (streamedResp.statusCode >= 400) {
        final bodyText = await streamedResp.stream.bytesToString();
        var msg = bodyText;
        if (bodyText.isNotEmpty) {
          try {
            final decoded = jsonDecode(bodyText);
            if (decoded is Map<String, dynamic> && decoded['error'] != null) {
              msg = decoded['error'].toString();
            }
          } catch (_) {}
        }
        throw ApiException(streamedResp.statusCode, msg);
      }

      await destinationFile.parent.create(recursive: true);
      sink = partFile.openWrite();

      final digestSink = _DigestSink();
      final hashSink = sha256.startChunkedConversion(digestSink);
      final totalBytes = streamedResp.contentLength ?? 0;
      var receivedBytes = 0;

      await for (final chunk in streamedResp.stream) {
        if (isCancelled?.call() == true) {
          hashSink.close();
          throw const DownloadCancelledException();
        }
        sink.add(chunk);
        hashSink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0 && onProgress != null) {
          onProgress((receivedBytes / totalBytes).clamp(0.0, 1.0));
        }
      }

      hashSink.close();
      await sink.flush();
      await sink.close();
      sinkClosed = true;

      if (isCancelled?.call() == true) {
        throw const DownloadCancelledException();
      }

      final actualSha = digestSink.value?.toString().toLowerCase() ?? '';
      if (actualSha.isEmpty || actualSha != expectedSha) {
        throw StateError(
          'Downloaded file SHA-256 mismatch (expected $expectedSha, got $actualSha)',
        );
      }

      if (await destinationFile.exists()) {
        await destinationFile.delete();
      }
      await partFile.rename(destinationFile.path);
      return actualSha;
    } catch (_) {
      if (sink != null && !sinkClosed) {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      rethrow;
    } finally {
      client.close();
    }
  }

  Future<List<Track>> listTracks({
    String sort = 'uploaded_at',
    String order = 'desc',
    String? uploadedBy,
    int? limit,
    int? offset,
  }) async {
    final q = <String, String>{'sort': sort, 'order': order};
    if (uploadedBy != null && uploadedBy.isNotEmpty) q['uploaded_by'] = uploadedBy;
    if (limit != null) q['limit'] = '$limit';
    if (offset != null) q['offset'] = '$offset';
    final resp = await http.get(_uri('/api/tracks', q), headers: _headers);
    final data = _decode(resp);
    return (data['tracks'] as List<dynamic>? ?? const [])
        .map((e) => Track.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<Track>> listAllTracks({
    String sort = 'title',
    String order = 'asc',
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

  Future<PlayerState> setMode({bool? shuffle, String? repeat, bool? gapless}) async =>
      _playerAction('/api/player/mode', {
        if (shuffle != null) 'shuffle': shuffle,
        if (repeat != null) 'repeat': repeat,
        if (gapless != null) 'gapless': gapless,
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

  Future<void> setTrackStar(String sha256, bool starred) async {
    final resp = await http.put(
      _uri('/api/stars/$sha256'),
      headers: _headers,
      body: jsonEncode({'starred': starred}),
    );
    _decode(resp);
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

  Map<String, dynamic> _decode(http.Response resp) {
    final decoded = resp.body.isNotEmpty ? jsonDecode(resp.body) : <String, dynamic>{};
    if (resp.statusCode >= 400) {
      final msg = decoded is Map<String, dynamic> ? (decoded['error']?.toString() ?? resp.body) : resp.body;
      throw ApiException(resp.statusCode, msg);
    }
    return decoded as Map<String, dynamic>;
  }
}
