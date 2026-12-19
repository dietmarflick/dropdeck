import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('LibraryTrack precedence: override > remote > local', () {
    const local = LocalTrack(
      filePath: '/music/song.mp3',
      filename: 'song.mp3',
      ext: '.mp3',
      fileSize: 100,
      tagTitle: 'Local Title',
      tagArtist: 'Local Artist',
      tagAlbum: 'Local Album',
    );
    const remote = Track(
      sha256: '1111111111111111111111111111111111111111111111111111111111111111',
      ext: '.mp3',
      originalFilename: 'song.mp3',
      title: 'Remote Title',
      artist: 'Remote Artist',
      album: 'Remote Album',
      trackNumber: 1,
      durationMs: 1000,
      fileSize: 100,
      uploadedBy: 'alice',
      uploaders: ['alice'],
    );
    const ov = LocalMetadataOverride(
      title: 'Override Title',
      artist: 'Override Artist',
      album: 'Override Album',
      albumArtist: 'Override AA',
    );

    const synced = LibraryTrack(localTrack: local, remoteTrack: remote);
    expect(synced.title, 'Remote Title');
    expect(synced.artist, 'Remote Artist');
    expect(synced.album, 'Remote Album');

    const overridden = LibraryTrack(localTrack: local, override: ov);
    expect(overridden.title, 'Override Title');
    expect(overridden.artist, 'Override Artist');
    expect(overridden.album, 'Override Album');
    expect(overridden.albumArtist, 'Override AA');
  });

  test('Controller edits and batch-edits local-only track overrides', () async {
    final c = DropDeckController();
    addTearDown(c.dispose);

    const lt = LocalTrack(
      filePath: '/music/a.mp3',
      filename: 'a.mp3',
      ext: '.mp3',
      fileSize: 100,
      tagTitle: 'Original',
      tagArtist: 'Artist A',
      tagAlbum: 'Album A',
    );
    const lib = LibraryTrack(localTrack: lt);

    await c.editTrackMetadata(lib, title: 'Renamed', artist: 'Artist B');
    expect(c.localMetadataOverrides['/music/a.mp3']?.title, 'Renamed');
    expect(c.localMetadataOverrides['/music/a.mp3']?.artist, 'Artist B');

    final res = await c.batchEditTrackMetadata([lib], album: 'Batch Album');
    expect(res.updated, 1);
    expect(res.failed, 0);
    expect(c.localMetadataOverrides['/music/a.mp3']?.title, 'Renamed');
    expect(c.localMetadataOverrides['/music/a.mp3']?.artist, 'Artist B');
    expect(c.localMetadataOverrides['/music/a.mp3']?.album, 'Batch Album');
  });
}
