import 'package:dropdeck_client/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CD models', () {
    test('Track parses comment and CD virtual IDs', () {
      final t = Track.fromJson({
        'sha256': 'cd:disc123:03',
        'ext': '.cdda',
        'title': 'Track 3',
        'artist': 'Artist',
        'album': 'Album',
        'comment': 'CD-Import',
        'track_number': 3,
      });

      expect(t.comment, 'CD-Import');
      expect(t.isCdTrack, isTrue);
      expect(t.cdDiscId, 'disc123');
    });

    test('CdState.fromJson parses tracks, releases, and import job', () {
      final st = CdState.fromJson({
        'drive_available': true,
        'device': '/dev/sr0',
        'disc_present': true,
        'disc_id': 'abcXYZ',
        'status': 'ready',
        'metadata_status': 'found',
        'artist': 'The Band',
        'album': 'Live',
        'year': '2024',
        'selected_release_id': 'rel-1',
        'has_cover': true,
        'ffmpeg_available': true,
        'releases': [
          {'id': 'rel-1', 'title': 'Live', 'artist': 'The Band', 'date': '2024', 'country': 'US'},
        ],
        'tracks': [
          {'number': 1, 'title': 'Intro', 'artist': 'The Band', 'duration_ms': 120000, 'imported': true, 'imported_sha256': 'deadbeef'},
          {'number': 2, 'title': 'Main', 'artist': 'The Band', 'duration_ms': 240000},
        ],
        'import_job': {
          'active': true,
          'disc_id': 'abcXYZ',
          'total_tracks': 2,
          'completed_tracks': 1,
          'current_track': 2,
          'current_title': 'Main',
          'phase': 'reading',
          'track_progress': 0.5,
          'overall_progress': 0.75,
        },
      });

      expect(st.driveAvailable, isTrue);
      expect(st.discPresent, isTrue);
      expect(st.discId, 'abcXYZ');
      expect(st.releases.length, 1);
      expect(st.tracks.length, 2);
      expect(st.tracks.first.imported, isTrue);
      expect(st.importJob?.active, isTrue);
      expect(st.importJob?.overallProgress, 0.75);
    });

    test('CdImportSettings round-trips JSON', () {
      const s = CdImportSettings(
        format: 'opus',
        bitrateKbps: 160,
        tag: 'CD-Import',
        device: 'auto',
        ffmpegAvailable: true,
      );
      final parsed = CdImportSettings.fromJson({
        ...s.toJson(),
        'ffmpeg_available': true,
      });
      expect(parsed.format, 'opus');
      expect(parsed.bitrateKbps, 160);
      expect(parsed.tag, 'CD-Import');
      expect(parsed.device, 'auto');
      expect(parsed.ffmpegAvailable, isTrue);
    });
  });
}
