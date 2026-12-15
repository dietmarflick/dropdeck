import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/player/mini_player.dart';
import 'package:dropdeck_client/features/playlists/playlists_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlaylistsRadioApi extends ApiClient {
  final List<RadioStation> favorites;
  RadioStation? played;
  List<RadioStation>? playedQueue;

  _FakePlaylistsRadioApi(this.favorites);

  @override
  Future<List<Track>> listStarredTracks() async => const [];

  @override
  Future<List<PlaylistSummary>> listPlaylists({String q = ''}) async => const [];

  @override
  Future<List<RadioStation>> listRadioFavorites() async => List.of(favorites);

  @override
  Future<void> removeRadioFavorite(String stationUuid) async {
    favorites.removeWhere((s) => s.stationUuid == stationUuid);
  }

  @override
  Future<PlayerState> playRadioStation(
    RadioStation station, {
    List<RadioStation>? queueStations,
  }) async {
    played = station;
    playedQueue = queueStations;
    final t = Track(
      sha256: 'radio:${station.stationUuid}',
      ext: '.radio',
      originalFilename: '',
      title: station.name,
      artist: station.subtitle,
      album: station.country,
      trackNumber: 0,
      durationMs: 0,
      fileSize: 0,
      uploadedBy: '',
      uploaders: const [],
    );
    return PlayerState(status: 'playing', currentTrack: t, queueIndex: 0, queue: [t]);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Starred playlist keeps MiniPlayerBar visible and replaces track numbers with play buttons',
      (tester) async {
    final engine = NoopLocalPlaybackEngine();
    final controller = DropDeckController(localEngine: engine);
    addTearDown(controller.dispose);

    const t1 = LocalTrack(
      filePath: '/music/one.mp3',
      filename: 'one.mp3',
      ext: '.mp3',
      fileSize: 1000,
      tagTitle: 'First Song',
      tagArtist: 'Artist A',
      tagAlbum: 'Album A',
      durationMs: 120000,
    );
    const t2 = LocalTrack(
      filePath: '/music/two.mp3',
      filename: 'two.mp3',
      ext: '.mp3',
      fileSize: 1000,
      tagTitle: 'Second Song',
      tagArtist: 'Artist B',
      tagAlbum: 'Album B',
      durationMs: 140000,
    );

    controller.localTracks = [t1, t2];
    controller.starredLocalPaths = {t1.filePath, t2.filePath};
    await controller.playLocalTrack(t1, contextQueue: [t1, t2]);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: PlaylistsScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    // Open Starred playlist detail screen.
    await tester.tap(find.text('Starred'));
    await tester.pumpAndSettle();

    // MiniPlayerBar stays visible on the opened playlist detail screen.
    expect(find.byType(MiniPlayerBar), findsOneWidget);
    expect(find.text('First Song'), findsAtLeastNWidgets(2));
    expect(find.text('Second Song'), findsOneWidget);

    // Numeric track labels "1" / "2" are replaced by "Play from here" buttons.
    expect(find.text('1'), findsNothing);
    expect(find.text('2'), findsNothing);
    final playButtons = find.byTooltip('Play from here');
    expect(playButtons, findsNWidgets(2));

    // Tapping the second track's play button starts playing Second Song.
    await tester.tap(playButtons.at(1));
    await tester.pumpAndSettle();

    expect(controller.playerState.currentTrack?.title, 'Second Song');
    expect(controller.playerState.queueIndex, 1);

    // Opening track options shows the unified Track Context Bottom Sheet.
    await tester.tap(find.byTooltip('Track options').first);
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsOneWidget);
    expect(find.text('Add to Queue'), findsOneWidget);
    expect(find.text('Track Info'), findsOneWidget);
  });

  testWidgets('PlaylistsScreen removes refresh AppBar button and uses RefreshIndicator',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: PlaylistsScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.byType(RefreshIndicator), findsOneWidget);
  });

  testWidgets('PlaylistsScreen displays Favourite Radio streams, plays them, and removes favourites',
      (tester) async {
    const fav1 = RadioStation(
      stationUuid: 'fav-1',
      name: 'ByteFM',
      streamUrl: 'https://stream.byte.fm/mp3',
      country: 'Germany',
      countryCode: 'DE',
      codec: 'MP3',
      bitrate: 128,
    );
    const fav2 = RadioStation(
      stationUuid: 'fav-2',
      name: 'FIP Radio',
      streamUrl: 'https://stream.fip.fr/mp3',
      country: 'France',
      countryCode: 'FR',
      codec: 'AAC',
      bitrate: 192,
    );
    final fakeApi = _FakePlaylistsRadioApi([fav1, fav2]);
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )..connected = true;
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: PlaylistsScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Favourite Radio (2)'), findsOneWidget);
    expect(find.text('ByteFM'), findsOneWidget);
    expect(find.text('FIP Radio'), findsOneWidget);

    await tester.tap(find.text('ByteFM'));
    await tester.pumpAndSettle();
    expect(fakeApi.played?.stationUuid, 'fav-1');
    expect(fakeApi.playedQueue?.length, 2);

    await tester.tap(find.byTooltip('Remove from favourite radio').first);
    await tester.pumpAndSettle();
    expect(find.text('ByteFM'), findsNothing);
    expect(find.text('FIP Radio'), findsOneWidget);
  });
}
