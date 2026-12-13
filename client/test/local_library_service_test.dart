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

      // Supported OGG file
      final oggFile = File(p.join(tempDir.path, 'ambient.ogg'));
      await oggFile.writeAsBytes([0x4F, 0x67, 0x67, 0x53, 0x00]);

      // Non-audio file should be ignored
      final txtFile = File(p.join(tempDir.path, 'notes.txt'));
      await txtFile.writeAsString('ignore me');

      final service = LocalLibraryService();
      final result = await service.scan(
        customFolders: [tempDir.path],
        includeDefaults: false,
        requestPermissions: false,
      );

      expect(result.permissionDenied, isFalse);
      expect(result.tracks.length, 2);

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
  });
}
