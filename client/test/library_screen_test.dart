import 'dart:io';

import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/download_service.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:dropdeck_client/features/library/library_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLibraryApiClient extends ApiClient {
  final List<Track> tracks;
  List<String>? lastReplacedQueue;
  int? lastReplaceStartIndex;
  int nextCalls = 0;
  final List<Map<String, String?>> queueActions = [];
  final List<String> deletedTrackShas = [];
  final List<String> deletedAlbums = [];

  _FakeLibraryApiClient({required this.tracks})
      : super(baseUrl: 'http://localhost:8877', token: 'tok', username: 'alice');

  @override
  Future<String> computeFileSha256(String filePath) async {
    throw FileSystemException('No real file in widget test', filePath);
  }

  @override
  Future<List<Track>> listTracks({
    String sort = 'uploaded_at',
    String order = 'desc',
    String? uploadedBy,
    int? limit,
    int? offset,
    bool includeHidden = false,
  }) async {
    final start = offset ?? 0;
    if (start >= tracks.length) return const [];
    final end = limit != null && start + limit < tracks.length
        ? start + limit
        : tracks.length;
    return tracks.sublist(start, end);
  }

  @override
  Future<PlayerState> replaceQueue(
    List<String> trackSha256s, {
    int startIndex = 0,
  }) async {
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

  @override
  Future<PlayerState> queueAction(
    String action, {
    String? sha256,
    int? index,
  }) async {
    queueActions.add({'action': action, 'sha256': sha256});
    return PlayerState(
      status: 'playing',
      currentTrack: tracks.first,
      queueIndex: 0,
      queue: tracks,
    );
  }

  @override
  Future<void> deleteTrack(String sha256) async {
    deletedTrackShas.add(sha256);
    tracks.removeWhere((t) => t.sha256 == sha256);
  }

  @override
  Future<List<String>> deleteTracks(List<String> sha256s) async {
    deletedTrackShas.addAll(sha256s);
    tracks.removeWhere((t) => sha256s.contains(t.sha256));
    return sha256s;
  }

  @override
  Future<List<String>> deleteAlbum(String album, {String? albumArtist}) async {
    deletedAlbums.add(album);
    final removed = tracks
        .where((t) => t.album.toLowerCase() == album.toLowerCase())
        .map((t) => t.sha256)
        .toList();
    tracks.removeWhere((t) => removed.contains(t.sha256));
    return removed;
  }

  @override
  Future<List<Track>> listStarredTracks() async => const [];
}

class _FakeWidgetDownloadClient implements DownloadBackendClient {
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

  testWidgets(
      'Disconnected LibraryScreen hides switcher/filter/cloud icons, uses Artists|Albums|Tracks order, excludes WAV, and jumps from Artist to Albums',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    const mp3Track = LocalTrack(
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
    const opusTrack = LocalTrack(
      filePath: '/music/test_album/02_opus.opus',
      filename: '02_opus.opus',
      ext: '.opus',
      fileSize: 2 * 1024 * 1024,
      tagTitle: 'Opus Tune',
      tagArtist: 'Artist Two',
      tagAlbum: 'Album Two',
      trackNumber: 1,
      durationMs: 180000,
    );
    const wavTrack = LocalTrack(
      filePath: '/music/test_album/03_wave.wav',
      filename: '03_wave.wav',
      ext: '.wav',
      fileSize: 20 * 1024 * 1024,
      tagTitle: 'Excluded Wave',
      tagArtist: 'Wave Artist',
      tagAlbum: 'Wave Album',
      trackNumber: 1,
      durationMs: 180000,
    );
    controller.localTracks = [mp3Track, opusTrack, wavTrack];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    // No Local/Remote SegmentedButton and no cloud icons; filter icon remains for Show hidden.
    expect(find.byType(SegmentedButton<PlaybackTarget>), findsNothing);
    expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);
    expect(find.byIcon(Icons.filter_alt), findsNothing);
    expect(find.byIcon(Icons.cloud_done), findsNothing);
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);

    // Tab order is Artists, Albums, Tracks, opening on Artists.
    final tabs = tester.widgetList<Tab>(find.byType(Tab)).toList();
    expect(tabs.map((t) => t.text).toList(), ['Artists', 'Albums', 'Tracks']);
    expect(find.text('Artist One'), findsOneWidget);
    expect(find.text('Artist Two'), findsOneWidget);
    expect(find.text('Wave Artist'), findsNothing);

    // Pull-to-refresh exists across Artists, Albums, and Tracks.
    expect(find.byType(RefreshIndicator), findsOneWidget);
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    expect(find.byType(RefreshIndicator), findsOneWidget);

    // Back to Artists and tap Artist One -> jumps to Albums filtered to Artist One.
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Artist One'));
    await tester.pumpAndSettle();

    expect(find.text('Album One'), findsOneWidget);
    expect(find.text('Album Two'), findsNothing);

    await tester.tap(find.text('Album One'));
    await tester.pumpAndSettle();

    expect(find.text('Decluttered Song'), findsOneWidget);
    expect(find.text('Opus Tune'), findsNothing);
    expect(find.text('Excluded Wave'), findsNothing);

    // Open unified Track Context Bottom Sheet and star track.
    await tester.tap(find.byTooltip('Track options'));
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Play Next'), findsOneWidget);
    expect(find.text('Add to Queue'), findsOneWidget);
    expect(find.text('Star'), findsOneWidget);
    expect(find.text('Track Info'), findsOneWidget);

    await tester.tap(find.text('Track Info'));
    await tester.pumpAndSettle();
    expect(find.text('01_song.mp3'), findsOneWidget);

    await tester.tap(find.text('Star'));
    await tester.pumpAndSettle();
    expect(controller.starredLocalPaths, contains(mp3Track.filePath));
  });

  testWidgets(
      'Connected LibraryScreen deduplicates local+remote, shows cloud icons in Tracks & Albums, and filters with funnel Off / My music',
      (tester) async {
    final sharedSha = '1'.padRight(64, '0');
    final bobSha = '2'.padRight(64, '0');
    final aliceRemoteSha = '3'.padRight(64, '0');

    const localShared = LocalTrack(
      filePath: '/music/shared.mp3',
      filename: 'shared.mp3',
      ext: '.mp3',
      fileSize: 1000,
      tagTitle: 'Shared Song',
      tagArtist: 'Alice Artist',
      tagAlbum: 'Shared Album',
      trackNumber: 1,
      durationMs: 120000,
    );
    const localOnly = LocalTrack(
      filePath: '/music/local_only.m4a',
      filename: 'local_only.m4a',
      ext: '.m4a',
      fileSize: 1200,
      tagTitle: 'Device Only Song',
      tagArtist: 'Local Artist',
      tagAlbum: 'Local Album',
      trackNumber: 1,
      durationMs: 150000,
    );

    final remoteShared = Track(
      sha256: sharedSha,
      ext: '.mp3',
      originalFilename: 'shared.mp3',
      title: 'Shared Song',
      artist: 'Alice Artist',
      album: 'Shared Album',
      trackNumber: 1,
      durationMs: 120000,
      fileSize: 1000,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final remoteOther = Track(
      sha256: bobSha,
      ext: '.opus',
      originalFilename: 'bob.opus',
      title: 'Bob Remote Song',
      artist: 'Bob Artist',
      album: 'Shared Album',
      trackNumber: 2,
      durationMs: 140000,
      fileSize: 1400,
      uploadedBy: 'bob',
      uploaders: const ['bob'],
    );
    final remoteAliceOnly = Track(
      sha256: aliceRemoteSha,
      ext: '.flac',
      originalFilename: 'alice.flac',
      title: 'Alice Cloud Song',
      artist: 'Alice Artist',
      album: 'Cloud Album',
      trackNumber: 1,
      durationMs: 160000,
      fileSize: 2000,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final remoteWav = Track(
      sha256: '4'.padRight(64, '0'),
      ext: '.wav',
      originalFilename: 'ignored.wav',
      title: 'Remote Wave',
      artist: 'Wave Artist',
      album: 'Wave Album',
      trackNumber: 1,
      durationMs: 100000,
      fileSize: 9000,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );

    final fakeApi = _FakeLibraryApiClient(
      tracks: [remoteShared, remoteOther, remoteAliceOnly, remoteWav],
    );
    final controller2 = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )
      ..connected = true
      ..settings = const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        token: 'tok',
      )
      ..localTracks = [localShared, localOnly]
      ..remoteTracks = [remoteShared, remoteOther, remoteAliceOnly, remoteWav]
      ..setLocalShaForTest(localShared.filePath, sharedSha);
    addTearDown(controller2.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LibraryScreen(controller: controller2)),
      ),
    );
    await tester.pumpAndSettle();

    // Funnel icon is visible when connected.
    expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);

    // Go to Tracks tab.
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();

    // Shared Song is deduplicated (1 row), Alice Cloud Song, Bob Remote Song, Device Only Song shown, Remote Wave excluded.
    expect(find.text('Shared Song'), findsOneWidget);
    expect(find.text('Alice Cloud Song'), findsOneWidget);
    expect(find.text('Bob Remote Song'), findsOneWidget);
    expect(find.text('Device Only Song'), findsOneWidget);
    expect(find.text('Remote Wave'), findsNothing);

    // Cloud icons: 1 cloud_done (Shared Song), 2 cloud_outlined (Alice Cloud Song, Bob Remote Song), 0 for Device Only Song.
    expect(find.byIcon(Icons.cloud_done), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsNWidgets(2));

    // Check expanded Albums also show cloud icons.
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shared Album'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_done), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);

    // Filter with funnel -> "My music" hides Bob Remote Song across Albums, Artists, and Tracks,
    // while keeping Device Only Song and Alice's remote songs.
    await tester.tap(find.byIcon(Icons.filter_alt_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('My music'), findsOneWidget);
    await tester.tap(
      find.ancestor(
        of: find.text('My music'),
        matching: find.byType(CheckedPopupMenuItem<String>),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.filter_alt), findsOneWidget);
    expect(find.text('Bob Remote Song'), findsNothing);

    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(find.text('Bob Artist'), findsNothing);
    expect(find.text('Alice Artist'), findsOneWidget);
    expect(find.text('Local Artist'), findsOneWidget);

    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    expect(find.text('Bob Remote Song'), findsNothing);
    expect(find.text('Shared Song'), findsOneWidget);
    expect(find.text('Alice Cloud Song'), findsOneWidget);
    expect(find.text('Device Only Song'), findsOneWidget);

    // Play Alice Cloud Song remotely and verify Track Context Sheet queue actions work.
    await tester.tap(find.text('Alice Cloud Song'));
    await tester.pumpAndSettle();
    expect(controller2.playerState.currentTrack?.sha256, aliceRemoteSha);

    await tester.tap(find.byTooltip('Track options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play Next'));
    await tester.pumpAndSettle();
    expect(fakeApi.queueActions.last['action'], 'play_next');
  });

  testWidgets('LibraryScreen empty state keeps RefreshIndicator for pull-to-refresh',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();

    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.text('Manage Music Folders'), findsOneWidget);
  });

  testWidgets('Multi-select deletes selected tracks from server across Tracks and Albums',
      (tester) async {
    final fakeApi = _FakeLibraryApiClient(
      tracks: [
        const Track(
          sha256: 'sha1',
          ext: '.mp3',
          originalFilename: 'one.mp3',
          title: 'Track One',
          artist: 'Artist A',
          album: 'Album Alpha',
          albumArtist: 'Artist A',
          trackNumber: 1,
          durationMs: 120000,
          fileSize: 1024,
          uploadedBy: 'alice',
          uploaders: ['alice'],
        ),
        const Track(
          sha256: 'sha2',
          ext: '.mp3',
          originalFilename: 'two.mp3',
          title: 'Track Two',
          artist: 'Artist B',
          album: 'Album Beta',
          albumArtist: 'Artist B',
          trackNumber: 1,
          durationMs: 120000,
          fileSize: 1024,
          uploadedBy: 'alice',
          uploaders: ['alice'],
        ),
      ],
    );

    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);
    controller.connected = true;
    controller.remoteTracks = List<Track>.from(fakeApi.tracks);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    // Enter multi-select via Albums tab and select across both expanded albums.
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Album Alpha'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Album Beta'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Select tracks'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Track One'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Track Two'));
    await tester.pumpAndSettle();

    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete selected (2)'));
    await tester.pumpAndSettle();

    // Remote-only confirmation dialog appears; confirm Delete.
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(fakeApi.deletedTrackShas, containsAll(['sha1', 'sha2']));
    expect(controller.remoteTracks, isEmpty);
  });

  testWidgets('Album menu deletes album from server', (tester) async {
    final fakeApi = _FakeLibraryApiClient(
      tracks: [
        const Track(
          sha256: 'sha1',
          ext: '.mp3',
          originalFilename: 'one.mp3',
          title: 'Track One',
          artist: 'Artist A',
          album: 'Album Alpha',
          albumArtist: 'Artist A',
          trackNumber: 1,
          durationMs: 120000,
          fileSize: 1024,
          uploadedBy: 'alice',
          uploaders: ['alice'],
        ),
      ],
    );

    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);
    controller.connected = true;
    controller.remoteTracks = List<Track>.from(fakeApi.tracks);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Delete album…'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(fakeApi.deletedAlbums, ['Album Alpha']);
    expect(controller.remoteTracks, isEmpty);
  });

  testWidgets('Remote tracks support Download actions from track sheet, album menu, artist menu, and multi-select',
      (tester) async {
    final sha1 = 'a'.padRight(64, '1');
    final sha2 = 'b'.padRight(64, '2');
    final sha3 = 'c'.padRight(64, '3');
    final sha4 = 'd'.padRight(64, '4');

    final t1 = Track(
      sha256: sha1,
      ext: '.mp3',
      originalFilename: 'one.mp3',
      title: 'Remote One',
      artist: 'Cloud Artist',
      album: 'Cloud Album',
      trackNumber: 1,
      durationMs: 120000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final t2 = Track(
      sha256: sha2,
      ext: '.mp3',
      originalFilename: 'two.mp3',
      title: 'Remote Two',
      artist: 'Cloud Artist',
      album: 'Cloud Album',
      trackNumber: 2,
      durationMs: 120000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final t3 = Track(
      sha256: sha3,
      ext: '.mp3',
      originalFilename: 'three.mp3',
      title: 'Remote Three',
      artist: 'Other Artist',
      album: 'Other Album',
      trackNumber: 1,
      durationMs: 120000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );
    final t4 = Track(
      sha256: sha4,
      ext: '.mp3',
      originalFilename: 'four.mp3',
      title: 'Remote Four',
      artist: 'Zed Artist',
      album: 'Zed Album',
      trackNumber: 1,
      durationMs: 120000,
      fileSize: 1024,
      uploadedBy: 'alice',
      uploaders: const ['alice'],
    );

    final fakeApi = _FakeLibraryApiClient(tracks: [t1, t2, t3, t4]);
    final fakeDl = _FakeWidgetDownloadClient();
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
      ..remoteTracks = [t1, t2, t3, t4];
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: LibraryScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Artist menu -> Download all tracks for Other Artist (t3, index 1).
    await tester.tap(find.byTooltip('Artist options').at(1));
    await tester.pumpAndSettle();
    expect(find.text('Download all tracks'), findsOneWidget);
    await tester.tap(find.text('Download all tracks'));
    await tester.pumpAndSettle();
    expect(fakeDl.downloadedShas, contains(sha3));
    expect(controller.isTrackDownloaded(sha3), isTrue);

    // 2. Track context sheet -> Download to device for Remote Four (t4, index 0 alphabetically).
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Track options').first);
    await tester.pumpAndSettle();
    expect(find.text('Download to device'), findsOneWidget);
    await tester.tap(find.text('Download to device'));
    await tester.pumpAndSettle();
    expect(fakeDl.downloadedShas, contains(sha4));
    expect(controller.isTrackDownloaded(sha4), isTrue);

    // 3. Multi-select -> Download selected (1) for Remote One (t1).
    await tester.tap(find.byTooltip('Select tracks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote One'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Download selected (1)'));
    await tester.pumpAndSettle();
    expect(fakeDl.downloadedShas, contains(sha1));
    expect(controller.isTrackDownloaded(sha1), isTrue);

    // 4. Album menu -> Download album downloads remaining Remote Two (t2) and skips already-local t1.
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Album options').first);
    await tester.pumpAndSettle();
    expect(find.text('Download album'), findsOneWidget);
    await tester.tap(find.text('Download album'));
    await tester.pumpAndSettle();
    expect(fakeDl.downloadedShas, [sha3, sha4, sha1, sha2]);
    expect(controller.isTrackDownloaded(sha2), isTrue);
  });

  group('DropDeckController.deleteLocalTracks', () {
    test('releases active playback handle before deleting file', () async {
      final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
      addTearDown(controller.dispose);

      const track = LocalTrack(
        filePath: '/music/playing.mp3',
        filename: 'playing.mp3',
        ext: '.mp3',
        fileSize: 1024,
        tagTitle: 'Playing Track',
      );
      controller.localTracks = [track];
      await controller.playLocalTrack(track);
      expect(controller.localPlayer.state.currentTrack?.sha256, track.filePath);

      var playerWasClearedAtDeleteTime = false;
      final res = await controller.deleteLocalTracks(
        [track],
        deleteFile: (file) async {
          playerWasClearedAtDeleteTime =
              controller.localPlayer.state.currentTrack == null &&
                  controller.localPlayer.state.queue.isEmpty;
        },
      );

      expect(playerWasClearedAtDeleteTime, isTrue);
      expect(res.deleted, 1);
      expect(res.failedPaths, isEmpty);
      expect(controller.localTracks, isEmpty);
    });

    test('retries deletion after legacy permission grant and surfaces Android 11+ message on denial', () async {
      final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
      addTearDown(controller.dispose);

      const track = LocalTrack(
        filePath: '/storage/emulated/0/Music/external.mp3',
        filename: 'external.mp3',
        ext: '.mp3',
        fileSize: 1024,
      );
      controller.localTracks = [track];

      // Case A: Fails first, then succeeds after permission grant.
      var attempts = 0;
      final retryRes = await controller.deleteLocalTracks(
        [track],
        isAndroidOverride: true,
        ensureLegacyWritePermission: () async => true,
        deleteFile: (_) async {
          attempts++;
          if (attempts == 1) {
            throw const PathAccessException(
              '/storage/emulated/0/Music/external.mp3',
              OSError('Permission denied', 13),
            );
          }
        },
      );
      expect(attempts, 2);
      expect(retryRes.deleted, 1);
      expect(retryRes.failedPaths, isEmpty);

      // Case B: Fails with PathAccessException on Android 11+ even after permission check.
      controller.localTracks = [track];
      final failRes = await controller.deleteLocalTracks(
        [track],
        isAndroidOverride: true,
        ensureLegacyWritePermission: () async => false,
        deleteFile: (_) async {
          throw const PathAccessException(
            '/storage/emulated/0/Music/external.mp3',
            OSError('Permission denied', 13),
          );
        },
      );
      expect(failRes.deleted, 0);
      expect(failRes.failedPaths, [track.filePath]);
      expect(failRes.failureReason, contains('Android restricts deleting files created by other apps'));
    });
  });
}
