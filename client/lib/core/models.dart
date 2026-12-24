class Track {
  final String sha256;
  final String ext;
  final String originalFilename;
  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final String comment;
  final int trackNumber;
  final int durationMs;
  final int fileSize;
  final String uploadedBy;
  final List<String> uploaders;
  final DateTime? uploadedAt;
  final DateTime? lastPlayedAt;
  final int playCount;

  const Track({
    required this.sha256,
    required this.ext,
    required this.originalFilename,
    required this.title,
    required this.artist,
    required this.album,
    this.albumArtist = '',
    this.comment = '',
    required this.trackNumber,
    required this.durationMs,
    required this.fileSize,
    required this.uploadedBy,
    required this.uploaders,
    this.uploadedAt,
    this.lastPlayedAt,
    this.playCount = 0,
  });

  bool get isCdTrack => sha256.startsWith('cd:');
  bool get isRadioTrack => sha256.startsWith('radio:');

  String? get cdDiscId {
    if (!isCdTrack) return null;
    final rest = sha256.substring(3);
    final sep = rest.indexOf(':');
    if (sep <= 0) return null;
    return rest.substring(0, sep);
  }

  String? get radioStationUuid {
    if (!isRadioTrack) return null;
    final uuid = sha256.substring(6).trim();
    return uuid.isEmpty ? null : uuid;
  }

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      sha256: json['sha256'] as String? ?? '',
      ext: json['ext'] as String? ?? '',
      originalFilename: json['original_filename'] as String? ?? '',
      title: json['title'] as String? ?? 'Unknown Track',
      artist: json['artist'] as String? ?? 'Unknown Artist',
      album: json['album'] as String? ?? 'Unknown Album',
      albumArtist: json['album_artist'] as String? ?? '',
      comment: json['comment'] as String? ?? '',
      trackNumber: (json['track_number'] as num?)?.toInt() ?? 0,
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
      uploadedBy: json['uploaded_by'] as String? ?? '',
      uploaders: (json['uploaders'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      uploadedAt: json['uploaded_at'] is String
          ? DateTime.tryParse(json['uploaded_at'] as String)
          : null,
      lastPlayedAt: json['last_played_at'] is String
          ? DateTime.tryParse(json['last_played_at'] as String)
          : null,
      playCount: (json['play_count'] as num?)?.toInt() ?? 0,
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

const Set<String> kSupportedAudioExtensions = {
  '.mp3',
  '.flac',
  '.ogg',
  '.opus',
  '.m4a',
};

bool isSupportedAudioExt(String ext) =>
    kSupportedAudioExtensions.contains(ext.trim().toLowerCase());

enum PlaybackTarget { local, remote }

enum LibraryFilter { off, myMusic }

enum TrackPresence { localOnly, remoteOnly, localAndRemote }

enum SyncStatus { pending, hashing, checking, uploading, synced, error }

enum DownloadStatus { pending, downloading, completed, error, cancelled }

class DownloadItem {
  final Track track;
  final DownloadStatus status;
  final double progress;
  final String? savedPath;
  final String? error;

  const DownloadItem({
    required this.track,
    this.status = DownloadStatus.pending,
    this.progress = 0,
    this.savedPath,
    this.error,
  });

  bool get isActive =>
      status == DownloadStatus.pending || status == DownloadStatus.downloading;
  bool get isCompleted => status == DownloadStatus.completed;

  DownloadItem copyWith({
    DownloadStatus? status,
    double? progress,
    String? savedPath,
    String? error,
  }) {
    return DownloadItem(
      track: track,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      savedPath: savedPath ?? this.savedPath,
      error: error,
    );
  }
}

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

class LocalMetadataOverride {
  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;

  const LocalMetadataOverride({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
  });

  LocalMetadataOverride merge({
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
  }) {
    return LocalMetadataOverride(
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      albumArtist: albumArtist ?? this.albumArtist,
    );
  }

  factory LocalMetadataOverride.fromJson(Map<String, dynamic> json) {
    return LocalMetadataOverride(
      title: json['title'] as String?,
      artist: json['artist'] as String?,
      album: json['album'] as String?,
      albumArtist: json['album_artist'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        if (title != null) 'title': title,
        if (artist != null) 'artist': artist,
        if (album != null) 'album': album,
        if (albumArtist != null) 'album_artist': albumArtist,
      };
}

class LibraryTrack {
  final LocalTrack? localTrack;
  final Track? remoteTrack;
  final LocalMetadataOverride? override;

  const LibraryTrack({
    this.localTrack,
    this.remoteTrack,
    this.override,
  }) : assert(localTrack != null || remoteTrack != null);

  TrackPresence get presence {
    if (localTrack != null && remoteTrack != null) {
      return TrackPresence.localAndRemote;
    }
    if (localTrack != null) {
      return TrackPresence.localOnly;
    }
    return TrackPresence.remoteOnly;
  }

  bool get isLocal => localTrack != null;
  bool get isRemote => remoteTrack != null;

  String get id => remoteTrack?.sha256 ?? localTrack!.filePath;

  // Precedence: local override > remoteTrack (server edits win over stale local tags) > localTrack
  String get title {
    final ov = override?.title?.trim() ?? '';
    if (ov.isNotEmpty) return ov;
    if (remoteTrack != null && remoteTrack!.title.trim().isNotEmpty) {
      return remoteTrack!.title;
    }
    return localTrack!.title;
  }

  String get artist {
    final ov = override?.artist;
    if (ov != null) return ov.trim().isEmpty ? 'Unknown Artist' : ov.trim();
    if (remoteTrack != null && remoteTrack!.artist.trim().isNotEmpty) {
      return remoteTrack!.artist;
    }
    return localTrack!.artist;
  }

  String get album {
    final ov = override?.album;
    if (ov != null) return ov.trim().isEmpty ? 'Unknown Album' : ov.trim();
    if (remoteTrack != null && remoteTrack!.album.trim().isNotEmpty) {
      return remoteTrack!.album;
    }
    return localTrack!.album;
  }

  String get albumArtist {
    final ov = override?.albumArtist;
    if (ov != null) return ov.trim();
    if (remoteTrack != null) return remoteTrack!.albumArtist;
    return localTrack?.albumArtist ?? '';
  }

  int get trackNumber =>
      (localTrack != null && localTrack!.trackNumber > 0)
          ? localTrack!.trackNumber
          : (remoteTrack?.trackNumber ?? 0);

  int get durationMs =>
      (remoteTrack != null && remoteTrack!.durationMs > 0)
          ? remoteTrack!.durationMs
          : (localTrack?.durationMs ?? 0);

  int get fileSize => localTrack?.fileSize ?? remoteTrack!.fileSize;
  String get ext => localTrack?.ext ?? remoteTrack!.ext;
  String get filename => localTrack?.filename ?? remoteTrack!.originalFilename;
  String get comment => remoteTrack?.comment ?? '';
  String get uploadedBy => remoteTrack?.uploadedBy ?? '';
  List<String> get uploaders => remoteTrack?.uploaders ?? const [];
  bool get hasMetadata =>
      remoteTrack != null || (localTrack?.hasMetadata ?? false);

  Track toDisplayTrack() => remoteTrack ?? localTrack!.toTrack();
}

class LibraryAlbumSummary {
  final String album;
  final String artist;
  final List<LibraryTrack> tracks;

  const LibraryAlbumSummary({
    required this.album,
    required this.artist,
    required this.tracks,
  });

  int get trackCount => tracks.length;
}

class CachedFileHash {
  final int size;
  final int modifiedMs;
  final String sha256;

  const CachedFileHash({
    required this.size,
    required this.modifiedMs,
    required this.sha256,
  });

  factory CachedFileHash.fromJson(Map<String, dynamic> json) {
    return CachedFileHash(
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedMs: (json['modified_ms'] as num?)?.toInt() ?? 0,
      sha256: (json['sha256'] as String? ?? '').toLowerCase(),
    );
  }

  Map<String, dynamic> toJson() => {
        'size': size,
        'modified_ms': modifiedMs,
        'sha256': sha256,
      };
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

class EQBands {
  final double lowDb;
  final double mudDb;
  final double presenceDb;
  final double highDb;

  const EQBands({
    this.lowDb = 0.0,
    this.mudDb = 0.0,
    this.presenceDb = 0.0,
    this.highDb = 0.0,
  });

  EQBands copyWith({
    double? lowDb,
    double? mudDb,
    double? presenceDb,
    double? highDb,
  }) {
    return EQBands(
      lowDb: lowDb ?? this.lowDb,
      mudDb: mudDb ?? this.mudDb,
      presenceDb: presenceDb ?? this.presenceDb,
      highDb: highDb ?? this.highDb,
    );
  }

  Map<String, dynamic> toJson() => {
        'low_db': lowDb,
        'mud_db': mudDb,
        'presence_db': presenceDb,
        'high_db': highDb,
      };

  factory EQBands.fromJson(Map<String, dynamic> json) {
    return EQBands(
      lowDb: (json['low_db'] as num?)?.toDouble() ?? 0.0,
      mudDb: (json['mud_db'] as num?)?.toDouble() ?? 0.0,
      presenceDb: (json['presence_db'] as num?)?.toDouble() ?? 0.0,
      highDb: (json['high_db'] as num?)?.toDouble() ?? 0.0,
    );
  }

  /// Default slider values mirroring the backend presets.
  static EQBands forPreset(String preset, {EQBands? custom}) {
    switch (preset) {
      case 'rock':
        return const EQBands(lowDb: 3.5, mudDb: -1.5, presenceDb: 2.0, highDb: 3.0);
      case 'bass':
        return const EQBands(lowDb: 5.0, mudDb: -1.0, presenceDb: 0.5, highDb: 1.5);
      case 'vocal':
        return const EQBands(lowDb: 1.0, mudDb: -1.5, presenceDb: 3.0, highDb: 2.0);
      case 'jazz':
        return const EQBands(lowDb: 2.5, mudDb: -0.8, presenceDb: 1.0, highDb: 3.0);
      case 'flat':
        return const EQBands();
      case 'custom':
        return custom ?? const EQBands();
      default: // auto
        return const EQBands(lowDb: 3.5, mudDb: -1.0, presenceDb: 0.8, highDb: 3.0);
    }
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
  final bool optimize;
  final String eqPreset;
  final EQBands eqBands;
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
    this.optimize = false,
    this.eqPreset = 'auto',
    this.eqBands = const EQBands(),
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
    bool? optimize,
    String? eqPreset,
    EQBands? eqBands,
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
      optimize: optimize ?? this.optimize,
      eqPreset: eqPreset ?? this.eqPreset,
      eqBands: eqBands ?? this.eqBands,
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
      optimize: json['optimize'] as bool? ?? false,
      eqPreset: json['eq_preset'] as String? ?? 'auto',
      eqBands: json['eq_bands'] is Map<String, dynamic>
          ? EQBands.fromJson(json['eq_bands'] as Map<String, dynamic>)
          : const EQBands(),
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

class LibraryStats {
  final int totalTracks;
  final int analyzedTracks;
  final int analysisVersion;
  final String version;
  final String audioMode;

  const LibraryStats({
    this.totalTracks = 0,
    this.analyzedTracks = 0,
    this.analysisVersion = 0,
    this.version = '',
    this.audioMode = '',
  });

  double get progress =>
      totalTracks <= 0 ? 0.0 : (analyzedTracks / totalTracks).clamp(0.0, 1.0);

  int get percent => (progress * 100).round();

  factory LibraryStats.fromJson(Map<String, dynamic> json) {
    return LibraryStats(
      totalTracks: (json['total_tracks'] as num?)?.toInt() ?? 0,
      analyzedTracks: (json['analyzed_tracks'] as num?)?.toInt() ?? 0,
      analysisVersion: (json['analysis_version'] as num?)?.toInt() ?? 0,
      version: json['version'] as String? ?? '',
      audioMode: json['audio_mode'] as String? ?? '',
    );
  }
}

String formatFileSize(int bytes) {
  if (bytes <= 0) return '0 B';
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

class CdReleaseOption {
  final String id;
  final String title;
  final String artist;
  final String date;
  final String country;

  const CdReleaseOption({
    this.id = '',
    this.title = '',
    this.artist = '',
    this.date = '',
    this.country = '',
  });

  factory CdReleaseOption.fromJson(Map<String, dynamic> json) {
    return CdReleaseOption(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      artist: json['artist'] as String? ?? '',
      date: json['date'] as String? ?? '',
      country: json['country'] as String? ?? '',
    );
  }
}

class CdTrack {
  final int number;
  final String title;
  final String artist;
  final int durationMs;
  final bool imported;
  final String importedSha256;

  const CdTrack({
    required this.number,
    required this.title,
    this.artist = '',
    this.durationMs = 0,
    this.imported = false,
    this.importedSha256 = '',
  });

  factory CdTrack.fromJson(Map<String, dynamic> json) {
    final numVal = (json['number'] as num?)?.toInt() ?? 0;
    return CdTrack(
      number: numVal,
      title: json['title'] as String? ?? 'Track $numVal',
      artist: json['artist'] as String? ?? '',
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      imported: json['imported'] as bool? ?? false,
      importedSha256: json['imported_sha256'] as String? ?? '',
    );
  }
}

class CdImportJob {
  final bool active;
  final String discId;
  final int totalTracks;
  final int completedTracks;
  final int currentTrack;
  final String currentTitle;
  final String phase;
  final double trackProgress;
  final double overallProgress;
  final String error;
  final List<String> importedSha256s;

  const CdImportJob({
    this.active = false,
    this.discId = '',
    this.totalTracks = 0,
    this.completedTracks = 0,
    this.currentTrack = 0,
    this.currentTitle = '',
    this.phase = '',
    this.trackProgress = 0,
    this.overallProgress = 0,
    this.error = '',
    this.importedSha256s = const [],
  });

  factory CdImportJob.fromJson(Map<String, dynamic> json) {
    return CdImportJob(
      active: json['active'] as bool? ?? false,
      discId: json['disc_id'] as String? ?? '',
      totalTracks: (json['total_tracks'] as num?)?.toInt() ?? 0,
      completedTracks: (json['completed_tracks'] as num?)?.toInt() ?? 0,
      currentTrack: (json['current_track'] as num?)?.toInt() ?? 0,
      currentTitle: json['current_title'] as String? ?? '',
      phase: json['phase'] as String? ?? '',
      trackProgress: (json['track_progress'] as num?)?.toDouble() ?? 0,
      overallProgress: (json['overall_progress'] as num?)?.toDouble() ?? 0,
      error: json['error'] as String? ?? '',
      importedSha256s: (json['imported_sha256s'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

class CdState {
  final bool driveAvailable;
  final String device;
  final bool discPresent;
  final String discId;
  final String status; // no_drive | empty | loading | ready | error
  final String metadataStatus; // idle | loading | found | not_found | error
  final String artist;
  final String album;
  final String year;
  final String selectedReleaseId;
  final bool hasCover;
  final List<CdReleaseOption> releases;
  final List<CdTrack> tracks;
  final bool ffmpegAvailable;
  final CdImportJob? importJob;
  final String error;

  const CdState({
    this.driveAvailable = false,
    this.device = '',
    this.discPresent = false,
    this.discId = '',
    this.status = 'no_drive',
    this.metadataStatus = 'idle',
    this.artist = '',
    this.album = '',
    this.year = '',
    this.selectedReleaseId = '',
    this.hasCover = false,
    this.releases = const [],
    this.tracks = const [],
    this.ffmpegAvailable = false,
    this.importJob,
    this.error = '',
  });

  factory CdState.fromJson(Map<String, dynamic> json) {
    return CdState(
      driveAvailable: json['drive_available'] as bool? ?? false,
      device: json['device'] as String? ?? '',
      discPresent: json['disc_present'] as bool? ?? false,
      discId: json['disc_id'] as String? ?? '',
      status: json['status'] as String? ?? 'no_drive',
      metadataStatus: json['metadata_status'] as String? ?? 'idle',
      artist: json['artist'] as String? ?? '',
      album: json['album'] as String? ?? '',
      year: json['year'] as String? ?? '',
      selectedReleaseId: json['selected_release_id'] as String? ?? '',
      hasCover: json['has_cover'] as bool? ?? false,
      releases: (json['releases'] as List<dynamic>? ?? const [])
          .map((e) => CdReleaseOption.fromJson(e as Map<String, dynamic>))
          .toList(),
      tracks: (json['tracks'] as List<dynamic>? ?? const [])
          .map((e) => CdTrack.fromJson(e as Map<String, dynamic>))
          .toList(),
      ffmpegAvailable: json['ffmpeg_available'] as bool? ?? false,
      importJob: json['import_job'] != null
          ? CdImportJob.fromJson(json['import_job'] as Map<String, dynamic>)
          : null,
      error: json['error'] as String? ?? '',
    );
  }
}

class CdImportSettings {
  final String format;
  final int bitrateKbps;
  final String tag;
  final String device;
  final bool ffmpegAvailable;

  const CdImportSettings({
    this.format = 'opus',
    this.bitrateKbps = 160,
    this.tag = 'CD-Import',
    this.device = 'auto',
    this.ffmpegAvailable = false,
  });

  CdImportSettings copyWith({
    String? format,
    int? bitrateKbps,
    String? tag,
    String? device,
    bool? ffmpegAvailable,
  }) {
    return CdImportSettings(
      format: format ?? this.format,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      tag: tag ?? this.tag,
      device: device ?? this.device,
      ffmpegAvailable: ffmpegAvailable ?? this.ffmpegAvailable,
    );
  }

  factory CdImportSettings.fromJson(Map<String, dynamic> json) {
    return CdImportSettings(
      format: json['format'] as String? ?? 'opus',
      bitrateKbps: (json['bitrate_kbps'] as num?)?.toInt() ?? 160,
      tag: json['tag'] as String? ?? 'CD-Import',
      device: json['device'] as String? ?? 'auto',
      ffmpegAvailable: json['ffmpeg_available'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'format': format,
        'bitrate_kbps': bitrateKbps,
        'tag': tag,
        'device': device,
      };
}

class TrackLyrics {
  final String sha256;
  final String syncedLyrics;
  final String plainLyrics;
  final bool instrumental;
  final String source;
  final String status; // found | instrumental | not_found | error

  const TrackLyrics({
    this.sha256 = '',
    this.syncedLyrics = '',
    this.plainLyrics = '',
    this.instrumental = false,
    this.source = 'lrclib',
    this.status = 'not_found',
  });

  bool get hasSynced => syncedLyrics.trim().isNotEmpty;
  bool get hasPlain => plainLyrics.trim().isNotEmpty;
  bool get hasAnyLyrics => hasSynced || hasPlain;

  factory TrackLyrics.fromJson(Map<String, dynamic> json) {
    return TrackLyrics(
      sha256: json['sha256'] as String? ?? '',
      syncedLyrics: json['synced_lyrics'] as String? ?? '',
      plainLyrics: json['plain_lyrics'] as String? ?? '',
      instrumental: json['instrumental'] as bool? ?? false,
      source: json['source'] as String? ?? 'lrclib',
      status: json['status'] as String? ?? 'not_found',
    );
  }
}

class RadioStation {
  final String stationUuid;
  final String name;
  final String streamUrl;
  final String homepage;
  final String favicon;
  final String country;
  final String countryCode;
  final String tags;
  final String codec;
  final int bitrate;
  final int votes;
  final int clickCount;

  const RadioStation({
    required this.stationUuid,
    required this.name,
    required this.streamUrl,
    this.homepage = '',
    this.favicon = '',
    this.country = '',
    this.countryCode = '',
    this.tags = '',
    this.codec = '',
    this.bitrate = 0,
    this.votes = 0,
    this.clickCount = 0,
  });

  String get subtitle {
    final parts = <String>[];
    if (country.trim().isNotEmpty) {
      parts.add(country.trim());
    } else if (countryCode.trim().isNotEmpty) {
      parts.add(countryCode.trim().toUpperCase());
    }
    final cleanCodec = codec.trim().toUpperCase();
    if (cleanCodec.isNotEmpty && bitrate > 0) {
      parts.add('$cleanCodec ${bitrate}kbps');
    } else if (cleanCodec.isNotEmpty) {
      parts.add(cleanCodec);
    } else if (bitrate > 0) {
      parts.add('${bitrate}kbps');
    }
    final cleanTags = tags
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .take(2)
        .join(', ');
    if (cleanTags.isNotEmpty) {
      parts.add(cleanTags);
    }
    return parts.isEmpty ? 'Internet Radio' : parts.join(' • ');
  }

  factory RadioStation.fromJson(Map<String, dynamic> json) {
    return RadioStation(
      stationUuid: json['station_uuid'] as String? ?? '',
      name: json['name'] as String? ?? 'Unknown Station',
      streamUrl: json['stream_url'] as String? ?? '',
      homepage: json['homepage'] as String? ?? '',
      favicon: json['favicon'] as String? ?? '',
      country: json['country'] as String? ?? '',
      countryCode: (json['country_code'] as String? ?? '').toUpperCase(),
      tags: json['tags'] as String? ?? '',
      codec: json['codec'] as String? ?? '',
      bitrate: (json['bitrate'] as num?)?.toInt() ?? 0,
      votes: (json['votes'] as num?)?.toInt() ?? 0,
      clickCount: (json['click_count'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'station_uuid': stationUuid,
        'name': name,
        'stream_url': streamUrl,
        'homepage': homepage,
        'favicon': favicon,
        'country': country,
        'country_code': countryCode,
        'tags': tags,
        'codec': codec,
        'bitrate': bitrate,
        'votes': votes,
        'click_count': clickCount,
      };
}

class RadioCountry {
  final String code;
  final String name;
  final int stationCount;

  const RadioCountry({
    required this.code,
    required this.name,
    required this.stationCount,
  });

  factory RadioCountry.fromJson(Map<String, dynamic> json) {
    return RadioCountry(
      code: (json['code'] as String? ?? '').toUpperCase(),
      name: json['name'] as String? ?? '',
      stationCount: (json['station_count'] as num?)?.toInt() ?? 0,
    );
  }
}

enum HiddenItemKind { track, album, artist }

class HiddenItem {
  final HiddenItemKind kind;
  final String key;
  final String label;
  final String subLabel;
  final String album;
  final String albumArtist;
  final String artist;
  final String sha256;
  final String localPath;
  final bool pendingSync;

  const HiddenItem({
    required this.kind,
    required this.key,
    this.label = '',
    this.subLabel = '',
    this.album = '',
    this.albumArtist = '',
    this.artist = '',
    this.sha256 = '',
    this.localPath = '',
    this.pendingSync = false,
  });

  bool get isLocalOnly => kind == HiddenItemKind.track && sha256.isEmpty && localPath.isNotEmpty;

  static String normalize(String value) => value.trim().toLowerCase();

  static String albumKey(String album, String albumArtist) =>
      '${normalize(album)}\u0000${normalize(albumArtist)}';

  static String artistKey(String artist) => normalize(artist);

  static HiddenItem forTrack({
    String sha256 = '',
    String localPath = '',
    required String label,
    String subLabel = '',
    bool pendingSync = false,
  }) {
    final normSha = normalize(sha256);
    final key = normSha.isNotEmpty ? normSha : localPath;
    return HiddenItem(
      kind: HiddenItemKind.track,
      key: key,
      label: label,
      subLabel: subLabel,
      sha256: normSha,
      localPath: localPath,
      pendingSync: pendingSync,
    );
  }

  static HiddenItem forAlbum({
    required String album,
    String albumArtist = '',
    String? label,
    String? subLabel,
    bool pendingSync = false,
  }) {
    final cleanAlbum = album.trim();
    final cleanAa = albumArtist.trim();
    return HiddenItem(
      kind: HiddenItemKind.album,
      key: albumKey(cleanAlbum, cleanAa),
      label: (label != null && label.trim().isNotEmpty) ? label.trim() : cleanAlbum,
      subLabel: (subLabel != null && subLabel.trim().isNotEmpty) ? subLabel.trim() : cleanAa,
      album: cleanAlbum,
      albumArtist: cleanAa,
      pendingSync: pendingSync,
    );
  }

  static HiddenItem forArtist({
    required String artist,
    bool pendingSync = false,
  }) {
    final cleanArtist = artist.trim();
    return HiddenItem(
      kind: HiddenItemKind.artist,
      key: artistKey(cleanArtist),
      label: cleanArtist,
      artist: cleanArtist,
      pendingSync: pendingSync,
    );
  }

  HiddenItem copyWith({
    String? sha256,
    String? key,
    String? localPath,
    String? label,
    String? subLabel,
    bool? pendingSync,
  }) {
    return HiddenItem(
      kind: kind,
      key: key ?? this.key,
      label: label ?? this.label,
      subLabel: subLabel ?? this.subLabel,
      album: album,
      albumArtist: albumArtist,
      artist: artist,
      sha256: sha256 ?? this.sha256,
      localPath: localPath ?? this.localPath,
      pendingSync: pendingSync ?? this.pendingSync,
    );
  }

  String get kindString => kind.name;

  factory HiddenItem.fromJson(Map<String, dynamic> json) {
    final kindStr = (json['kind'] as String? ?? 'track').toLowerCase();
    final kind = switch (kindStr) {
      'album' => HiddenItemKind.album,
      'artist' => HiddenItemKind.artist,
      _ => HiddenItemKind.track,
    };
    final sha = normalize(json['sha256'] as String? ?? '');
    final localPath = json['local_path'] as String? ?? '';
    final album = (json['album'] as String? ?? '').trim();
    final albumArtist = (json['album_artist'] as String? ?? '').trim();
    final artist = (json['artist'] as String? ?? '').trim();
    final rawKey = json['key'] as String? ?? '';
    final key = rawKey.isNotEmpty
        ? rawKey
        : switch (kind) {
            HiddenItemKind.track => sha.isNotEmpty ? sha : localPath,
            HiddenItemKind.album => albumKey(album, albumArtist),
            HiddenItemKind.artist => artistKey(artist),
          };
    return HiddenItem(
      kind: kind,
      key: key,
      label: json['label'] as String? ?? '',
      subLabel: json['sub_label'] as String? ?? '',
      album: album,
      albumArtist: albumArtist,
      artist: artist,
      sha256: sha,
      localPath: localPath,
      pendingSync: json['pending_sync'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson({bool includeLocalFields = true}) => {
        'kind': kindString,
        'key': key,
        if (label.isNotEmpty) 'label': label,
        if (subLabel.isNotEmpty) 'sub_label': subLabel,
        if (kind == HiddenItemKind.album) 'album': album,
        if (kind == HiddenItemKind.album && albumArtist.isNotEmpty)
          'album_artist': albumArtist,
        if (kind == HiddenItemKind.artist) 'artist': artist,
        if (kind == HiddenItemKind.track && sha256.isNotEmpty) 'sha256': sha256,
        if (includeLocalFields && localPath.isNotEmpty) 'local_path': localPath,
        if (includeLocalFields && pendingSync) 'pending_sync': true,
      };
}

enum SyncDeletionMode {
  hide('hide', 'Hide on target (soft delete)'),
  skip('skip', 'Skip only (keep visible on target)'),
  delete('delete', 'Hard delete on target (mirror)');

  final String value;
  final String label;
  const SyncDeletionMode(this.value, this.label);

  static SyncDeletionMode fromString(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'skip':
        return SyncDeletionMode.skip;
      case 'delete':
        return SyncDeletionMode.delete;
      default:
        return SyncDeletionMode.hide;
    }
  }
}

class SyncPeer {
  final String id;
  final String name;
  final String baseUrl;
  final DateTime? lastSyncedAt;
  final String lastStatus;
  final int syncedCount;
  final int totalCount;
  final String lastError;
  final bool multiRoomEnabled;
  final SyncDeletionMode deletionMode;

  const SyncPeer({
    required this.id,
    this.name = '',
    this.baseUrl = '',
    this.lastSyncedAt,
    this.lastStatus = 'idle',
    this.syncedCount = 0,
    this.totalCount = 0,
    this.lastError = '',
    this.multiRoomEnabled = false,
    this.deletionMode = SyncDeletionMode.hide,
  });

  bool get isCompleted => lastStatus == 'completed';
  bool get isSyncing => lastStatus == 'syncing';

  factory SyncPeer.fromJson(Map<String, dynamic> json) {
    final lastRaw = json['last_synced_at'] as String?;
    return SyncPeer(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      baseUrl: json['base_url'] as String? ?? '',
      lastSyncedAt: lastRaw != null && lastRaw.isNotEmpty
          ? DateTime.tryParse(lastRaw)
          : null,
      lastStatus: json['last_status'] as String? ?? 'idle',
      syncedCount: (json['synced_count'] as num?)?.toInt() ?? 0,
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      lastError: json['last_error'] as String? ?? '',
      multiRoomEnabled: json['multiroom_enabled'] as bool? ?? false,
      deletionMode: SyncDeletionMode.fromString(json['deletion_mode'] as String?),
    );
  }
}

class SyncJobState {
  final String status;
  final String peerId;
  final String peerName;
  final String peerUrl;
  final int totalTracks;
  final int syncedTracks;
  final int skippedTracks;
  final int hiddenTracks;
  final int deletedTracks;
  final int totalBytes;
  final int transferredBytes;
  final String currentTrack;
  final String error;

  const SyncJobState({
    this.status = 'idle',
    this.peerId = '',
    this.peerName = '',
    this.peerUrl = '',
    this.totalTracks = 0,
    this.syncedTracks = 0,
    this.skippedTracks = 0,
    this.hiddenTracks = 0,
    this.deletedTracks = 0,
    this.totalBytes = 0,
    this.transferredBytes = 0,
    this.currentTrack = '',
    this.error = '',
  });

  bool get isActive =>
      status == 'diffing' ||
      status == 'transferring' ||
      status == 'syncing_metadata';

  double get progress {
    if (totalBytes > 0) {
      return (transferredBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalTracks > 0) {
      return (syncedTracks / totalTracks).clamp(0.0, 1.0);
    }
    return 0.0;
  }

  factory SyncJobState.fromJson(Map<String, dynamic> json) {
    return SyncJobState(
      status: json['status'] as String? ?? 'idle',
      peerId: json['peer_id'] as String? ?? '',
      peerName: json['peer_name'] as String? ?? '',
      peerUrl: json['peer_url'] as String? ?? '',
      totalTracks: (json['total_tracks'] as num?)?.toInt() ?? 0,
      syncedTracks: (json['synced_tracks'] as num?)?.toInt() ?? 0,
      skippedTracks: (json['skipped_tracks'] as num?)?.toInt() ?? 0,
      hiddenTracks: (json['hidden_tracks'] as num?)?.toInt() ?? 0,
      deletedTracks: (json['deleted_tracks'] as num?)?.toInt() ?? 0,
      totalBytes: (json['total_bytes'] as num?)?.toInt() ?? 0,
      transferredBytes: (json['transferred_bytes'] as num?)?.toInt() ?? 0,
      currentTrack: json['current_track'] as String? ?? '',
      error: json['error'] as String? ?? '',
    );
  }
}

class SyncStateSnapshot {
  final SyncJobState job;
  final List<SyncPeer> peers;

  const SyncStateSnapshot({
    this.job = const SyncJobState(),
    this.peers = const [],
  });

  SyncPeer? peerByIdOrUrl(String id, String url) {
    final normUrl = url.trim().replaceAll(RegExp(r'/+$'), '').toLowerCase();
    for (final p in peers) {
      if (p.id == id) return p;
      final pUrl = p.baseUrl.trim().replaceAll(RegExp(r'/+$'), '').toLowerCase();
      if (normUrl.isNotEmpty && pUrl == normUrl) return p;
    }
    return null;
  }

  factory SyncStateSnapshot.fromJson(Map<String, dynamic> json) {
    return SyncStateSnapshot(
      job: json['job'] is Map<String, dynamic>
          ? SyncJobState.fromJson(json['job'] as Map<String, dynamic>)
          : const SyncJobState(),
      peers: (json['peers'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(SyncPeer.fromJson)
          .toList(),
    );
  }
}

class MultiRoomPeerState {
  final String peerId;
  final String name;
  final String baseUrl;
  final bool enabled;
  final int clockOffsetMs;
  final String lastError;
  final bool online;

  const MultiRoomPeerState({
    required this.peerId,
    this.name = '',
    this.baseUrl = '',
    this.enabled = false,
    this.clockOffsetMs = 0,
    this.lastError = '',
    this.online = false,
  });

  factory MultiRoomPeerState.fromJson(Map<String, dynamic> json) {
    return MultiRoomPeerState(
      peerId: json['peer_id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      baseUrl: json['base_url'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? false,
      clockOffsetMs: (json['clock_offset_ms'] as num?)?.toInt() ?? 0,
      lastError: json['last_error'] as String? ?? '',
      online: json['online'] as bool? ?? false,
    );
  }
}

class MultiRoomSnapshot {
  final bool enabled;
  final List<MultiRoomPeerState> peers;

  const MultiRoomSnapshot({
    this.enabled = false,
    this.peers = const [],
  });

  factory MultiRoomSnapshot.fromJson(Map<String, dynamic> json) {
    return MultiRoomSnapshot(
      enabled: json['enabled'] as bool? ?? false,
      peers: (json['peers'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MultiRoomPeerState.fromJson)
          .toList(),
    );
  }
}

class TransferPlaybackResult {
  final PlayerState state;
  final int matchedTracks;
  final int skippedTracks;

  const TransferPlaybackResult({
    required this.state,
    this.matchedTracks = 0,
    this.skippedTracks = 0,
  });

  factory TransferPlaybackResult.fromJson(Map<String, dynamic> json) {
    return TransferPlaybackResult(
      state: json['state'] is Map<String, dynamic>
          ? PlayerState.fromJson(json['state'] as Map<String, dynamic>)
          : const PlayerState(),
      matchedTracks: (json['matched_tracks'] as num?)?.toInt() ?? 0,
      skippedTracks: (json['skipped_tracks'] as num?)?.toInt() ?? 0,
    );
  }
}

class SyncOptions {
  final bool includePlaylists;
  final bool includeStars;
  final bool includeHidden;
  final bool includeRadio;
  final bool includeAnalysis;
  final SyncDeletionMode deletionMode;

  const SyncOptions({
    this.includePlaylists = true,
    this.includeStars = true,
    this.includeHidden = true,
    this.includeRadio = false,
    this.includeAnalysis = false,
    this.deletionMode = SyncDeletionMode.hide,
  });
}
