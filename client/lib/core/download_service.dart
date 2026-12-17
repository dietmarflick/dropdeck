import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'api_client.dart';
import 'models.dart';

/// Minimal API contract used by [DownloadService] for testability.
abstract class DownloadBackendClient {
  Future<String> downloadTrack(
    String sha256,
    File destinationFile, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  });

  Future<String> computeFileSha256(File file);

  Future<bool> fileExists(File file);

  Future<void> verifyDirectoryWritable(String targetDir);
}

class ApiDownloadBackendClient implements DownloadBackendClient {
  final ApiClient api;
  ApiDownloadBackendClient(this.api);

  @override
  Future<String> downloadTrack(
    String sha256,
    File destinationFile, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) =>
      api.downloadTrack(
        sha256,
        destinationFile,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );

  @override
  Future<String> computeFileSha256(File file) => api.computeFileSha256(file);

  @override
  Future<bool> fileExists(File file) => file.exists();

  @override
  Future<void> verifyDirectoryWritable(String targetDir) async {
    final dir = Directory(targetDir);
    await dir.create(recursive: true);
    final probe = File(
      p.join(dir.path, '.dropdeck_write_probe_${DateTime.now().microsecondsSinceEpoch}'),
    );
    await probe.writeAsBytes(const [], flush: true);
    await probe.delete();
  }
}

typedef DownloadCompletedCallback = Future<void> Function(
  Track track,
  String filePath,
  String verifiedSha256,
);

/// Manages sequential downloading of remote tracks into a configured local folder
/// with SHA-256 verification, filename collision handling, and cancellation.
class DownloadService extends ChangeNotifier {
  final DownloadBackendClient _client;

  final Map<String, DownloadItem> _items = {};
  final Queue<String> _queue = Queue<String>();
  final Set<String> _cancelledShas = {};
  final Map<String, String> _targetDirsBySha = {};
  final Map<String, DownloadCompletedCallback> _callbacksBySha = {};

  bool _running = false;
  String? _activeSha;

  DownloadService(this._client);

  bool get isDownloading =>
      _running || _items.values.any((item) => item.isActive);

  DownloadItem? get activeItem =>
      _activeSha != null ? _items[_activeSha!] : null;

  int get totalCount => _items.length;
  int get completedCount =>
      _items.values.where((i) => i.status == DownloadStatus.completed).length;
  int get errorCount =>
      _items.values.where((i) => i.status == DownloadStatus.error).length;
  int get pendingCount => _items.values.where((i) => i.isActive).length;
  int get remainingCount => pendingCount;

  DownloadItem? itemForSha(String sha256) =>
      _items[sha256.trim().toLowerCase()];

  Future<void> verifyDirectoryWritable(String targetDir) =>
      _client.verifyDirectoryWritable(targetDir);

  /// Sanitizes a single path segment (artist, album, or filename) for Android and desktop filesystems.
  static String sanitizePathComponent(
    String raw, {
    required String fallback,
  }) {
    var clean = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    while (clean.startsWith('.')) {
      clean = clean.substring(1).trim();
    }
    while (clean.endsWith('.') || clean.endsWith(' ')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.isEmpty || clean == '.' || clean == '..') {
      return fallback;
    }
    if (clean.length > 120) {
      clean = clean.substring(0, 120).trim();
    }
    return clean.isEmpty ? fallback : clean;
  }

  /// Builds a clean filename for [track], preferring `originalFilename` and falling back
  /// to `<NN - ><title><ext>`.
  static String buildFilename(Track track) {
    final ext = track.ext.trim().toLowerCase();
    final orig = track.originalFilename.trim();
    if (orig.isNotEmpty) {
      final base = p.basename(orig);
      var stem = ext.isNotEmpty && base.toLowerCase().endsWith(ext)
          ? base.substring(0, base.length - ext.length)
          : p.basenameWithoutExtension(base);
      stem = sanitizePathComponent(stem, fallback: '');
      if (stem.isNotEmpty) {
        final effectiveExt =
            ext.isNotEmpty ? ext : p.extension(base).toLowerCase();
        return '$stem$effectiveExt';
      }
    }

    final trackPrefix = track.trackNumber > 0
        ? '${track.trackNumber.toString().padLeft(2, '0')} - '
        : '';
    final safeTitle = sanitizePathComponent(track.title, fallback: 'track');
    return '$trackPrefix$safeTitle$ext';
  }

  /// Computes `<targetDir>/<Artist>/<Album>/<Filename>`.
  static String buildDestinationPath(String targetDir, Track track) {
    final safeArtist = sanitizePathComponent(
      track.albumArtist.trim().isNotEmpty ? track.albumArtist : track.artist,
      fallback: 'Unknown Artist',
    );
    final safeAlbum = sanitizePathComponent(
      track.album,
      fallback: 'Unknown Album',
    );
    final filename = buildFilename(track);
    return p.normalize(p.join(targetDir, safeArtist, safeAlbum, filename));
  }

  /// Enqueues remote tracks for sequential download, skipping CD/radio virtual tracks,
  /// already-local tracks, and tracks already queued or downloading.
  ({int queued, int alreadyLocal}) enqueueTracks(
    List<Track> tracks, {
    required String targetDir,
    required bool Function(String sha256) isAlreadyLocal,
    DownloadCompletedCallback? onTrackDownloaded,
  }) {
    var queued = 0;
    var alreadyLocal = 0;
    final seenInBatch = <String>{};

    for (final track in tracks) {
      if (track.isCdTrack || track.isRadioTrack) continue;
      final sha = track.sha256.trim().toLowerCase();
      if (sha.isEmpty) continue;
      if (!seenInBatch.add(sha)) continue;

      if (isAlreadyLocal(sha)) {
        alreadyLocal++;
        continue;
      }

      final existing = _items[sha];
      if (existing != null && existing.isActive) {
        continue;
      }

      _cancelledShas.remove(sha);
      _targetDirsBySha[sha] = targetDir;
      if (onTrackDownloaded != null) {
        _callbacksBySha[sha] = onTrackDownloaded;
      }
      _items[sha] = DownloadItem(track: track, status: DownloadStatus.pending);
      _queue.addLast(sha);
      queued++;
    }

    if (queued > 0) {
      notifyListeners();
      _pump();
    }

    return (queued: queued, alreadyLocal: alreadyLocal);
  }

  void cancelTrack(String sha256) {
    final sha = sha256.trim().toLowerCase();
    if (sha.isEmpty) return;
    _cancelledShas.add(sha);
    _queue.remove(sha);

    final existing = _items[sha];
    if (existing != null && existing.isActive && _activeSha != sha) {
      _items[sha] = existing.copyWith(
        status: DownloadStatus.cancelled,
        error: null,
      );
      _targetDirsBySha.remove(sha);
      _callbacksBySha.remove(sha);
      notifyListeners();
    }
  }

  void cancelAll() {
    for (final entry in _items.entries.toList()) {
      if (entry.value.isActive) {
        _cancelledShas.add(entry.key);
        if (_activeSha != entry.key) {
          _items[entry.key] = entry.value.copyWith(
            status: DownloadStatus.cancelled,
            error: null,
          );
          _targetDirsBySha.remove(entry.key);
          _callbacksBySha.remove(entry.key);
        }
      }
    }
    _queue.clear();
    notifyListeners();
  }

  void reset() {
    cancelAll();
    _items.clear();
    _targetDirsBySha.clear();
    _callbacksBySha.clear();
    notifyListeners();
  }

  void _pump() {
    if (_running || _queue.isEmpty) return;
    _running = true;
    unawaited(_runLoop());
  }

  Future<void> _runLoop() async {
    try {
      while (_queue.isNotEmpty) {
        final sha = _queue.removeFirst();
        final item = _items[sha];
        if (item == null || !item.isActive) continue;

        if (_cancelledShas.contains(sha)) {
          _items[sha] = item.copyWith(status: DownloadStatus.cancelled);
          _targetDirsBySha.remove(sha);
          _callbacksBySha.remove(sha);
          notifyListeners();
          continue;
        }

        _activeSha = sha;
        await _downloadOne(sha, item);
        _activeSha = null;
      }
    } finally {
      _activeSha = null;
      _running = false;
      notifyListeners();
    }
  }

  Future<({File file, bool alreadyMatchesSha})> _resolveTargetFile(
    String targetDir,
    Track track,
    String expectedSha,
  ) async {
    final basePath = buildDestinationPath(targetDir, track);
    final dir = p.dirname(basePath);
    final ext = p.extension(basePath);
    final stem = p.basenameWithoutExtension(basePath);

    var attempt = 1;
    while (true) {
      final candidatePath = attempt == 1
          ? basePath
          : p.normalize(p.join(dir, '$stem ($attempt)$ext'));
      final candidate = File(candidatePath);
      if (!await _client.fileExists(candidate)) {
        return (file: candidate, alreadyMatchesSha: false);
      }
      try {
        final existingSha =
            (await _client.computeFileSha256(candidate)).trim().toLowerCase();
        if (existingSha == expectedSha) {
          return (file: candidate, alreadyMatchesSha: true);
        }
      } catch (_) {}
      attempt++;
    }
  }

  Future<void> _downloadOne(String sha, DownloadItem item) async {
    final targetDir = _targetDirsBySha.remove(sha) ?? '';
    final onCompleted = _callbacksBySha.remove(sha);
    try {
      _items[sha] = item.copyWith(
        status: DownloadStatus.downloading,
        progress: 0.0,
        error: null,
      );
      notifyListeners();

      final target = await _resolveTargetFile(targetDir, item.track, sha);
      String verifiedSha;
      if (target.alreadyMatchesSha) {
        verifiedSha = sha;
      } else {
        verifiedSha = await _client.downloadTrack(
          sha,
          target.file,
          isCancelled: () => _cancelledShas.contains(sha),
          onProgress: (progress) {
            final curr = _items[sha];
            if (curr != null && curr.status == DownloadStatus.downloading) {
              _items[sha] = curr.copyWith(progress: progress);
              notifyListeners();
            }
          },
        );
      }

      if (onCompleted != null) {
        await onCompleted(item.track, target.file.path, verifiedSha);
      }

      _items[sha] = (_items[sha] ?? item).copyWith(
        status: DownloadStatus.completed,
        progress: 1.0,
        savedPath: target.file.path,
        error: null,
      );
      notifyListeners();
    } on DownloadCancelledException {
      _items[sha] = (_items[sha] ?? item).copyWith(
        status: DownloadStatus.cancelled,
        error: null,
      );
      notifyListeners();
    } catch (e) {
      if (_cancelledShas.contains(sha)) {
        _items[sha] = (_items[sha] ?? item).copyWith(
          status: DownloadStatus.cancelled,
          error: null,
        );
      } else {
        _items[sha] = (_items[sha] ?? item).copyWith(
          status: DownloadStatus.error,
          error: e.toString(),
        );
      }
      notifyListeners();
    } finally {
      _cancelledShas.remove(sha);
    }
  }
}
