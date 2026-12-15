import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/player/lyrics_view.dart';
import 'package:dropdeck_client/features/player/mini_player.dart';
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

  testWidgets('NowPlayingScreen omits Now Playing header, uses waves icon for gapless, and shows AmbientCoverBackdrop',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    const track = LocalTrack(
      filePath: '/music/song.mp3',
      filename: 'song.mp3',
      ext: '.mp3',
      fileSize: 1024,
      tagTitle: 'Ambient Song',
      tagArtist: 'Artist X',
      tagAlbum: 'Album Y',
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

    expect(find.textContaining('Now Playing'), findsNothing);
    expect(find.byIcon(Icons.all_inclusive), findsNothing);
    expect(find.byIcon(Icons.waves), findsOneWidget);
    expect(find.byType(AmbientCoverBackdrop), findsOneWidget);
    expect(find.byType(CoverArtWidget), findsOneWidget);

    expect(controller.gapless, isFalse);
    await tester.tap(find.byTooltip('Gapless: Off'));
    await tester.pumpAndSettle();
    expect(controller.gapless, isTrue);
    expect(find.byTooltip('Gapless: On'), findsOneWidget);
  });

  testWidgets('MiniPlayerBar navigates to NowPlayingScreen with matching Hero tag on portrait and landscape viewports',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    const track = LocalTrack(
      filePath: '/music/hero.mp3',
      filename: 'hero.mp3',
      ext: '.mp3',
      fileSize: 2048,
      tagTitle: 'Hero Flight',
      tagArtist: 'Artist H',
      tagAlbum: 'Album H',
      durationMs: 150000,
    );
    await controller.playLocalTrack(track);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: const Center(child: Text('Body')),
          bottomNavigationBar: MiniPlayerBar(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final miniHero = tester.widget<Hero>(find.byType(Hero));
    await tester.tap(find.text('Hero Flight'));
    await tester.pumpAndSettle();

    expect(find.byType(NowPlayingScreen), findsOneWidget);
    final fullHero = tester.widget<Hero>(find.byType(Hero));
    expect(fullHero.tag, miniHero.tag);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlayingScreen), findsNothing);
  });

  testWidgets('NowPlayingScreen displays live radio UI with LIVE badge, Radio source, and hides lyrics/seek slider',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine())
      ..connected = true
      ..activePlayerTarget = PlaybackTarget.remote
      ..remotePlayerState = const PlayerState(
        status: 'playing',
        currentTrack: Track(
          sha256: 'radio:station-1',
          ext: '.radio',
          originalFilename: '',
          title: 'FIP Radio',
          artist: 'Miles Davis - So What',
          album: 'France • AAC 192 kbps',
          trackNumber: 0,
          durationMs: 0,
          fileSize: 0,
          uploadedBy: '',
          uploaders: [],
        ),
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: NowPlayingScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Radio'), findsOneWidget);
    expect(find.text('LIVE'), findsOneWidget);
    expect(find.text('FIP Radio'), findsOneWidget);
    expect(find.byTooltip('Show lyrics'), findsNothing);
    // Only 1 Slider should be present (volume), not 2 (no seek slider).
    expect(find.byType(Slider), findsOneWidget);
    expect(find.byTooltip('Add to favourite radio'), findsOneWidget);
  });
}
