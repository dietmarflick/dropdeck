import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'local_library_service.dart';
import 'local_tag_reader.dart';
import 'models.dart';

List<String> defaultMusicDirectoriesImpl() {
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

String defaultDownloadDirectorySyncImpl(String cached) {
  if (cached.isNotEmpty) {
    return cached;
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

Future<String> resolveDefaultDownloadDirectoryImpl(String cached) async {
  if (cached.isNotEmpty) {
    return cached;
  }
  if (Platform.isAndroid) {
    try {
      final dirs = await getExternalStorageDirectories(type: StorageDirectory.music);
      if (dirs != null && dirs.isNotEmpty) {
        return p.normalize(p.join(dirs.first.path, 'DropDeck'));
      }
      final docDir = await getApplicationDocumentsDirectory();
      return p.normalize(p.join(docDir.path, 'Music', 'DropDeck'));
    } catch (_) {
      return '';
    }
  }
  return defaultDownloadDirectorySyncImpl(cached);
}

Future<bool> ensureAudioPermissionImpl() async {
  if (!Platform.isAndroid) return true;
  try {
    final audioStatus = await Permission.audio.request();
    if (audioStatus.isGranted) return true;
    final storageStatus = await Permission.storage.request();
    return storageStatus.isGranted;
  } catch (_) {
    return true;
  }
}

Future<bool> ensureLegacyWritePermissionImpl() async {
  if (!Platform.isAndroid) return true;
  try {
    final status = await Permission.storage.request();
    return status.isGranted;
  } catch (_) {
    return true;
  }
}

Future<LocalLibraryScanResult> scanLocalLibraryImpl({
  required List<String> defaultDirs,
  List<String> customFolders = const [],
  bool includeDefaults = true,
  bool requestPermissions = true,
}) async {
  if (requestPermissions) {
    final granted = await ensureAudioPermissionImpl();
    if (!granted) {
      return const LocalLibraryScanResult(permissionDenied: true);
    }
  }

  final rawDirs = <String>[
    if (includeDefaults) ...defaultDirs,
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

Future<List<LocalTrack>> _scanDirectoriesSync(List<String> directories) async {
  final seenPaths = <String>{};
  final tracks = <LocalTrack>[];

  for (final dirPath in directories) {
    final dir = Directory(dirPath);
    if (!await dir.exists()) continue;

    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        if (!LocalLibraryService.supportedExtensions.contains(ext)) continue;

        final canonical = p.normalize(entity.path);
        if (!seenPaths.add(canonical)) continue;

        int size = 0;
        try {
          size = await entity.length();
        } catch (_) {
          continue;
        }

        final meta = await LocalTagReader.readFilePath(canonical);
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

Future<Map<String, CachedFileHash>> computeMissingSha256sImpl(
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
