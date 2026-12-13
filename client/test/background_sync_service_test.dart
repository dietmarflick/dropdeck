import 'dart:io';

import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/background_sync_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeSyncClient implements SyncBackendClient {
  final Set<String> existingShas;
  final List<String> uploadedFiles = [];
  final List<String> checkedOrder = [];

  _FakeSyncClient({this.existingShas = const {}});

  @override
  Future<String> computeFileSha256(File file) async => 'sha_${p.basename(file.path)}';

  @override
  Future<CheckTrackResult> checkTrack(String sha256Hex, String filename) async {
    checkedOrder.add(filename);
    if (existingShas.contains(sha256Hex)) {
      return CheckTrackResult(
        exists: true,
        track: Track(
          sha256: sha256Hex,
          ext: p.extension(filename),
          originalFilename: filename,
          title: filename,
          artist: 'Unknown Artist',
          album: 'Unknown Album',
          trackNumber: 0,
          durationMs: 0,
          fileSize: 10,
          uploadedBy: 'alice',
          uploaders: const ['alice'],
        ),
      );
    }
    return CheckTrackResult(exists: false);
  }

  @override
  Future<Track> uploadFile(File file, {void Function(double progress)? onProgress}) async {
    final name = p.basename(file.path);
    uploadedFiles.add(name);
    onProgress?.call(0.5);
    onProgress?.call(1.0);
    return Track(
      sha256: 'sha_$name',
      ext: p.extension(name),
      originalFilename: name,
      title: name,
      artist: 'Unknown Artist',
      album: 'Unknown Album',
      trackNumber: 0,
      durationMs: 0,
      fileSize: 10,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
  }
}

void main() {
  group('BackgroundSyncService', () {
    test('deduplicates existing tracks and uploads missing ones in background', () async {
      final client = _FakeSyncClient(existingShas: {'sha_already.mp3'});
      final sync = BackgroundSyncService(client);

      const t1 = LocalTrack(
        filePath: '/tmp/already.mp3',
        filename: 'already.mp3',
        ext: '.mp3',
        fileSize: 100,
      );
      const t2 = LocalTrack(
        filePath: '/tmp/missing.mp3',
        filename: 'missing.mp3',
        ext: '.mp3',
        fileSize: 200,
      );

      sync.setEnabled(true, tracks: const [t1, t2]);
      await sync.ensureSynced(t2);
      await sync.ensureSynced(t1);

      expect(sync.syncedCount, 2);
      expect(client.uploadedFiles, ['missing.mp3']);
      expect(sync.remoteTrackForPath(t1.filePath)?.sha256, 'sha_already.mp3');
      expect(sync.remoteTrackForPath(t2.filePath)?.sha256, 'sha_missing.mp3');
    });
  });
}
