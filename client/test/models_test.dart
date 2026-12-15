import 'package:dropdeck_client/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Track.fromJson', () {
    test('parses complete track payload', () {
      final track = Track.fromJson({
        'sha256': 'abc123',
        'ext': '.flac',
        'original_filename': '01_track.flac',
        'title': 'Hyperballad',
        'artist': 'Björk',
        'album': 'Post',
        'track_number': 2,
        'duration_ms': 321000,
        'file_size': 42000000,
        'uploaded_by': 'alice',
        'uploaders': ['alice', 'bob'],
      });

      expect(track.sha256, 'abc123');
      expect(track.ext, '.flac');
      expect(track.title, 'Hyperballad');
      expect(track.artist, 'Björk');
      expect(track.album, 'Post');
      expect(track.trackNumber, 2);
      expect(track.durationMs, 321000);
      expect(track.uploaders, ['alice', 'bob']);
    });

    test('applies safe defaults for missing fields', () {
      final track = Track.fromJson({});
      expect(track.title, 'Unknown Track');
      expect(track.artist, 'Unknown Artist');
      expect(track.album, 'Unknown Album');
      expect(track.uploaders, isEmpty);
    });
  });

  group('PlayerState.fromJson', () {
    test('parses active playback state and queue', () {
      final state = PlayerState.fromJson({
        'status': 'playing',
        'current_track': {
          'sha256': 'aaa',
          'title': 'One',
          'artist': 'Artist',
          'album': 'Album',
        },
        'position_ms': 15000,
        'duration_ms': 180000,
        'volume': 0.75,
        'shuffle': true,
        'repeat': 'all',
        'gapless': true,
        'queue_index': 0,
        'queue': [
          {'sha256': 'aaa', 'title': 'One'},
          {'sha256': 'bbb', 'title': 'Two'},
        ],
      });

      expect(state.isPlaying, isTrue);
      expect(state.isPaused, isFalse);
      expect(state.currentTrack?.sha256, 'aaa');
      expect(state.positionMs, 15000);
      expect(state.durationMs, 180000);
      expect(state.volume, 0.75);
      expect(state.shuffle, isTrue);
      expect(state.repeat, 'all');
      expect(state.gapless, isTrue);
      expect(state.queue.length, 2);
    });
  });

  group('LocalTrack', () {
    test('falls back to filename when metadata is absent', () {
      const untagged = LocalTrack(
        filePath: '/music/raw_demo.mp3',
        filename: 'raw_demo.mp3',
        ext: '.mp3',
        fileSize: 1024,
      );
      expect(untagged.hasMetadata, isFalse);
      expect(untagged.title, 'raw_demo.mp3');
      expect(untagged.artist, 'Unknown Artist');
      expect(untagged.album, 'Unknown Album');
    });

    test('uses embedded metadata tags when present', () {
      const tagged = LocalTrack(
        filePath: '/music/01.mp3',
        filename: '01.mp3',
        ext: '.mp3',
        fileSize: 2048,
        tagTitle: 'Teardrop',
        tagArtist: 'Massive Attack',
        tagAlbum: 'Mezzanine',
        trackNumber: 3,
      );
      expect(tagged.hasMetadata, isTrue);
      expect(tagged.title, 'Teardrop');
      expect(tagged.artist, 'Massive Attack');
      expect(tagged.album, 'Mezzanine');
    });
  });

  group('formatDurationMs', () {
    test('formats milliseconds as m:ss', () {
      expect(formatDurationMs(0), '0:00');
      expect(formatDurationMs(-500), '0:00');
      expect(formatDurationMs(5000), '0:05');
      expect(formatDurationMs(125000), '2:05');
    });
  });

  group('formatFileSize', () {
    test('formats byte counts cleanly', () {
      expect(formatFileSize(0), '0 B');
      expect(formatFileSize(-10), '0 B');
      expect(formatFileSize(512), '512 B');
      expect(formatFileSize(2048), '2 KB');
      expect(formatFileSize(5 * 1024 * 1024 + 512 * 1024), '5.5 MB');
      expect(formatFileSize(2 * 1024 * 1024 * 1024), '2.00 GB');
    });
  });
}
