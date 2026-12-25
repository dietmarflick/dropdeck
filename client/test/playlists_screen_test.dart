import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/download_service.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:dropdeck_client/features/player/mini_player.dart';
import 'package:dropdeck_client/features/playlists/playlists_screen.dart';
import 'package:dropdeck_client/widgets/cover_art.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlaylistsRadioApi extends ApiClient {
  final List<RadioStation> favorites;
  final List<PlaylistSummary> playlists;
  final Map<String, PlaylistDetail> playlistDetails;
  final List<Track> newAddedTracks;
  final List<Track> mostPlayedTracks;
  RadioStation? played;
  List<RadioStation>? playedQueue;

  _FakePlaylistsRadioApi(
    this.favorites, {
    this.playlists = const [],
    this.playlistDetails = const {},
    this.newAddedTracks = const [],
    this.mostPlayedTracks = const [],
  });

  @override
  Future<List<Track>> listStarredTracks() async => const [];

  @override
  Future<List<Track>> listTracks({
    String sort = 'uploaded_at',
    String order = 'desc',
    String? uploadedBy,
    int? limit,
    int? offset,
    bool includeHidden = false,
  }) async =>
      newAddedTracks;

  @override
  Future<List<Track>> listMostPlayedTracks({int limit = 50}) async =>
      mostPlayedTracks;

  @override
  Future<List<PlaylistSummary>> listPlaylists({String q = ''}) async => playlists;

  @override
  Future<PlaylistDetail> getPlaylist(String id) async => playlistDetails[id]!;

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

class _FakePlaylistDownloadClient implements DownloadBackendClient {
  final List<String> downloadedShas = [];

  @override
  Future<void> verifyDirectoryWritable(String targetDir) async {}

  @override
  Future<bool> fileExists(String filePath) async => false;

  @override
  Future<String> computeFileSha256(String filePath) async => '';

  @override
  Future<String> downloadTrack(
    String sha256,
    String destinationPath, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    onProgress?.call(1.0);
    downloadedShas.add(sha256.toLowerCase());
    return sha256.toLowerCase();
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
    expect(
      find.descendant(
        of: find.byType(ListTile),
        matching: find.byType(CoverArtWidget),
      ),
      findsNWidgets(2),
    );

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

    // Shown as a single dynamic playlist entry; stations are not expanded inline.
    expect(find.text('Favourite Radio'), findsOneWidget);
    expect(find.text('Dynamic • 2 stations'), findsOneWidget);
    expect(find.text('ByteFM'), findsNothing);
    expect(find.text('FIP Radio'), findsNothing);

    // Opening the entry navigates to the detail page with both stations and actions.
    await tester.tap(find.text('Favourite Radio'));
    await tester.pumpAndSettle();

    expect(find.text('ByteFM'), findsOneWidget);
    expect(find.text('FIP Radio'), findsOneWidget);
    expect(find.text('Play All'), findsOneWidget);
    expect(find.byTooltip('Search Radio'), findsOneWidget);

    await tester.tap(find.text('ByteFM'));
    await tester.pumpAndSettle();
    expect(fakeApi.played?.stationUuid, 'fav-1');
    expect(fakeApi.playedQueue?.length, 2);
    expect(find.byType(MiniPlayerBar), findsOneWidget);

    await tester.tap(find.byTooltip('Remove from favourite radio').first);
    await tester.pumpAndSettle();
    // ByteFM is removed from the list (it may still appear in MiniPlayerBar as the current track).
    expect(
      find.descendant(of: find.byType(ListTile), matching: find.text('ByteFM')),
      findsNothing,
    );
    expect(find.text('FIP Radio'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Dynamic • 1 station'), findsOneWidget);
  });

  testWidgets('Empty Favourite Radio entry disables Play and opens empty detail view',
      (tester) async {
    final fakeApi = _FakePlaylistsRadioApi([]);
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

    expect(find.text('Favourite Radio'), findsOneWidget);
    expect(find.text('Dynamic • 0 stations'), findsOneWidget);
    final playBtn = tester.widget<IconButton>(
      find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == 'Play favourite radio',
      ),
    );
    expect(playBtn.onPressed, isNull);

    await tester.tap(find.text('Favourite Radio'));
    await tester.pumpAndSettle();

    expect(find.text('No favourite radio stations yet'), findsOneWidget);
    expect(find.text('Search Radio'), findsOneWidget);
    final playAllBtn = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Play All'),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    expect(playAllBtn.onPressed, isNull);
  });

  testWidgets('PlaylistsScreen and PlaylistDetailPage download missing remote playlist tracks and skip local ones',
      (tester) async {
    final localSha = '1'.padRight(64, 'a');
    final remoteSha = '2'.padRight(64, 'b');

    final tLocal = Track(
      sha256: localSha,
      ext: '.mp3',
      originalFilename: 'local.mp3',
      title: 'Already Local',
      artist: 'Artist A',
      album: 'Album A',
      trackNumber: 1,
      durationMs: 100000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final tRemote = Track(
      sha256: remoteSha,
      ext: '.mp3',
      originalFilename: 'remote.mp3',
      title: 'Needs Download',
      artist: 'Artist B',
      album: 'Album B',
      trackNumber: 1,
      durationMs: 100000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );

    const summary = PlaylistSummary(
      id: 'pl-1',
      username: 'alice',
      name: 'Road Trip',
      trackCount: 2,
    );
    final detail = PlaylistDetail(
      id: 'pl-1',
      username: 'alice',
      name: 'Road Trip',
      trackSha256s: [localSha, remoteSha],
      tracks: [tLocal, tRemote],
    );

    final fakeApi = _FakePlaylistsRadioApi(
      const [],
      playlists: const [summary],
      playlistDetails: {'pl-1': detail},
    );
    final fakeDl = _FakePlaylistDownloadClient();
    final controller = DropDeckController(
      apiClient: fakeApi,
      downloadClient: fakeDl,
      localEngine: NoopLocalPlaybackEngine(),
    )
      ..connected = true
      ..settings = const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        token: 'tok',
        downloadFolder: '/downloads',
      )
      ..localTracks = const [
        LocalTrack(
          filePath: '/music/local.mp3',
          filename: 'local.mp3',
          ext: '.mp3',
          fileSize: 1024,
          tagTitle: 'Already Local',
        ),
      ]
      ..setLocalShaForTest('/music/local.mp3', localSha);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: PlaylistsScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Road Trip'), findsOneWidget);
    await tester.tap(find.byTooltip('Download playlist'));
    await tester.pumpAndSettle();

    expect(fakeDl.downloadedShas, [remoteSha]);
    expect(controller.isTrackDownloaded(remoteSha), isTrue);

    // Open detail page: all tracks are now downloaded so Download button is disabled.
    await tester.tap(find.text('Road Trip'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ListTile),
        matching: find.byType(CoverArtWidget),
      ),
      findsNWidgets(2),
    );
    final detailDlBtn = tester.widget<IconButton>(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.widgetWithIcon(IconButton, Icons.download_outlined),
      ),
    );
    expect(detailDlBtn.onPressed, isNull);
  });

  testWidgets('New added and Most played are hidden when disconnected',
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

    expect(find.text('Starred'), findsOneWidget);
    expect(find.text('New added'), findsNothing);
    expect(find.text('Most played'), findsNothing);
  });

  testWidgets('Connected PlaylistsScreen displays New added and Most played with play counts',
      (tester) async {
    final t1 = Track(
      sha256: '1'.padRight(64, 'a'),
      ext: '.mp3',
      originalFilename: 'fresh.mp3',
      title: 'Fresh Upload',
      artist: 'Artist One',
      album: 'Album One',
      trackNumber: 1,
      durationMs: 120000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final t2 = Track(
      sha256: '2'.padRight(64, 'b'),
      ext: '.flac',
      originalFilename: 'hit.flac',
      title: 'Top Hit',
      artist: 'Artist Two',
      album: 'Album Two',
      trackNumber: 2,
      durationMs: 180000,
      fileSize: 2048,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
      playCount: 7,
    );

    final fakeApi = _FakePlaylistsRadioApi(
      const [],
      newAddedTracks: [t1],
      mostPlayedTracks: [t2],
    );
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

    expect(find.text('New added'), findsOneWidget);
    expect(find.text('Most played'), findsOneWidget);

    await tester.tap(find.text('New added'));
    await tester.pumpAndSettle();
    expect(find.text('Fresh Upload'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Most played'));
    await tester.pumpAndSettle();
    expect(find.text('Top Hit'), findsOneWidget);
    expect(find.textContaining('7 plays'), findsOneWidget);
  });
}
