import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/player/lyrics_view.dart';
import 'package:dropdeck_client/features/player/now_playing_screen.dart';
import 'package:dropdeck_client/widgets/cover_art.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('NowPlayingScreen toggles between cover art and synced lyrics and supports tap-to-seek',
      (tester) async {
    final engine = NoopLocalPlaybackEngine();
    final controller = DropDeckController(
      localEngine: engine,
      lyricsFetcher: (track, {bool refresh = false}) async {
        return TrackLyrics(
          sha256: track.sha256,
          syncedLyrics: '[00:05.00] First lyric line\n[00:15.00] Second lyric line',
          plainLyrics: 'First lyric line\nSecond lyric line',
          source: 'lrclib',
          status: 'found',
        );
      },
    );
    addTearDown(controller.dispose);

    const track = LocalTrack(
      filePath: '/music/song.mp3',
      filename: 'song.mp3',
      ext: '.mp3',
      fileSize: 1024,
      tagTitle: 'Test Song',
      tagArtist: 'Test Artist',
      tagAlbum: 'Test Album',
      durationMs: 180000,
    );
    await controller.playLocalTrack(track);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: NowPlayingScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    // Initially shows cover art and not LyricsView.
    expect(find.byType(CoverArtWidget), findsOneWidget);
    expect(find.byType(LyricsView), findsNothing);

    // Switch to lyrics view via AppBar button.
    await tester.tap(find.byTooltip('Show lyrics'));
    await tester.pumpAndSettle();

    expect(find.byType(LyricsView), findsOneWidget);
    expect(find.text('First lyric line'), findsOneWidget);
    expect(find.text('Second lyric line'), findsOneWidget);

    // Advance playback position to 16s and verify active line style updates.
    await controller.seek(16000);
    await tester.pumpAndSettle();

    final firstText = tester.widget<AnimatedDefaultTextStyle>(
      find
          .ancestor(
            of: find.text('First lyric line'),
            matching: find.byType(AnimatedDefaultTextStyle),
          )
          .first,
    );
    final secondText = tester.widget<AnimatedDefaultTextStyle>(
      find
          .ancestor(
            of: find.text('Second lyric line'),
            matching: find.byType(AnimatedDefaultTextStyle),
          )
          .first,
    );
    expect(firstText.style.fontWeight, FontWeight.w500);
    expect(secondText.style.fontWeight, FontWeight.w700);

    // Tap first lyric line to seek back to 5000ms.
    await tester.tap(find.text('First lyric line'));
    await tester.pumpAndSettle();
    expect(controller.playerState.positionMs, 5000);

    // Toggle back to cover art.
    await tester.tap(find.byTooltip('Show cover art'));
    await tester.pumpAndSettle();
    expect(find.byType(CoverArtWidget), findsOneWidget);
    expect(find.byType(LyricsView), findsNothing);
  });
}
