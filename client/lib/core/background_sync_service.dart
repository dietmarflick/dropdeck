import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'io_types_stub.dart' if (dart.library.io) 'io_types_io.dart';
import 'models.dart';

/// Minimal API contract used by [BackgroundSyncService] for testability.
abstract class SyncBackendClient {
  Future<String> computeFileSha256(File file);
  Future<CheckTrackResult> checkTrack(String sha256Hex, String filename);
  Future<Track> uploadFile(File file, {void Function(double progress)? onProgress});
}

class ApiSyncBackendClient implements SyncBackendClient {
  final ApiClient api;
  ApiSyncBackendClient(this.api);

  @override
  Future<String> computeFileSha256(File file) => api.computeFileSha256(file);

  @override
  Future<CheckTrackResult> checkTrack(String sha256Hex, String filename) =>
      api.checkTrack(sha256Hex, filename);

  @override
  Future<Track> uploadFile(File file, {void Function(double progress)? onProgress}) =>
      api.uploadFile(file, onProgress: onProgress);
}

/// Transparently hashes, deduplicates, and uploads missing local music files
/// to the DropDeck server in the background when Remote playback is active.
class BackgroundSyncService extends ChangeNotifier {
  final SyncBackendClient _client;

  final Map<String, LocalSyncItem> _items = {};
  final Queue<String> _queue = Queue<String>();
  final Map<String, List<Completer<Track>>> _waiters = {};

  bool _enabled = false;
  bool _running = false;
  String? _activePath;

  BackgroundSyncService(this._client);

  /// Returns true if [track] is eligible for remote syncing (supported by both local & remote).
  static bool isSyncable(LocalTrack track) => isSupportedAudioExt(track.ext);

  bool get enabled => _enabled;
  bool get isSyncing => _running && _activePath != null;
  LocalSyncItem? get activeItem => _activePath != null ? _items[_activePath!] : null;

  int get totalCount => _items.length;
  int get syncedCount => _items.values.where((i) => i.isSynced).length;
  int get errorCount => _items.values.where((i) => i.status == SyncStatus.error).length;
  int get pendingCount => totalCount - syncedCount - errorCount;

  LocalSyncItem? itemForPath(String filePath) => _items[filePath];

  Track? remoteTrackForPath(String filePath) => _items[filePath]?.remoteTrack;

  Map<String, Track> get syncedRemoteTracksByPath => {
        for (final entry in _items.entries)
          if (entry.value.isSynced && entry.value.remoteTrack != null)
            entry.key: entry.value.remoteTrack!,
      };

  /// Updates the set of known syncable local tracks without bulk-enqueueing them.
  /// Syncing happens on demand via [ensureSynced] or [prefetchTrack].
  void setTracks(List<LocalTrack> tracks) {
    final validPaths = <String>{};
    for (final track in tracks) {
      if (!isSyncable(track)) continue;
      validPaths.add(track.filePath);
      if (!_items.containsKey(track.filePath)) {
        _items[track.filePath] = LocalSyncItem(localTrack: track);
      }
    }

    // Remove entries for files that no longer exist on disk or are excluded.
    final removed = _items.keys.where((k) => !validPaths.contains(k)).toList();
    for (final path in removed) {
      _items.remove(path);
      _queue.remove(path);
    }

    notifyListeners();
  }

  /// Enables or disables on-demand syncing (e.g. when Remote mode is active & connected).
  void setEnabled(bool value, {List<LocalTrack>? tracks}) {
    _enabled = value;
    if (tracks != null) {
      setTracks(tracks);
    }
    if (!_enabled) {
      _queue.clear();
    }
    notifyListeners();
  }

  /// Resets sync state for tracks whose server copy was deleted so they revert
  /// to local-only until explicitly synced again.
  void markDeletedBySha256(Iterable<String> sha256s) {
    final target = sha256s
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet();
    if (target.isEmpty) return;

    var changed = false;
    for (final entry in _items.entries.toList()) {
      final item = entry.value;
      final itemSha = (item.remoteTrack?.sha256 ?? item.sha256 ?? '').toLowerCase();
      if (itemSha.isNotEmpty && target.contains(itemSha)) {
        _items[entry.key] = LocalSyncItem(localTrack: item.localTrack);
        _queue.remove(entry.key);
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// Clears cached remote sync state (e.g. when switching servers).
  void reset() {
    _queue.clear();
    for (final entry in _items.entries.toList()) {
      _items[entry.key] = LocalSyncItem(localTrack: entry.value.localTrack);
    }
    for (final list in _waiters.values) {
      for (final c in list) {
        if (!c.isCompleted) {
          c.completeError(StateError('Sync reset'));
        }
      }
    }
    _waiters.clear();
    notifyListeners();
  }

  /// Prioritizes syncing [track] immediately (moving it to the front of the queue)
  /// and resolves with the remote [Track] once checked/uploaded.
  Future<Track> ensureSynced(LocalTrack track) {
    if (!isSyncable(track)) {
      return Future.error(
        UnsupportedError('Audio format ${track.ext} is not supported for remote sync.'),
      );
    }
    final existing = _items[track.filePath];
    if (existing != null && existing.isSynced) {
      return Future.value(existing.remoteTrack!);
    }

    _items.putIfAbsent(track.filePath, () => LocalSyncItem(localTrack: track));
    if (_items[track.filePath]!.status == SyncStatus.error) {
      _items[track.filePath] = _items[track.filePath]!.copyWith(
        status: SyncStatus.pending,
        progress: 0,
        error: null,
      );
    }

    final completer = Completer<Track>();
    _waiters.putIfAbsent(track.filePath, () => []).add(completer);

    if (_activePath != track.filePath) {
      _queue.remove(track.filePath);
      _queue.addFirst(track.filePath);
    }
    _pump(force: true);
    return completer.future;
  }

  /// Prefetches a single upcoming track on demand without throwing if it fails.
  Future<Track?> prefetchTrack(LocalTrack track) async {
    if (!isSyncable(track)) return null;
    try {
      return await ensureSynced(track);
    } catch (_) {
      return null;
    }
  }

  /// Moves a list of upcoming tracks near the front of the background sync queue
  /// without awaiting them.
  void prioritizeTracks(List<LocalTrack> tracks) {
    for (final track in tracks.reversed) {
      if (!isSyncable(track)) continue;
      final existing = _items[track.filePath];
      if (existing != null && existing.isSynced) continue;
      _items.putIfAbsent(track.filePath, () => LocalSyncItem(localTrack: track));
      if (_activePath != track.filePath) {
        _queue.remove(track.filePath);
        _queue.addFirst(track.filePath);
      }
    }
    if (_enabled) {
      _pump();
    }
  }

  void _pump({bool force = false}) {
    if (_running) return;
    if (!_enabled && !force && _waiters.isEmpty) return;
    if (_queue.isEmpty) return;
    _running = true;
    _runLoop();
  }

  Future<void> _runLoop() async {
    try {
      while (_queue.isNotEmpty) {
        if (!_enabled && _waiters.isEmpty) break;
        final path = _queue.removeFirst();
        final current = _items[path];
        if (current == null || current.isSynced) continue;

        _activePath = path;
        await _syncOne(current);
        _activePath = null;
      }
    } finally {
      _activePath = null;
      _running = false;
      notifyListeners();
    }
  }

  Future<void> _syncOne(LocalSyncItem item) async {
    final path = item.localTrack.filePath;
    final file = File(path);
    try {
      _updateItem(path, item.copyWith(status: SyncStatus.hashing, progress: 0.05));
      final sha = await _client.computeFileSha256(file);

      _updateItem(
        path,
        (_items[path] ?? item).copyWith(status: SyncStatus.checking, sha256: sha, progress: 0.15),
      );
      final check = await _client.checkTrack(sha, item.localTrack.filename);

      Track remote;
      if (check.exists && check.track != null) {
        remote = check.track!;
      } else {
        _updateItem(
          path,
          (_items[path] ?? item).copyWith(status: SyncStatus.uploading, sha256: sha, progress: 0.2),
        );
        remote = await _client.uploadFile(
          file,
          onProgress: (p) {
            final curr = _items[path];
            if (curr != null) {
              _updateItem(path, curr.copyWith(progress: 0.2 + (p * 0.8)));
            }
          },
        );
      }

      _updateItem(
        path,
        (_items[path] ?? item).copyWith(
          status: SyncStatus.synced,
          progress: 1.0,
          sha256: remote.sha256.isNotEmpty ? remote.sha256 : sha,
          remoteTrack: remote,
          error: null,
        ),
      );

      final waiting = _waiters.remove(path);
      if (waiting != null) {
        for (final c in waiting) {
          if (!c.isCompleted) c.complete(remote);
        }
      }
    } catch (e) {
      _updateItem(
        path,
        (_items[path] ?? item).copyWith(
          status: SyncStatus.error,
          error: e.toString(),
        ),
      );
      final waiting = _waiters.remove(path);
      if (waiting != null) {
        for (final c in waiting) {
          if (!c.isCompleted) c.completeError(e);
        }
      }
    }
  }

  void _updateItem(String path, LocalSyncItem next) {
    _items[path] = next;
    notifyListeners();
  }
}
