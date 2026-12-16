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
    test('does not bulk-upload on setEnabled; syncs only on demand and deduplicates', () async {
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
      await Future<void>.delayed(Duration.zero);
      expect(sync.syncedCount, 0);
      expect(client.uploadedFiles, isEmpty);
      expect(client.checkedOrder, isEmpty);

      await sync.ensureSynced(t2);
      expect(sync.syncedCount, 1);
      expect(client.uploadedFiles, ['missing.mp3']);

      await sync.ensureSynced(t1);
      expect(sync.syncedCount, 2);
      expect(client.uploadedFiles, ['missing.mp3']);
      expect(sync.remoteTrackForPath(t1.filePath)?.sha256, 'sha_already.mp3');
      expect(sync.remoteTrackForPath(t2.filePath)?.sha256, 'sha_missing.mp3');
    });

    test('excludes wav files and includes opus/m4a for syncing', () async {
      final client = _FakeSyncClient();
      final sync = BackgroundSyncService(client);

      const wav = LocalTrack(
        filePath: '/tmp/song.wav',
        filename: 'song.wav',
        ext: '.wav',
        fileSize: 500,
      );
      const mp3 = LocalTrack(
        filePath: '/tmp/song.mp3',
        filename: 'song.mp3',
        ext: '.mp3',
        fileSize: 200,
      );
      const opus = LocalTrack(
        filePath: '/tmp/song.opus',
        filename: 'song.opus',
        ext: '.opus',
        fileSize: 180,
      );
      const m4a = LocalTrack(
        filePath: '/tmp/song.m4a',
        filename: 'song.m4a',
        ext: '.m4a',
        fileSize: 220,
      );

      expect(BackgroundSyncService.isSyncable(wav), isFalse);
      expect(BackgroundSyncService.isSyncable(mp3), isTrue);
      expect(BackgroundSyncService.isSyncable(opus), isTrue);
      expect(BackgroundSyncService.isSyncable(m4a), isTrue);

      sync.setEnabled(true, tracks: const [wav, mp3, opus, m4a]);
      expect(sync.totalCount, 3);
      expect(sync.itemForPath(wav.filePath), isNull);

      await expectLater(sync.ensureSynced(wav), throwsUnsupportedError);
      expect(await sync.prefetchTrack(wav), isNull);
      expect(client.uploadedFiles, isEmpty);
    });
  });
}
