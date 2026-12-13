import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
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
  static const supportedExtensions = {'.mp3', '.flac', '.wav', '.ogg'};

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

    final tracks = await Isolate.run(() => _scanDirectoriesSync(uniqueDirs));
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
}
