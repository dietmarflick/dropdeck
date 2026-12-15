import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/library/local_library_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('LocalLibraryScreen declutters top bar, keeps RefreshIndicator, and opens Track Context Sheet',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    const track = LocalTrack(
      filePath: '/music/test_album/01_song.mp3',
      filename: '01_song.mp3',
      ext: '.mp3',
      fileSize: 4 * 1024 * 1024,
      tagTitle: 'Decluttered Song',
      tagArtist: 'Artist One',
      tagAlbum: 'Album One',
      trackNumber: 1,
      durationMs: 205000,
    );
    controller.localTracks = [track];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LocalLibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    // Gapless chip, folder icon, and refresh button are removed from top controls.
    expect(find.byType(FilterChip), findsNothing);
    expect(find.byIcon(Icons.folder_open), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);

    // Local / Remote SegmentedButton switches target.
    expect(find.byType(SegmentedButton<PlaybackTarget>), findsOneWidget);
    await tester.tap(find.text('Remote'));
    await tester.pumpAndSettle();
    expect(controller.playbackTarget, PlaybackTarget.remote);
    await tester.tap(find.text('Local'));
    await tester.pumpAndSettle();
    expect(controller.playbackTarget, PlaybackTarget.local);

    // Pull-to-refresh is present across Tracks, Artists, and Albums tabs.
    expect(find.byType(RefreshIndicator), findsOneWidget);
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(find.byType(RefreshIndicator), findsOneWidget);
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    expect(find.byType(RefreshIndicator), findsOneWidget);

    // Back to Tracks and open unified Track Context Bottom Sheet.
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Track options'));
    await tester.pumpAndSettle();

    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Play Next'), findsOneWidget);
    expect(find.text('Add to Queue'), findsOneWidget);
    expect(find.text('Star'), findsOneWidget);
    expect(find.text('Track Info'), findsOneWidget);

    // Expand Track Info metadata.
    await tester.tap(find.text('Track Info'));
    await tester.pumpAndSettle();
    expect(find.text('01_song.mp3'), findsOneWidget);
    expect(find.text('4.0 MB'), findsOneWidget);

    // Star track inside bottom sheet.
    await tester.tap(find.text('Star'));
    await tester.pumpAndSettle();
    expect(find.text('Unstar'), findsOneWidget);
    expect(controller.starredLocalPaths, contains(track.filePath));
  });

  testWidgets('LocalLibraryScreen empty state keeps RefreshIndicator for pull-to-refresh',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LocalLibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.text('Manage Music Folders'), findsOneWidget);
  });
}
