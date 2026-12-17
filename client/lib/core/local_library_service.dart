import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'local_tag_reader.dart';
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
  List<String> defaultMusicDirectories() {
    final dirs = <String>[];
    if (Platform.isAndroid) {
      dirs.add('/storage/emulated/0/Music');
      dirs.add('/storage/emulated/0/Download');
    } else if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        dirs.add(p.join(home, 'Music'));
      }
    } else if (Platform.isWindows) {
      final profile = Platform.environment['USERPROFILE'];
      if (profile != null && profile.isNotEmpty) {
        dirs.add(p.join(profile, 'Music'));
      }
    }
    return dirs;
  }

  /// Synchronous best-effort default download folder (returns cached Android path
  /// after [resolveDefaultDownloadDirectory] has completed, or desktop `<Music>/DropDeck`).
  String defaultDownloadDirectorySync() {
    if (_cachedDefaultDownloadDir.isNotEmpty) {
      return _cachedDefaultDownloadDir;
    }
    if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        return p.join(home, 'Music', 'DropDeck');
      }
    } else if (Platform.isWindows) {
      final profile = Platform.environment['USERPROFILE'];
      if (profile != null && profile.isNotEmpty) {
        return p.join(profile, 'Music', 'DropDeck');
      }
    }
    return '';
  }

  /// Resolves the Play-Store-compliant default download directory:
  /// - Android: app-specific external Music directory (`.../files/Music/DropDeck`),
  ///   falling back to `<ApplicationDocuments>/Music/DropDeck`.
  /// - Desktop: `<Music>/DropDeck`.
  Future<String> resolveDefaultDownloadDirectory() async {
    if (_cachedDefaultDownloadDir.isNotEmpty) {
      return _cachedDefaultDownloadDir;
    }
    if (Platform.isAndroid) {
      try {
        final dirs = await getExternalStorageDirectories(type: StorageDirectory.music);
        if (dirs != null && dirs.isNotEmpty) {
          _cachedDefaultDownloadDir = p.normalize(p.join(dirs.first.path, 'DropDeck'));
          return _cachedDefaultDownloadDir;
        }
        final docDir = await getApplicationDocumentsDirectory();
        _cachedDefaultDownloadDir = p.normalize(p.join(docDir.path, 'Music', 'DropDeck'));
        return _cachedDefaultDownloadDir;
      } catch (_) {
        return '';
      }
    }
    _cachedDefaultDownloadDir = defaultDownloadDirectorySync();
    return _cachedDefaultDownloadDir;
  }

  /// Requests audio/storage permission on Android. Returns true on desktop or when granted.
  Future<bool> ensureAudioPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final audioStatus = await Permission.audio.request();
      if (audioStatus.isGranted) return true;
      final storageStatus = await Permission.storage.request();
      return storageStatus.isGranted;
    } catch (_) {
      // Fall back gracefully in headless/test environments without platform channels.
      return true;
    }
  }

  /// Requests legacy storage write permission (used for Android <=10).
  /// Never requests `MANAGE_EXTERNAL_STORAGE` so the app stays Play Store compliant.
  Future<bool> ensureLegacyWritePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final status = await Permission.storage.request();
      return status.isGranted;
    } catch (_) {
      return true;
    }
  }

  /// Scans default + custom folders for local audio files.
  /// Set [includeDefaults] to false and [requestPermissions] to false in tests.
  Future<LocalLibraryScanResult> scan({
    List<String> customFolders = const [],
    bool includeDefaults = true,
    bool requestPermissions = true,
  }) async {
    if (requestPermissions) {
      final granted = await ensureAudioPermission();
      if (!granted) {
        return const LocalLibraryScanResult(permissionDenied: true);
      }
    }

    final rawDirs = <String>[
      if (includeDefaults) ...defaultMusicDirectories(),
      ...customFolders,
    ];

    final uniqueDirs = <String>[];
    final seenDirs = <String>{};
    for (final d in rawDirs) {
      final normalized = p.normalize(d.trim());
      if (normalized.isNotEmpty && seenDirs.add(normalized)) {
        uniqueDirs.add(normalized);
      }
    }

    // Avoid redundantly walking subdirectories already covered by an ancestor directory.
    final scanDirs = uniqueDirs
        .where(
          (d) => !uniqueDirs.any((other) => other != d && p.isWithin(other, d)),
        )
        .toList();

    final tracks = await Isolate.run(() => _scanDirectoriesSync(scanDirs));
    return LocalLibraryScanResult(
      tracks: tracks,
      scannedDirectories: uniqueDirs,
      permissionDenied: false,
    );
  }

  static Future<List<LocalTrack>> _scanDirectoriesSync(List<String> directories) async {
    final seenPaths = <String>{};
    final tracks = <LocalTrack>[];

    for (final dirPath in directories) {
      final dir = Directory(dirPath);
      if (!await dir.exists()) continue;

      try {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final ext = p.extension(entity.path).toLowerCase();
          if (!supportedExtensions.contains(ext)) continue;

          final canonical = p.normalize(entity.path);
          if (!seenPaths.add(canonical)) continue;

          int size = 0;
          try {
            size = await entity.length();
          } catch (_) {
            continue;
          }

          final meta = await LocalTagReader.readFile(entity);
          tracks.add(
            LocalTrack(
              filePath: canonical,
              filename: p.basename(canonical),
              ext: ext,
              fileSize: size,
              tagTitle: meta.title,
              tagArtist: meta.artist,
              tagAlbum: meta.album,
              tagAlbumArtist: meta.albumArtist,
              trackNumber: meta.trackNumber,
              durationMs: meta.durationMs,
            ),
          );
        }
      } catch (_) {
        // Skip unreadable directories without aborting the entire scan.
      }
    }

    tracks.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return tracks;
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
        list.add(LibraryTrack(localTrack: lt));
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
        merged.add(LibraryTrack(localTrack: lt));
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

    _sortLibraryTracks(merged);
    return merged;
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
  ) {
    final paths = tracks.map((t) => t.filePath).toList(growable: false);
    final rawCache = <String, Map<String, Object>>{
      for (final e in existingCache.entries)
        e.key: {
          'size': e.value.size,
          'modified_ms': e.value.modifiedMs,
          'sha256': e.value.sha256,
        },
    };
    return Isolate.run(() async {
      final next = <String, CachedFileHash>{};
      for (final filePath in paths) {
        final file = File(filePath);
        FileStat stat;
        try {
          stat = await file.stat();
        } catch (_) {
          continue;
        }
        if (stat.type != FileSystemEntityType.file) continue;
        final size = stat.size;
        final modifiedMs = stat.modified.millisecondsSinceEpoch;
        final cached = rawCache[filePath];
        if (cached != null &&
            cached['size'] == size &&
            cached['modified_ms'] == modifiedMs) {
          final cachedSha = (cached['sha256'] as String? ?? '').toLowerCase();
          if (cachedSha.isNotEmpty) {
            next[filePath] = CachedFileHash(
              size: size,
              modifiedMs: modifiedMs,
              sha256: cachedSha,
            );
            continue;
          }
        }
        try {
          final digest = await sha256.bind(file.openRead()).first;
          next[filePath] = CachedFileHash(
            size: size,
            modifiedMs: modifiedMs,
            sha256: digest.toString().toLowerCase(),
          );
        } catch (_) {
          // Skip unreadable files without aborting the batch.
        }
      }
      return next;
    });
  }
}
