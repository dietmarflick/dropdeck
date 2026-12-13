class Track {
  final String sha256;
  final String ext;
  final String originalFilename;
  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final int trackNumber;
  final int durationMs;
  final int fileSize;
  final String uploadedBy;
  final List<String> uploaders;

  const Track({
    required this.sha256,
    required this.ext,
    required this.originalFilename,
    required this.title,
    required this.artist,
    required this.album,
    this.albumArtist = '',
    required this.trackNumber,
    required this.durationMs,
    required this.fileSize,
    required this.uploadedBy,
    required this.uploaders,
  });

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      sha256: json['sha256'] as String? ?? '',
      ext: json['ext'] as String? ?? '',
      originalFilename: json['original_filename'] as String? ?? '',
      title: json['title'] as String? ?? 'Unknown Track',
      artist: json['artist'] as String? ?? 'Unknown Artist',
      album: json['album'] as String? ?? 'Unknown Album',
      albumArtist: json['album_artist'] as String? ?? '',
      trackNumber: (json['track_number'] as num?)?.toInt() ?? 0,
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
      uploadedBy: json['uploaded_by'] as String? ?? '',
      uploaders: (json['uploaders'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

class ArtistSummary {
  final String artist;
  final int trackCount;
  final int albumCount;

  const ArtistSummary({
    required this.artist,
    required this.trackCount,
    required this.albumCount,
  });

  factory ArtistSummary.fromJson(Map<String, dynamic> json) {
    return ArtistSummary(
      artist: json['artist'] as String? ?? 'Unknown Artist',
      trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
      albumCount: (json['album_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class AlbumSummary {
  final String album;
  final String artist;
  final int trackCount;
  final List<Track> tracks;

  const AlbumSummary({
    required this.album,
    required this.artist,
    required this.trackCount,
    required this.tracks,
  });

  factory AlbumSummary.fromJson(Map<String, dynamic> json) {
    return AlbumSummary(
      album: json['album'] as String? ?? 'Unknown Album',
      artist: json['artist'] as String? ?? 'Unknown Artist',
      trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
      tracks: (json['tracks'] as List<dynamic>? ?? const [])
          .map((e) => Track.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class PlaylistSummary {
  final String id;
  final String username;
  final String name;
  final int trackCount;

  const PlaylistSummary({
    required this.id,
    required this.username,
    required this.name,
    required this.trackCount,
  });

  factory PlaylistSummary.fromJson(Map<String, dynamic> json) {
    return PlaylistSummary(
      id: json['id'] as String? ?? '',
      username: json['username'] as String? ?? '',
      name: json['name'] as String? ?? '',
      trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class PlaylistDetail {
  final String id;
  final String username;
  final String name;
  final List<String> trackSha256s;
  final List<Track> tracks;

  const PlaylistDetail({
    required this.id,
    required this.username,
    required this.name,
    required this.trackSha256s,
    required this.tracks,
  });

  factory PlaylistDetail.fromJson(Map<String, dynamic> json) {
    return PlaylistDetail(
      id: json['id'] as String? ?? '',
      username: json['username'] as String? ?? '',
      name: json['name'] as String? ?? '',
      trackSha256s: (json['track_sha256s'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      tracks: (json['tracks'] as List<dynamic>? ?? const [])
          .map((e) => Track.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class SearchResult {
  final List<Track> tracks;
  final List<ArtistSummary> artists;
  final List<AlbumSummary> albums;
  final List<PlaylistSummary> playlists;

  const SearchResult({
    required this.tracks,
    required this.artists,
    required this.albums,
    required this.playlists,
  });

  factory SearchResult.fromJson(Map<String, dynamic> json) {
    return SearchResult(
      tracks: (json['tracks'] as List<dynamic>? ?? const [])
          .map((e) => Track.fromJson(e as Map<String, dynamic>))
          .toList(),
      artists: (json['artists'] as List<dynamic>? ?? const [])
          .map((e) => ArtistSummary.fromJson(e as Map<String, dynamic>))
          .toList(),
      albums: (json['albums'] as List<dynamic>? ?? const [])
          .map((e) => AlbumSummary.fromJson(e as Map<String, dynamic>))
          .toList(),
      playlists: (json['playlists'] as List<dynamic>? ?? const [])
          .map((e) => PlaylistSummary.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

enum PlaybackTarget { local, remote }

enum SyncStatus { pending, hashing, checking, uploading, synced, error }

class LocalTrack {
  final String filePath;
  final String filename;
  final String ext;
  final int fileSize;
  final String? tagTitle;
  final String? tagArtist;
  final String? tagAlbum;
  final String? tagAlbumArtist;
  final int trackNumber;
  final int durationMs;

  const LocalTrack({
    required this.filePath,
    required this.filename,
    required this.ext,
    required this.fileSize,
    this.tagTitle,
    this.tagArtist,
    this.tagAlbum,
    this.tagAlbumArtist,
    this.trackNumber = 0,
    this.durationMs = 0,
  });

  bool get hasMetadata =>
      (tagTitle != null && tagTitle!.trim().isNotEmpty) ||
      (tagArtist != null && tagArtist!.trim().isNotEmpty) ||
      (tagAlbum != null && tagAlbum!.trim().isNotEmpty);

  /// Uses embedded title tag when available; otherwise displays the filename
  /// (e.g., for MP3 files with no metadata).
  String get title =>
      (tagTitle != null && tagTitle!.trim().isNotEmpty) ? tagTitle!.trim() : filename;

  String get artist =>
      (tagArtist != null && tagArtist!.trim().isNotEmpty) ? tagArtist!.trim() : 'Unknown Artist';

  String get album =>
      (tagAlbum != null && tagAlbum!.trim().isNotEmpty) ? tagAlbum!.trim() : 'Unknown Album';

  String get albumArtist =>
      (tagAlbumArtist != null && tagAlbumArtist!.trim().isNotEmpty) ? tagAlbumArtist!.trim() : '';

  Track toTrack({String sha256 = '', String uploadedBy = ''}) {
    return Track(
      sha256: sha256.isNotEmpty ? sha256 : filePath,
      ext: ext,
      originalFilename: filename,
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
      trackNumber: trackNumber,
      durationMs: durationMs,
      fileSize: fileSize,
      uploadedBy: uploadedBy,
      uploaders: uploadedBy.isNotEmpty ? [uploadedBy] : const [],
    );
  }
}

class LocalAlbumSummary {
  final String album;
  final String artist;
  final List<LocalTrack> tracks;

  const LocalAlbumSummary({
    required this.album,
    required this.artist,
    required this.tracks,
  });

  int get trackCount => tracks.length;
}

class LocalSyncItem {
  final LocalTrack localTrack;
  final SyncStatus status;
  final double progress;
  final String? sha256;
  final Track? remoteTrack;
  final String? error;

  const LocalSyncItem({
    required this.localTrack,
    this.status = SyncStatus.pending,
    this.progress = 0,
    this.sha256,
    this.remoteTrack,
    this.error,
  });

  bool get isSynced => status == SyncStatus.synced && remoteTrack != null;

  LocalSyncItem copyWith({
    SyncStatus? status,
    double? progress,
    String? sha256,
    Track? remoteTrack,
    String? error,
  }) {
    return LocalSyncItem(
      localTrack: localTrack,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      sha256: sha256 ?? this.sha256,
      remoteTrack: remoteTrack ?? this.remoteTrack,
      error: error,
    );
  }
}

class PlayerState {
  final String status; // stopped | playing | paused
  final Track? currentTrack;
  final int positionMs;
  final int durationMs;
  final double volume;
  final bool shuffle;
  final String repeat; // off | one | all
  final bool gapless;
  final int queueIndex;
  final List<Track> queue;

  const PlayerState({
    this.status = 'stopped',
    this.currentTrack,
    this.positionMs = 0,
    this.durationMs = 0,
    this.volume = 0.85,
    this.shuffle = false,
    this.repeat = 'off',
    this.gapless = false,
    this.queueIndex = -1,
    this.queue = const [],
  });

  bool get isPlaying => status == 'playing';
  bool get isPaused => status == 'paused';

  PlayerState copyWith({
    String? status,
    Track? currentTrack,
    bool clearCurrentTrack = false,
    int? positionMs,
    int? durationMs,
    double? volume,
    bool? shuffle,
    String? repeat,
    bool? gapless,
    int? queueIndex,
    List<Track>? queue,
  }) {
    return PlayerState(
      status: status ?? this.status,
      currentTrack: clearCurrentTrack ? null : (currentTrack ?? this.currentTrack),
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      volume: volume ?? this.volume,
      shuffle: shuffle ?? this.shuffle,
      repeat: repeat ?? this.repeat,
      gapless: gapless ?? this.gapless,
      queueIndex: queueIndex ?? this.queueIndex,
      queue: queue ?? this.queue,
    );
  }

  factory PlayerState.fromJson(Map<String, dynamic> json) {
    return PlayerState(
      status: json['status'] as String? ?? 'stopped',
      currentTrack: json['current_track'] != null
          ? Track.fromJson(json['current_track'] as Map<String, dynamic>)
          : null,
      positionMs: (json['position_ms'] as num?)?.toInt() ?? 0,
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      volume: (json['volume'] as num?)?.toDouble() ?? 0.85,
      shuffle: json['shuffle'] as bool? ?? false,
      repeat: json['repeat'] as String? ?? 'off',
      gapless: json['gapless'] as bool? ?? false,
      queueIndex: (json['queue_index'] as num?)?.toInt() ?? -1,
      queue: (json['queue'] as List<dynamic>? ?? const [])
          .map((e) => Track.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

String formatDurationMs(int ms) {
  if (ms <= 0) return '0:00';
  final totalSeconds = ms ~/ 1000;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}
