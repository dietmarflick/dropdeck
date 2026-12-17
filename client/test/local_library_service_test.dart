import 'dart:io';

import 'package:dropdeck_client/core/local_library_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('LocalLibraryService', () {
    test('discovers nested audio files including untagged MP3s and ignores non-audio', () async {
      final tempDir = await Directory.systemTemp.createTemp('dropdeck_local_scan_');
      addTearDown(() => tempDir.delete(recursive: true));

      final subDir = Directory(p.join(tempDir.path, 'Mix'));
      await subDir.create(recursive: true);

      // Untagged MP3 (raw header bytes, no ID3 tags)
      final mp3File = File(p.join(subDir.path, 'untagged_jam.mp3'));
      await mp3File.writeAsBytes([0xFF, 0xFB, 0x90, 0x64, 0x00, 0x00]);

      // Supported OGG, OPUS, M4A files
      final oggFile = File(p.join(tempDir.path, 'ambient.ogg'));
      await oggFile.writeAsBytes([0x4F, 0x67, 0x67, 0x53, 0x00]);
      final opusFile = File(p.join(tempDir.path, 'cd_rip.opus'));
      await opusFile.writeAsBytes([0x4F, 0x67, 0x67, 0x53, 0x00]);
      final m4aFile = File(p.join(tempDir.path, 'aac_track.m4a'));
      await m4aFile.writeAsBytes([0x00, 0x00, 0x00, 0x18]);

      // WAV and non-audio files should be ignored
      final wavFile = File(p.join(tempDir.path, 'uncompressed.wav'));
      await wavFile.writeAsBytes([0x52, 0x49, 0x46, 0x46]);
      final txtFile = File(p.join(tempDir.path, 'notes.txt'));
      await txtFile.writeAsString('ignore me');

      final service = LocalLibraryService();
      final result = await service.scan(
        customFolders: [tempDir.path],
        includeDefaults: false,
        requestPermissions: false,
      );

      expect(result.permissionDenied, isFalse);
      expect(result.tracks.length, 4);
      expect(result.tracks.any((t) => t.ext == '.wav'), isFalse);
      expect(result.tracks.any((t) => t.ext == '.opus'), isTrue);
      expect(result.tracks.any((t) => t.ext == '.m4a'), isTrue);

      final mp3 = result.tracks.firstWhere((t) => t.filename == 'untagged_jam.mp3');
      expect(mp3.hasMetadata, isFalse);
      expect(mp3.title, 'untagged_jam.mp3');

      final filtered = LocalLibraryService.filterTracks(result.tracks, 'untagged_jam');
      expect(filtered.length, 1);
      expect(filtered.first.filePath, mp3.filePath);
    });

    test('groupAlbums keeps multi-artist compilation together and separates by albumArtist', () {
      const tracks = [
        LocalTrack(
          filePath: '/music/c2.mp3',
          filename: 'c2.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'Track Two',
          tagArtist: 'Artist B',
          tagAlbum: 'Summer Hits',
          trackNumber: 2,
        ),
        LocalTrack(
          filePath: '/music/c1.mp3',
          filename: 'c1.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'Track One',
          tagArtist: 'Artist A',
          tagAlbum: 'summer hits',
          trackNumber: 1,
        ),
        LocalTrack(
          filePath: '/music/g1.mp3',
          filename: 'g1.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'Bohemian',
          tagArtist: 'Queen',
          tagAlbum: 'Greatest Hits',
          tagAlbumArtist: 'Queen',
          trackNumber: 1,
        ),
        LocalTrack(
          filePath: '/music/g2.mp3',
          filename: 'g2.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'Everlong',
          tagArtist: 'Foo Fighters',
          tagAlbum: 'Greatest Hits',
          tagAlbumArtist: 'Foo Fighters',
          trackNumber: 1,
        ),
        LocalTrack(
          filePath: '/music/d1.mp3',
          filename: 'd1.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'One More Time',
          tagArtist: 'Daft Punk',
          tagAlbum: 'Discovery',
          trackNumber: 1,
        ),
        LocalTrack(
          filePath: '/music/d2.mp3',
          filename: 'd2.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'Aerodynamic',
          tagArtist: 'daft punk ',
          tagAlbum: 'Discovery',
          trackNumber: 2,
        ),
      ];

      final albums = LocalLibraryService.groupAlbums(tracks);
      expect(albums.length, 4);

      final summer = albums.firstWhere((a) => a.album.toLowerCase() == 'summer hits');
      expect(summer.trackCount, 2);
      expect(summer.artist, 'Various Artists');
      expect(summer.tracks.map((t) => t.trackNumber), [1, 2]);

      final discovery = albums.firstWhere((a) => a.album == 'Discovery');
      expect(discovery.trackCount, 2);
      expect(discovery.artist, 'Daft Punk');
    });

    test('mergeLibraryTracks deduplicates by SHA-256 and applies Off / My music filter', () {
      final sharedSha = 'a'.padRight(64, '0');
      final aliceRemoteSha = 'b'.padRight(64, '0');
      final bobRemoteSha = 'c'.padRight(64, '0');

      const localShared = LocalTrack(
        filePath: '/music/shared.mp3',
        filename: 'shared.mp3',
        ext: '.mp3',
        fileSize: 100,
        tagTitle: 'Shared Track',
      );
      const localOnly = LocalTrack(
        filePath: '/music/local.opus',
        filename: 'local.opus',
        ext: '.opus',
        fileSize: 200,
        tagTitle: 'Local Only Track',
      );
      const localWav = LocalTrack(
        filePath: '/music/skip.wav',
        filename: 'skip.wav',
        ext: '.wav',
        fileSize: 900,
        tagTitle: 'Ignored Wav',
      );

      final remoteShared = Track(
        sha256: sharedSha,
        ext: '.mp3',
        originalFilename: 'shared.mp3',
        title: 'Shared Track',
        artist: 'Artist',
        album: 'Album',
        trackNumber: 1,
        durationMs: 1000,
        fileSize: 100,
        uploadedBy: 'bob',
        uploaders: const ['bob', 'alice'],
      );
      final remoteAlice = Track(
        sha256: aliceRemoteSha,
        ext: '.m4a',
        originalFilename: 'alice.m4a',
        title: 'Alice Remote',
        artist: 'Alice',
        album: 'Album',
        trackNumber: 2,
        durationMs: 1000,
        fileSize: 120,
        uploadedBy: 'alice',
        uploaders: const ['alice'],
      );
      final remoteBob = Track(
        sha256: bobRemoteSha,
        ext: '.flac',
        originalFilename: 'bob.flac',
        title: 'Bob Remote',
        artist: 'Bob',
        album: 'Album',
        trackNumber: 3,
        durationMs: 1000,
        fileSize: 300,
        uploadedBy: 'bob',
        uploaders: const ['bob'],
      );

      // Disconnected: only supported local tracks.
      final offline = LocalLibraryService.mergeLibraryTracks(
        localTracks: const [localShared, localOnly, localWav],
        remoteTracks: [remoteShared, remoteAlice, remoteBob],
        localShaByPath: {'/music/shared.mp3': sharedSha},
        connected: false,
        filter: LibraryFilter.off,
        currentUsername: 'alice',
      );
      expect(offline.map((t) => t.title).toList(), ['Local Only Track', 'Shared Track']);
      expect(offline.every((t) => t.presence == TrackPresence.localOnly), isTrue);

      // Connected + Off: deduplicated + all remote tracks.
      final allOnline = LocalLibraryService.mergeLibraryTracks(
        localTracks: const [localShared, localOnly, localWav],
        remoteTracks: [remoteShared, remoteAlice, remoteBob],
        localShaByPath: {'/music/shared.mp3': sharedSha},
        connected: true,
        filter: LibraryFilter.off,
        currentUsername: 'alice',
      );
      expect(
        allOnline.map((t) => t.title).toList(),
        ['Alice Remote', 'Bob Remote', 'Local Only Track', 'Shared Track'],
      );
      expect(
        allOnline.firstWhere((t) => t.title == 'Shared Track').presence,
        TrackPresence.localAndRemote,
      );
      expect(
        allOnline.firstWhere((t) => t.title == 'Bob Remote').presence,
        TrackPresence.remoteOnly,
      );

      // Connected + My music: keeps all local tracks + only Alice's remote tracks.
      final myMusic = LocalLibraryService.mergeLibraryTracks(
        localTracks: const [localShared, localOnly, localWav],
        remoteTracks: [remoteShared, remoteAlice, remoteBob],
        localShaByPath: {'/music/shared.mp3': sharedSha},
        connected: true,
        filter: LibraryFilter.myMusic,
        currentUsername: 'alice',
      );
      expect(
        myMusic.map((t) => t.title).toList(),
        ['Alice Remote', 'Local Only Track', 'Shared Track'],
      );
    });

    test('mergeLibraryTracks deduplicates duplicate local files sharing the same SHA-256', () {
      final dupSha = 'd'.padRight(64, '0');
      const localOne = LocalTrack(
        filePath: '/music/copy_one.mp3',
        filename: 'copy_one.mp3',
        ext: '.mp3',
        fileSize: 100,
        tagTitle: 'Duplicate Song',
      );
      const localTwo = LocalTrack(
        filePath: '/downloads/copy_two.mp3',
        filename: 'copy_two.mp3',
        ext: '.mp3',
        fileSize: 100,
        tagTitle: 'Duplicate Song',
      );

      final offline = LocalLibraryService.mergeLibraryTracks(
        localTracks: const [localOne, localTwo],
        remoteTracks: const [],
        localShaByPath: {
          localOne.filePath: dupSha,
          localTwo.filePath: dupSha,
        },
        connected: false,
        filter: LibraryFilter.off,
        currentUsername: 'alice',
      );
      expect(offline.length, 1);

      final remoteTrack = Track(
        sha256: dupSha,
        ext: '.mp3',
        originalFilename: 'copy_one.mp3',
        title: 'Duplicate Song',
        artist: 'Artist',
        album: 'Album',
        trackNumber: 1,
        durationMs: 1000,
        fileSize: 100,
        uploadedBy: 'alice',
        uploaders: const ['alice'],
      );
      final online = LocalLibraryService.mergeLibraryTracks(
        localTracks: const [localOne, localTwo],
        remoteTracks: [remoteTrack],
        localShaByPath: {
          localOne.filePath: dupSha,
          localTwo.filePath: dupSha,
        },
        connected: true,
        filter: LibraryFilter.off,
        currentUsername: 'alice',
      );
      expect(online.length, 1);
      expect(online.first.presence, TrackPresence.localAndRemote);
    });
  });
}
