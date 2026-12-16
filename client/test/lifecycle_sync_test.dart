import 'package:dropdeck_client/app.dart';
import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ResumeFakeApiClient extends ApiClient {
  PlayerState stateToReturn;
  int getPlayerStateCalls = 0;
  int listPlaylistsCalls = 0;

  _ResumeFakeApiClient({required this.stateToReturn})
      : super(baseUrl: 'http://localhost:8877', token: 'tok', username: 'alice');

  @override
  Future<PlayerState> getPlayerState() async {
    getPlayerStateCalls++;
    return stateToReturn;
  }

  @override
  Future<List<Track>> listStarredTracks() async => const [];

  @override
  Future<List<RadioStation>> listRadioFavorites() async => const [];

  @override
  Future<List<PlaylistSummary>> listPlaylists({String q = ''}) async {
    listPlaylistsCalls++;
    return const [
      PlaylistSummary(id: 'p1', username: 'alice', name: 'Saved Mix', trackCount: 3),
    ];
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('handleAppResumed syncs active remote playback target when backend is playing', () async {
    const radioTrack = Track(
      sha256: 'radio:r1',
      ext: '.radio',
      originalFilename: '',
      title: 'One World Radio',
      artist: 'Live DJ',
      album: 'Belgium • MP3',
      trackNumber: 0,
      durationMs: 0,
      fileSize: 0,
      uploadedBy: '',
      uploaders: [],
    );
    final fakeApi = _ResumeFakeApiClient(
      stateToReturn: const PlayerState(
        status: 'playing',
        currentTrack: radioTrack,
        queueIndex: 0,
        queue: [radioTrack],
      ),
    );
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )..settings = const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        token: 'tok',
      );
    addTearDown(controller.dispose);

    await controller.handleAppResumed(awayDuration: const Duration(seconds: 30));

    expect(fakeApi.getPlayerStateCalls, 1);
    expect(controller.connected, isTrue);
    expect(controller.reconnecting, isFalse);
    expect(controller.isLocalActive, isFalse);
    expect(controller.playerState.isPlaying, isTrue);
    expect(controller.playerState.currentTrack?.title, 'One World Radio');

    // Explicit disconnect disables autoConnect so handleAppResumed stays disconnected.
    await controller.disconnect();
    expect(controller.connected, isFalse);
    expect(controller.isLocalActive, isTrue);
    expect(controller.settings.autoConnect, isFalse);

    await controller.handleAppResumed(awayDuration: const Duration(seconds: 30));
    expect(fakeApi.getPlayerStateCalls, 1);
    expect(controller.connected, isFalse);
  });

  testWidgets('HomeShell triggers handleAppResumed on lifecycle resume and preserves visited tabs',
      (tester) async {
    const remoteTrack = Track(
      sha256: 'abc123',
      ext: '.mp3',
      originalFilename: 'song.mp3',
      title: 'Playing On Server',
      artist: 'Artist',
      album: 'Album',
      trackNumber: 1,
      durationMs: 120000,
      fileSize: 1000,
      uploadedBy: 'alice',
      uploaders: ['alice'],
    );
    final fakeApi = _ResumeFakeApiClient(
      stateToReturn: const PlayerState(
        status: 'playing',
        currentTrack: remoteTrack,
        queueIndex: 0,
        queue: [remoteTrack],
      ),
    );
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )
      ..connected = true
      ..settings = const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        token: 'tok',
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(DropDeckApp(controller: controller));
    await tester.pumpAndSettle();

    // Visit Playlists tab once -> loads Saved Mix.
    await tester.tap(find.text('Playlists'));
    await tester.pumpAndSettle();
    expect(find.text('Saved Mix'), findsOneWidget);
    expect(fakeApi.listPlaylistsCalls, 1);

    // Switch to Library and back to Playlists -> preserved in IndexedStack without reloading.
    await tester.tap(find.text('Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Playlists'));
    await tester.pumpAndSettle();
    expect(find.text('Saved Mix'), findsOneWidget);
    expect(fakeApi.listPlaylistsCalls, 1);

    // Simulate screen off (inactive -> hidden -> paused) -> screen on (hidden -> inactive -> resumed).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(fakeApi.getPlayerStateCalls, greaterThanOrEqualTo(1));
    expect(controller.isLocalActive, isFalse);
    expect(controller.playerState.isPlaying, isTrue);
    expect(find.text('Playing On Server'), findsOneWidget);
  });
}
