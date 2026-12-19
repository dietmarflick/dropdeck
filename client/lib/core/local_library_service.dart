import 'local_library_service_stub.dart'
    if (dart.library.io) 'local_library_service_io.dart';
import 'models.dart';

class LocalLibraryScanResult {
  final List<LocalTrack> tracks;
  final List<String> scannedDirectories;
  final bool permissionDenied;

  const LocalLibraryScanResult({
    this.tracks = const [],
    this.scannedDirectories = const [],
    this.permissionDenied = false,
  });
}

/// Discovers local audio files across standard platform music directories and
/// user-configured custom folders, extracting metadata in a background isolate.
class LocalLibraryService {
  static const supportedExtensions = kSupportedAudioExtensions;

  String _cachedDefaultDownloadDir = '';

  /// Returns default music directories for the current operating system.
  List<String> defaultMusicDirectories() => defaultMusicDirectoriesImpl();

  /// Synchronous best-effort default download folder (returns cached Android path
  /// after [resolveDefaultDownloadDirectory] has completed, or desktop `<Music>/DropDeck`).
  String defaultDownloadDirectorySync() =>
      defaultDownloadDirectorySyncImpl(_cachedDefaultDownloadDir);

  /// Resolves the Play-Store-compliant default download directory:
  /// - Android: app-specific external Music directory (`.../files/Music/DropDeck`),
  ///   falling back to `<ApplicationDocuments>/Music/DropDeck`.
  /// - Desktop: `<Music>/DropDeck`.
  Future<String> resolveDefaultDownloadDirectory() async {
    _cachedDefaultDownloadDir =
        await resolveDefaultDownloadDirectoryImpl(_cachedDefaultDownloadDir);
    return _cachedDefaultDownloadDir;
  }

  /// Requests audio/storage permission on Android. Returns true on desktop or when granted.
  Future<bool> ensureAudioPermission() => ensureAudioPermissionImpl();

  /// Requests legacy storage write permission (used for Android <=10).
  /// Never requests `MANAGE_EXTERNAL_STORAGE` so the app stays Play Store compliant.
  Future<bool> ensureLegacyWritePermission() => ensureLegacyWritePermissionImpl();

  /// Scans default + custom folders for local audio files.
  /// Set [includeDefaults] to false and [requestPermissions] to false in tests.
  Future<LocalLibraryScanResult> scan({
    List<String> customFolders = const [],
    bool includeDefaults = true,
    bool requestPermissions = true,
  }) {
    return scanLocalLibraryImpl(
      defaultDirs: defaultMusicDirectories(),
      customFolders: customFolders,
      includeDefaults: includeDefaults,
      requestPermissions: requestPermissions,
    );
  }

  /// Filters local tracks by a search query across title, filename, artist, and album.
  static List<LocalTrack> filterTracks(List<LocalTrack> tracks, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return tracks;
    return tracks.where((t) {
      return t.title.toLowerCase().contains(q) ||
          t.filename.toLowerCase().contains(q) ||
          t.artist.toLowerCase().contains(q) ||
          t.album.toLowerCase().contains(q);
    }).toList();
  }

  /// Groups local tracks into [ArtistSummary] entries sorted alphabetically.
  static List<ArtistSummary> groupArtists(List<LocalTrack> tracks) {
    final byArtist = <String, List<LocalTrack>>{};
    for (final t in tracks) {
      byArtist.putIfAbsent(t.artist, () => []).add(t);
    }
    final result = byArtist.entries.map((entry) {
      final albums = entry.value.map((t) => t.album).toSet();
      return ArtistSummary(
        artist: entry.key,
        trackCount: entry.value.length,
        albumCount: albums.length,
      );
    }).toList();
    result.sort((a, b) => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()));
    return result;
  }

  /// Groups local tracks into [LocalAlbumSummary] entries sorted alphabetically,
  /// with tracks ordered by trackNumber then title.
  static List<LocalAlbumSummary> groupAlbums(List<LocalTrack> tracks) {
    final byAlbum = <String, List<LocalTrack>>{};
    for (final t in tracks) {
      final key = '${t.album.trim().toLowerCase()}\u0000${t.albumArtist.trim().toLowerCase()}';
      byAlbum.putIfAbsent(key, () => []).add(t);
    }
    final result = byAlbum.entries.map((entry) {
      final list = [...entry.value]..sort((a, b) {
          if (a.trackNumber != b.trackNumber) {
            if (a.trackNumber == 0) return 1;
            if (b.trackNumber == 0) return -1;
            return a.trackNumber.compareTo(b.trackNumber);
          }
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        });
      final explicitAlbumArtist = list
          .map((t) => t.albumArtist)
          .firstWhere((aa) => aa.isNotEmpty, orElse: () => '');
      final distinctArtists = list.map((t) => t.artist.trim().toLowerCase()).toSet();
      final displayArtist = explicitAlbumArtist.isNotEmpty
          ? explicitAlbumArtist
          : (distinctArtists.length == 1 ? list.first.artist : 'Various Artists');
      return LocalAlbumSummary(
        album: list.first.album,
        artist: displayArtist,
        tracks: list,
      );
    }).toList();
    result.sort((a, b) {
      final albumCmp = a.album.toLowerCase().compareTo(b.album.toLowerCase());
      if (albumCmp != 0) return albumCmp;
      return a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
    });
    return result;
  }

  /// Merges local and remote tracks into a unified list deduplicated by SHA-256,
  /// filtering out formats not supported on both local and remote.
  static List<LibraryTrack> mergeLibraryTracks({
    required List<LocalTrack> localTracks,
    required List<Track> remoteTracks,
    required Map<String, String> localShaByPath,
    Map<String, Track> syncedRemoteByPath = const {},
    required bool connected,
    required LibraryFilter filter,
    required String currentUsername,
    bool showHidden = false,
    bool Function(LibraryTrack)? isHidden,
    Map<String, LocalMetadataOverride> localOverrides = const {},
  }) {
    final supportedLocal =
        localTracks.where((t) => isSupportedAudioExt(t.ext)).toList();

    final seenLocalShas = <String>{};

    if (!connected) {
      final list = <LibraryTrack>[];
      for (final lt in supportedLocal) {
        final sha = localShaByPath[lt.filePath]?.trim().toLowerCase();
        if (sha != null && sha.isNotEmpty && !seenLocalShas.add(sha)) {
          continue;
        }
        final entry = LibraryTrack(
          localTrack: lt,
          override: localOverrides[lt.filePath],
        );
        if (!showHidden && isHidden != null && isHidden(entry)) continue;
        list.add(entry);
      }
      _sortLibraryTracks(list);
      return list;
    }

    final remoteBySha = <String, Track>{};
    for (final rt in remoteTracks) {
      if (!isSupportedAudioExt(rt.ext)) continue;
      final sha = rt.sha256.trim().toLowerCase();
      if (sha.isNotEmpty) {
        remoteBySha[sha] = rt;
      }
    }
    for (final rt in syncedRemoteByPath.values) {
      if (!isSupportedAudioExt(rt.ext)) continue;
      final sha = rt.sha256.trim().toLowerCase();
      if (sha.isNotEmpty) {
        remoteBySha.putIfAbsent(sha, () => rt);
      }
    }

    final matchedRemoteShas = <String>{};
    final merged = <LibraryTrack>[];

    for (final lt in supportedLocal) {
      final knownSha = localShaByPath[lt.filePath]?.trim().toLowerCase();
      if (knownSha != null && knownSha.isNotEmpty && !seenLocalShas.add(knownSha)) {
        continue;
      }
      Track? matched = syncedRemoteByPath[lt.filePath];
      if (matched != null && !isSupportedAudioExt(matched.ext)) {
        matched = null;
      }
      if (matched == null && knownSha != null && knownSha.isNotEmpty) {
        matched = remoteBySha[knownSha];
      }
      if (matched != null) {
        final remoteSha = matched.sha256.trim().toLowerCase();
        if (remoteSha.isNotEmpty) {
          seenLocalShas.add(remoteSha);
          if (!matchedRemoteShas.add(remoteSha)) {
            continue;
          }
        }
        merged.add(LibraryTrack(localTrack: lt, remoteTrack: matched));
      } else {
        merged.add(LibraryTrack(
          localTrack: lt,
          override: localOverrides[lt.filePath],
        ));
      }
    }

    final trimmedUser = currentUsername.trim();
    for (final rt in remoteBySha.values) {
      final sha = rt.sha256.trim().toLowerCase();
      if (matchedRemoteShas.contains(sha)) continue;
      if (filter == LibraryFilter.myMusic) {
        final isMine = trimmedUser.isNotEmpty &&
            (rt.uploadedBy == trimmedUser || rt.uploaders.contains(trimmedUser));
        if (!isMine) continue;
      }
      merged.add(LibraryTrack(remoteTrack: rt));
    }

    final result = (!showHidden && isHidden != null)
        ? merged.where((t) => !isHidden(t)).toList()
        : merged;
    _sortLibraryTracks(result);
    return result;
  }

  static void _sortLibraryTracks(List<LibraryTrack> tracks) {
    tracks.sort((a, b) {
      final titleCmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (titleCmp != 0) return titleCmp;
      final artistCmp = a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
      if (artistCmp != 0) return artistCmp;
      final albumCmp = a.album.toLowerCase().compareTo(b.album.toLowerCase());
      if (albumCmp != 0) return albumCmp;
      return a.id.compareTo(b.id);
    });
  }

  /// Filters unified library tracks by a search query across title, filename,
  /// artist, album, albumArtist, and comment.
  static List<LibraryTrack> filterLibraryTracks(
    List<LibraryTrack> tracks,
    String query,
  ) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return tracks;
    return tracks.where((t) {
      return t.title.toLowerCase().contains(q) ||
          t.filename.toLowerCase().contains(q) ||
          t.artist.toLowerCase().contains(q) ||
          t.album.toLowerCase().contains(q) ||
          t.albumArtist.toLowerCase().contains(q) ||
          t.comment.toLowerCase().contains(q);
    }).toList();
  }

  /// Groups unified tracks into [ArtistSummary] entries sorted alphabetically.
  static List<ArtistSummary> groupLibraryArtists(List<LibraryTrack> tracks) {
    final byArtist = <String, List<LibraryTrack>>{};
    for (final t in tracks) {
      byArtist.putIfAbsent(t.artist, () => []).add(t);
    }
    final result = byArtist.entries.map((entry) {
      final albums = entry.value.map((t) => t.album).toSet();
      return ArtistSummary(
        artist: entry.key,
        trackCount: entry.value.length,
        albumCount: albums.length,
      );
    }).toList();
    result.sort((a, b) => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()));
    return result;
  }

  /// Groups unified tracks into [LibraryAlbumSummary] entries sorted alphabetically,
  /// with tracks ordered by trackNumber then title.
  static List<LibraryAlbumSummary> groupLibraryAlbums(List<LibraryTrack> tracks) {
    final byAlbum = <String, List<LibraryTrack>>{};
    for (final t in tracks) {
      final key =
          '${t.album.trim().toLowerCase()}\u0000${t.albumArtist.trim().toLowerCase()}';
      byAlbum.putIfAbsent(key, () => []).add(t);
    }
    final result = byAlbum.entries.map((entry) {
      final list = [...entry.value]..sort((a, b) {
          if (a.trackNumber != b.trackNumber) {
            if (a.trackNumber == 0) return 1;
            if (b.trackNumber == 0) return -1;
            return a.trackNumber.compareTo(b.trackNumber);
          }
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        });
      final explicitAlbumArtist = list
          .map((t) => t.albumArtist)
          .firstWhere((aa) => aa.isNotEmpty, orElse: () => '');
      final distinctArtists =
          list.map((t) => t.artist.trim().toLowerCase()).toSet();
      final displayArtist = explicitAlbumArtist.isNotEmpty
          ? explicitAlbumArtist
          : (distinctArtists.length == 1 ? list.first.artist : 'Various Artists');
      return LibraryAlbumSummary(
        album: list.first.album,
        artist: displayArtist,
        tracks: list,
      );
    }).toList();
    result.sort((a, b) {
      final albumCmp = a.album.toLowerCase().compareTo(b.album.toLowerCase());
      if (albumCmp != 0) return albumCmp;
      return a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
    });
    return result;
  }

  /// Computes SHA-256 hashes in a background isolate for any local tracks whose
  /// cached `(size, modifiedMs)` is missing or stale.
  static Future<Map<String, CachedFileHash>> computeMissingSha256s(
    List<LocalTrack> tracks,
    Map<String, CachedFileHash> existingCache,
  ) =>
      computeMissingSha256sImpl(tracks, existingCache);
}
