import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/download_service.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDownloadClient implements DownloadBackendClient {
  final Map<String, List<int>> payloadsBySha;
  final List<String> downloadedShas = [];
  Completer<void>? pauseNextDownload;

  _FakeDownloadClient({this.payloadsBySha = const {}});

  @override
  Future<void> verifyDirectoryWritable(String targetDir) async {
    await Directory(targetDir).create(recursive: true);
  }

  @override
  Future<bool> fileExists(String filePath) => File(filePath).exists();

  @override
  Future<String> computeFileSha256(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    return sha256.convert(bytes).toString().toLowerCase();
  }

  @override
  Future<String> downloadTrack(
    String sha256Hex,
    String destinationPath, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      throw const DownloadCancelledException();
    }
    if (pauseNextDownload != null) {
      final gate = pauseNextDownload!;
      pauseNextDownload = null;
      await gate.future;
    }
    if (isCancelled?.call() == true) {
      throw const DownloadCancelledException();
    }

    onProgress?.call(0.5);
    final destinationFile = File(destinationPath);
    await destinationFile.parent.create(recursive: true);
    final payload = payloadsBySha[sha256Hex.toLowerCase()] ??
        utf8.encode('audio-data-$sha256Hex');
    await destinationFile.writeAsBytes(payload, flush: true);
    downloadedShas.add(sha256Hex.toLowerCase());
    onProgress?.call(1.0);
    return sha256.convert(payload).toString().toLowerCase();
  }
}

Track _makeTrack({
  required String sha256,
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  String ext = '.mp3',
  String originalFilename = 'song.mp3',
  int trackNumber = 1,
  int fileSize = 100,
}) {
  return Track(
    sha256: sha256,
    ext: ext,
    originalFilename: originalFilename,
    title: title,
    artist: artist,
    album: album,
    trackNumber: trackNumber,
    durationMs: 120000,
    fileSize: fileSize,
    uploadedBy: 'alice',
    uploaders: const ['alice'],
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('DownloadService', () {
    test('downloads sequentially, skips already-local tracks, and handles collisions', () async {
      final tempDir = await Directory.systemTemp.createTemp('dropdeck_dl_svc_');
      addTearDown(() => tempDir.delete(recursive: true));

      final bytes1 = utf8.encode('mp3-track-one');
      final sha1 = sha256.convert(bytes1).toString().toLowerCase();
      final bytes2 = utf8.encode('mp3-track-two');
      final sha2 = sha256.convert(bytes2).toString().toLowerCase();
      final bytes3 = utf8.encode('mp3-track-three-collision');
      final sha3 = sha256.convert(bytes3).toString().toLowerCase();

      final client = _FakeDownloadClient(
        payloadsBySha: {
          sha1: bytes1,
          sha2: bytes2,
          sha3: bytes3,
        },
      );
      final service = DownloadService(client);
      addTearDown(service.dispose);

      // Pre-create a colliding file with different bytes at track 3's target path.
      final collisionPath = p.join(
        tempDir.path,
        'Artist',
        'Album',
        'shared_name.mp3',
      );
      await File(collisionPath).parent.create(recursive: true);
      await File(collisionPath).writeAsBytes(utf8.encode('unrelated-audio'));

      final t1 = _makeTrack(
        sha256: sha1,
        title: 'One',
        originalFilename: 'one.mp3',
      );
      final t2 = _makeTrack(
        sha256: sha2,
        title: 'Two',
        originalFilename: 'two.mp3',
      );
      final t3 = _makeTrack(
        sha256: sha3,
        title: 'Three',
        originalFilename: 'shared_name.mp3',
      );

      final savedPaths = <String, String>{};
      final res = service.enqueueTracks(
        [t1, t2, t3],
        targetDir: tempDir.path,
        isAlreadyLocal: (sha) => sha == sha1,
        onTrackDownloaded: (track, path, verifiedSha) async {
          savedPaths[verifiedSha] = path;
        },
      );

      expect(res.alreadyLocal, 1);
      expect(res.queued, 2);

      // Wait for queue to finish
      while (service.isDownloading) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(client.downloadedShas, [sha2, sha3]);
      expect(service.completedCount, 2);
      expect(service.errorCount, 0);
      expect(savedPaths[sha2], endsWith(p.join('Artist', 'Album', 'two.mp3')));
      expect(
        savedPaths[sha3],
        endsWith(p.join('Artist', 'Album', 'shared_name (2).mp3')),
      );
      expect(await File(savedPaths[sha3]!).readAsBytes(), bytes3);
    });

    test('reuses existing file on disk when SHA-256 already matches without re-downloading', () async {
      final tempDir = await Directory.systemTemp.createTemp('dropdeck_dl_reuse_');
      addTearDown(() => tempDir.delete(recursive: true));

      final bytes = utf8.encode('existing-identical-track');
      final sha = sha256.convert(bytes).toString().toLowerCase();
      final client = _FakeDownloadClient(payloadsBySha: {sha: bytes});
      final service = DownloadService(client);
      addTearDown(service.dispose);

      final track = _makeTrack(
        sha256: sha,
        artist: 'Bad:Artist?',
        album: 'Live/Album*',
        originalFilename: 'track:01.mp3',
      );
      final expectedPath = DownloadService.buildDestinationPath(tempDir.path, track);
      await File(expectedPath).parent.create(recursive: true);
      await File(expectedPath).writeAsBytes(bytes);

      String? callbackPath;
      final res = service.enqueueTracks(
        [track],
        targetDir: tempDir.path,
        isAlreadyLocal: (_) => false,
        onTrackDownloaded: (_, path, __) async {
          callbackPath = path;
        },
      );
      expect(res.queued, 1);

      while (service.isDownloading) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(client.downloadedShas, isEmpty);
      expect(callbackPath, expectedPath);
      expect(service.itemForSha(sha)?.status, DownloadStatus.completed);
    });

    test('cancels active and pending downloads cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('dropdeck_dl_cancel_');
      addTearDown(() => tempDir.delete(recursive: true));

      final gate = Completer<void>();
      final client = _FakeDownloadClient()..pauseNextDownload = gate;
      final service = DownloadService(client);
      addTearDown(service.dispose);

      final t1 = _makeTrack(sha256: 'a'.padRight(64, '1'), originalFilename: 'a.mp3');
      final t2 = _makeTrack(sha256: 'b'.padRight(64, '2'), originalFilename: 'b.mp3');

      service.enqueueTracks(
        [t1, t2],
        targetDir: tempDir.path,
        isAlreadyLocal: (_) => false,
      );

      // Give microtask a chance to enter t1
      await Future<void>.delayed(const Duration(milliseconds: 10));
      service.cancelAll();
      gate.complete();

      while (service.isDownloading) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(client.downloadedShas, isEmpty);
      expect(service.itemForSha(t1.sha256)?.status, DownloadStatus.cancelled);
      expect(service.itemForSha(t2.sha256)?.status, DownloadStatus.cancelled);
    });
  });

  group('Controller download + zero-duplication invariant', () {
    test('downloaded file preserves SHA-256, flips to localAndRemote, and is never duplicated across scans', () async {
      final tempDir = await Directory.systemTemp.createTemp('dropdeck_ctrl_dl_');
      addTearDown(() => tempDir.delete(recursive: true));

      // Valid minimal untagged MP3 header + audio payload
      final mp3Bytes = <int>[0xFF, 0xFB, 0x90, 0x64, ...utf8.encode('payload-bytes-12345')];
      final expectedSha = sha256.convert(mp3Bytes).toString().toLowerCase();

      final dlClient = _FakeDownloadClient(payloadsBySha: {expectedSha: mp3Bytes});
      final controller = DropDeckController(
        downloadClient: dlClient,
        localEngine: NoopLocalPlaybackEngine(),
      )
        ..connected = true
        ..settings = ConnectionSettings(
          baseUrl: 'http://localhost:8877',
          username: 'alice',
          token: 'tok',
          downloadFolder: tempDir.path,
        );
      addTearDown(controller.dispose);

      final remoteTrack = _makeTrack(
        sha256: expectedSha,
        title: 'Cloud Jam',
        artist: 'Neon Artist',
        album: 'Midnight',
        originalFilename: 'cloud_jam.mp3',
        fileSize: mp3Bytes.length,
      );
      controller.remoteTracks = [remoteTrack];

      // Initially remoteOnly
      expect(controller.buildLibraryTracks().length, 1);
      expect(
        controller.buildLibraryTracks().first.presence,
        TrackPresence.remoteOnly,
      );

      final res = await controller.downloadTracks([remoteTrack]);
      expect(res.error, isNull);
      expect(res.queued, 1);
      expect(res.alreadyLocal, 0);

      while (controller.downloadService.isDownloading) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Immediately after download: exact SHA preserved, 1 unified track, localAndRemote
      expect(controller.isTrackDownloaded(expectedSha), isTrue);
      final afterDownload = controller.buildLibraryTracks();
      expect(afterDownload.length, 1);
      expect(afterDownload.first.presence, TrackPresence.localAndRemote);
      expect(afterDownload.first.remoteTrack?.sha256, expectedSha);
      final savedFile = File(afterDownload.first.localTrack!.filePath);
      expect(await savedFile.exists(), isTrue);
      expect(
        sha256.convert(await savedFile.readAsBytes()).toString().toLowerCase(),
        expectedSha,
      );

      // Re-scanning the download directory must NOT duplicate the track
      final scanResult = await controller.localLibrary.scan(
        customFolders: [tempDir.path],
        includeDefaults: false,
        requestPermissions: false,
      );
      controller.localTracks = scanResult.tracks;
      final afterRescan = controller.buildLibraryTracks();
      expect(afterRescan.length, 1);
      expect(afterRescan.first.presence, TrackPresence.localAndRemote);

      // Subsequent download request skips it as alreadyLocal
      final res2 = await controller.downloadTracks([remoteTrack]);
      expect(res2.queued, 0);
      expect(res2.alreadyLocal, 1);
    });
  });
}
