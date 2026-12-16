import 'package:dropdeck_client/app.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/cd/cd_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('HomeShell hides Remote tab, shows Radio/Playlists/CD only when connected, and falls back safely', (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    await tester.pumpWidget(DropDeckApp(controller: controller));
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Remote'), findsNothing);
    expect(find.text('CD'), findsNothing);
    expect(find.text('Radio'), findsNothing);
    expect(find.text('Playlists'), findsNothing);

    // Connect and insert CD.
    controller.connected = true;
    controller.cdState = const CdState(
      driveAvailable: true,
      discPresent: true,
      discId: 'disc1',
      status: 'ready',
      metadataStatus: 'not_found',
      ffmpegAvailable: true,
      tracks: [
        CdTrack(number: 1, title: 'Track 1', durationMs: 180000),
      ],
    );
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.notifyListeners();
    await tester.pump();

    expect(find.text('Remote'), findsNothing);
    expect(find.text('CD'), findsOneWidget);
    expect(find.text('Radio'), findsOneWidget);
    expect(find.text('Playlists'), findsOneWidget);

    // Navigate to CD tab, then eject disc -> falls back safely without RangeError.
    await tester.tap(find.text('CD'));
    await tester.pumpAndSettle();
    expect(find.text('Play CD'), findsOneWidget);

    controller.cdState = const CdState(driveAvailable: true, discPresent: false, status: 'empty');
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('CD'), findsNothing);
    expect(find.text('Play CD'), findsNothing);
    expect(find.text('Radio'), findsOneWidget);
    expect(find.text('Playlists'), findsOneWidget);

    // Disconnect -> Radio and Playlists hide too.
    controller.connected = false;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Radio'), findsNothing);
    expect(find.text('Playlists'), findsNothing);
  });

  testWidgets('CdScreen prompts for Artist and Album when metadata is not found and pre-fills tag', (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine())
      ..connected = true
      ..cdSettings = const CdImportSettings(format: 'opus', bitrateKbps: 160, tag: 'CD-Import', ffmpegAvailable: true)
      ..cdState = const CdState(
        driveAvailable: true,
        discPresent: true,
        discId: 'disc2',
        status: 'ready',
        metadataStatus: 'not_found',
        ffmpegAvailable: true,
        tracks: [
          CdTrack(number: 1, title: 'Track 1', durationMs: 120000),
          CdTrack(number: 2, title: 'Track 2', durationMs: 150000),
        ],
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: CdScreen(controller: controller)),
      ),
    );

    expect(find.text('01. Track 1'), findsOneWidget);
    expect(find.text('02. Track 2'), findsOneWidget);

    await tester.tap(find.text('Import All'));
    await tester.pumpAndSettle();

    expect(find.text('Import 2 Tracks to Library'), findsOneWidget);
    expect(find.text('CD-Import'), findsOneWidget);
    expect(find.text('Encoding: OPUS • 160 kbps'), findsOneWidget);

    // Submitting without Artist/Album triggers validation errors.
    await tester.tap(find.text('Start Import'));
    await tester.pumpAndSettle();
    expect(find.text('Artist is required'), findsOneWidget);
    expect(find.text('Album is required'), findsOneWidget);
  });

  testWidgets('CdScreen displays live import progress card', (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine())
      ..connected = true
      ..cdState = const CdState(
        driveAvailable: true,
        discPresent: true,
        discId: 'disc3',
        status: 'ready',
        metadataStatus: 'found',
        artist: 'Artist',
        album: 'Album',
        ffmpegAvailable: true,
        tracks: [
          CdTrack(number: 1, title: 'Song One', durationMs: 120000),
        ],
        importJob: CdImportJob(
          active: true,
          discId: 'disc3',
          totalTracks: 1,
          completedTracks: 0,
          currentTrack: 1,
          currentTitle: 'Song One',
          phase: 'reading',
          trackProgress: 0.5,
          overallProgress: 0.5,
        ),
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: CdScreen(controller: controller)),
      ),
    );

    expect(find.text('Importing 1 of 1: Song One'), findsOneWidget);
    expect(find.text('Phase: reading (50%)'), findsOneWidget);
  });

  testWidgets('CdScreen Reset Names resets metadata to default numbered tracks', (tester) async {
    final controller = _FakeResetCdController()
      ..connected = true
      ..cdState = const CdState(
        driveAvailable: true,
        discPresent: true,
        discId: 'disc4',
        status: 'ready',
        metadataStatus: 'found',
        artist: 'Wrong Artist',
        album: 'Completely Wrong Album',
        year: '2011',
        selectedReleaseId: 'rel-wrong',
        ffmpegAvailable: true,
        tracks: [
          CdTrack(number: 1, title: 'Bogus Track One', artist: 'Wrong Artist', durationMs: 120000),
          CdTrack(number: 2, title: 'Bogus Track Two', artist: 'Wrong Artist', durationMs: 150000),
        ],
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: AnimatedBuilder(
            animation: controller,
            builder: (_, __) => CdScreen(controller: controller),
          ),
        ),
      ),
    );

    expect(find.text('Completely Wrong Album'), findsOneWidget);
    expect(find.text('01. Bogus Track One'), findsOneWidget);
    expect(find.text('02. Bogus Track Two'), findsOneWidget);
    expect(find.text('Reset Names'), findsOneWidget);

    await tester.tap(find.text('Reset Names'));
    await tester.pumpAndSettle();

    expect(controller.resetCalled, isTrue);
    expect(find.text('Audio CD'), findsOneWidget);
    expect(find.text('01. Track 1'), findsOneWidget);
    expect(find.text('02. Track 2'), findsOneWidget);
    expect(find.text('Reset Names'), findsNothing);
  });
}

class _FakeResetCdController extends DropDeckController {
  bool resetCalled = false;

  _FakeResetCdController() : super(localEngine: NoopLocalPlaybackEngine());

  @override
  Future<void> resetCdMetadata() async {
    resetCalled = true;
    cdState = CdState(
      driveAvailable: cdState.driveAvailable,
      device: cdState.device,
      discPresent: cdState.discPresent,
      discId: cdState.discId,
      status: cdState.status,
      metadataStatus: 'not_found',
      ffmpegAvailable: cdState.ffmpegAvailable,
      tracks: cdState.tracks
          .map(
            (t) => CdTrack(
              number: t.number,
              title: 'Track ${t.number}',
              artist: '',
              durationMs: t.durationMs,
              imported: t.imported,
              importedSha256: t.importedSha256,
            ),
          )
          .toList(),
    );
    notifyListeners();
  }
}
