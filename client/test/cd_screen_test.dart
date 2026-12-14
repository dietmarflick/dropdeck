import 'package:dropdeck_client/app.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/cd/cd_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('HomeShell shows CD tab only when connected and disc is present', (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    await tester.pumpWidget(DropDeckApp(controller: controller));
    expect(find.text('CD'), findsNothing);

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

    expect(find.text('CD'), findsOneWidget);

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
}
