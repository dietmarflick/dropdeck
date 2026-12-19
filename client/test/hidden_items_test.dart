import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_library_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/settings/hidden_items_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('HiddenItem normalization and strict album key', () {
    final a1 = HiddenItem.forAlbum(album: '  Shared ', albumArtist: 'Main AA');
    final a2 = HiddenItem.forAlbum(album: 'shared', albumArtist: ' main aa ');
    final a3 = HiddenItem.forAlbum(album: 'shared', albumArtist: '');

    expect(a1.key, equals(a2.key));
    expect(a1.key, isNot(equals(a3.key)));

    final local = HiddenItem.forTrack(localPath: '/music/a.mp3', label: 'A');
    expect(local.isLocalOnly, isTrue);

    final remote = HiddenItem.forTrack(
      sha256: 'a' * 64,
      localPath: '/music/a.mp3',
      label: 'A',
    );
    expect(remote.isLocalOnly, isFalse);

    final roundTripped = HiddenItem.fromJson(a1.toJson());
    expect(roundTripped.kind, HiddenItemKind.album);
    expect(roundTripped.key, a1.key);
    expect(roundTripped.album, 'Shared');
    expect(roundTripped.albumArtist, 'Main AA');
  });

  test('mergeLibraryTracks excludes hidden items unless showHidden is true', () {
    final t1 = const Track(
      sha256: '1111111111111111111111111111111111111111111111111111111111111111',
      ext: '.mp3',
      originalFilename: 'one.mp3',
      title: 'One',
      artist: 'Artist A',
      album: 'Shared',
      albumArtist: 'Main AA',
      trackNumber: 1,
      durationMs: 1000,
      fileSize: 100,
      uploadedBy: 'alice',
      uploaders: ['alice'],
    );
    final t2 = const Track(
      sha256: '2222222222222222222222222222222222222222222222222222222222222222',
      ext: '.mp3',
      originalFilename: 'two.mp3',
      title: 'Two',
      artist: 'Artist B',
      album: 'Shared',
      albumArtist: '',
      trackNumber: 2,
      durationMs: 1000,
      fileSize: 100,
      uploadedBy: 'alice',
      uploaders: ['alice'],
    );

    final hiddenAlbumKey = HiddenItem.albumKey('shared', 'main aa');
    bool isHidden(LibraryTrack t) =>
        HiddenItem.albumKey(t.album, t.albumArtist) == hiddenAlbumKey;

    final filtered = LocalLibraryService.mergeLibraryTracks(
      localTracks: const [],
      remoteTracks: [t1, t2],
      localShaByPath: const {},
      connected: true,
      filter: LibraryFilter.off,
      currentUsername: 'alice',
      showHidden: false,
      isHidden: isHidden,
    );
    expect(filtered.map((t) => t.title).toList(), ['Two']);

    final all = LocalLibraryService.mergeLibraryTracks(
      localTracks: const [],
      remoteTracks: [t1, t2],
      localShaByPath: const {},
      connected: true,
      filter: LibraryFilter.off,
      currentUsername: 'alice',
      showHidden: true,
      isHidden: isHidden,
    );
    expect(all.map((t) => t.title).toList(), ['One', 'Two']);
  });

  testWidgets('HiddenItemsScreen groups rules and unhides items', (tester) async {
    final c = DropDeckController();
    addTearDown(c.dispose);

    final artistRule = await c.hideArtist('Hidden Band');
    await c.hideAlbum(
      LibraryAlbumSummary(
        album: 'Secret Album',
        artist: 'Some Artist',
        tracks: const [],
      ),
    );
    await c.hideTrack(
      const LibraryTrack(
        localTrack: LocalTrack(
          filePath: '/tmp/secret.mp3',
          filename: 'secret.mp3',
          ext: '.mp3',
          fileSize: 100,
          tagTitle: 'Secret Song',
          tagArtist: 'Solo',
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
        home: HiddenItemsScreen(controller: c),
      ),
    );

    expect(find.text('Artists (1)'), findsOneWidget);
    expect(find.text('Albums (1)'), findsOneWidget);
    expect(find.text('Tracks (1)'), findsOneWidget);
    expect(find.text('Hidden Band'), findsOneWidget);
    expect(find.text('Secret Album'), findsOneWidget);
    expect(find.text('Secret Song'), findsOneWidget);
    expect(find.text('Unhide'), findsNWidgets(3));

    // Tap Unhide on the artist rule (first button).
    await tester.tap(find.text('Unhide').first);
    await tester.pumpAndSettle();

    expect(c.isArtistHidden('Hidden Band'), isFalse);
    expect(find.text('Hidden Band'), findsNothing);
    expect(artistRule.kind, HiddenItemKind.artist);
  });
}
