import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/playlists/playlists_screen.dart';
import 'package:dropdeck_client/features/remote/remote_library_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeApiClient extends ApiClient {
  final List<Track> tracks;
  final List<AlbumSummary> albums;
  final List<PlaylistSummary> playlists;
  final PlaylistDetail playlistDetail;

  List<String>? lastReplacedQueue;
  int? lastReplaceStartIndex;
  int nextCalls = 0;

  _FakeApiClient({
    required this.tracks,
    required this.albums,
    required this.playlists,
    required this.playlistDetail,
  }) : super(baseUrl: 'http://localhost:8877', token: 'tok', username: 'alice');

  @override
  Future<List<Track>> listTracks({
    String sort = 'uploaded_at',
    String order = 'desc',
    String? uploadedBy,
  }) async =>
      tracks;

  @override
  Future<List<ArtistSummary>> listArtists() async => const [
        ArtistSummary(artist: 'Artist A', trackCount: 2, albumCount: 1),
      ];

  @override
  Future<List<AlbumSummary>> listAlbums({String? artist}) async => albums;

  @override
  Future<List<PlaylistSummary>> listPlaylists({String q = ''}) async => playlists;

  @override
  Future<PlaylistDetail> getPlaylist(String id) async => playlistDetail;

  @override
  Future<PlayerState> replaceQueue(List<String> trackSha256s, {int startIndex = 0}) async {
    lastReplacedQueue = trackSha256s;
    lastReplaceStartIndex = startIndex;
    final idx = startIndex.clamp(0, trackSha256s.length - 1);
    final queue = trackSha256s
        .map((sha) => tracks.firstWhere((t) => t.sha256 == sha))
        .toList();
    return PlayerState(
      status: 'playing',
      currentTrack: queue[idx],
      queueIndex: idx,
      queue: queue,
    );
  }

  @override
  Future<PlayerState> next() async {
    nextCalls++;
    final q = lastReplacedQueue ?? const [];
    final nextIdx = (lastReplaceStartIndex ?? 0) + 1;
    if (nextIdx >= q.length) {
      return const PlayerState(status: 'stopped', queue: []);
    }
    lastReplaceStartIndex = nextIdx;
    final queue = q.map((sha) => tracks.firstWhere((t) => t.sha256 == sha)).toList();
    return PlayerState(
      status: 'playing',
      currentTrack: queue[nextIdx],
      queueIndex: nextIdx,
      queue: queue,
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final track1 = Track(
    sha256: '1'.padRight(64, '0'),
    ext: '.opus',
    originalFilename: '01.opus',
    title: 'First Song',
    artist: 'Artist A',
    album: 'Album A',
    trackNumber: 1,
    durationMs: 120000,
    fileSize: 1000,
    uploadedBy: 'alice',
    uploaders: const ['alice'],
  );
  final track2 = Track(
    sha256: '2'.padRight(64, '0'),
    ext: '.opus',
    originalFilename: '02.opus',
    title: 'Second Song',
    artist: 'Artist A',
    album: 'Album A',
    trackNumber: 2,
    durationMs: 140000,
    fileSize: 1200,
    uploadedBy: 'alice',
    uploaders: const ['alice'],
  );

  testWidgets('RemoteLibraryScreen queues context for Next and opens playlists on tap',
      (tester) async {
    final fakeApi = _FakeApiClient(
      tracks: [track1, track2],
      albums: [
        AlbumSummary(
          album: 'Album A',
          artist: 'Artist A',
          trackCount: 2,
          tracks: [track1, track2],
        ),
      ],
      playlists: const [
        PlaylistSummary(id: 'pl1', username: 'alice', name: 'Roadtrip', trackCount: 2),
      ],
      playlistDetail: PlaylistDetail(
        id: 'pl1',
        username: 'alice',
        name: 'Roadtrip',
        trackSha256s: [track1.sha256, track2.sha256],
        tracks: [track1, track2],
      ),
    );
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )..connected = true;
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: RemoteLibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    // Tapping First Song on Tracks tab replaces queue with [track1, track2] so Next works.
    await tester.tap(find.text('First Song'));
    await tester.pumpAndSettle();

    expect(fakeApi.lastReplacedQueue, [track1.sha256, track2.sha256]);
    expect(fakeApi.lastReplaceStartIndex, 0);
    expect(controller.playerState.currentTrack?.sha256, track1.sha256);

    await controller.next();
    expect(fakeApi.nextCalls, 1);
    expect(controller.playerState.currentTrack?.sha256, track2.sha256);

    // Switch to Playlists tab inside Remote and tap Roadtrip to open PlaylistDetailPage.
    await tester.tap(find.text('Playlists'));
    await tester.pumpAndSettle();
    expect(find.text('Roadtrip'), findsOneWidget);

    await tester.tap(find.text('Roadtrip'));
    await tester.pumpAndSettle();

    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ReorderableListView), matching: find.text('First Song')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(ReorderableListView), matching: find.text('Second Song')),
      findsOneWidget,
    );
  });
}
