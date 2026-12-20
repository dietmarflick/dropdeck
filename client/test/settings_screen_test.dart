import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:dropdeck_client/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSettingsApi extends ApiClient {
  int stopCalls = 0;
  int logoutCalls = 0;
  int loginCalls = 0;
  String? lastLoginUrl;
  String? lastLoginUser;

  _FakeSettingsApi()
      : super(baseUrl: 'http://localhost:8877', token: 'tok', username: 'alice');

  @override
  Future<Map<String, dynamic>> health() async => {'status': 'ok', 'version': '0.9.0'};

  @override
  Future<String> login(String username, String password) async {
    loginCalls++;
    lastLoginUrl = baseUrl;
    lastLoginUser = username;
    token = 'tok_${username}_$loginCalls';
    this.username = username;
    return token!;
  }

  @override
  Future<PlayerState> getPlayerState() async => const PlayerState(status: 'stopped');

  @override
  Future<List<Track>> listAllTracks({
    String sort = 'title',
    String order = 'asc',
    bool includeHidden = true,
  }) async =>
      const [];

  @override
  Future<List<Track>> listStarredTracks() async => const [];

  @override
  Future<List<HiddenItem>> listHiddenItems() async => const [];

  @override
  Future<List<RadioStation>> listRadioFavorites() async => const [];

  @override
  Future<CdState> getCdState() async => const CdState();

  @override
  Future<CdImportSettings> getCdSettings() async => const CdImportSettings();

  @override
  Future<PlayerState> setMode({
    bool? shuffle,
    String? repeat,
    bool? gapless,
    bool? optimize,
  }) async =>
      const PlayerState(status: 'stopped');

  @override
  Future<PlayerState> stop() async {
    stopCalls++;
    return const PlayerState(status: 'stopped');
  }

  @override
  Future<void> logout() async {
    logoutCalls++;
    token = null;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('SettingsScreen shows Saved Servers empty state and Local Music Library offline',
      (tester) async {
    final controller = DropDeckController(localEngine: NoopLocalPlaybackEngine());
    addTearDown(controller.dispose);

    controller.localTracks = const [
      LocalTrack(
        filePath: '/music/a.mp3',
        filename: 'a.mp3',
        ext: '.mp3',
        fileSize: 1024,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: SettingsScreen(controller: controller, autoScanLan: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Saved Servers'), findsOneWidget);
    expect(find.text('Add Server'), findsOneWidget);
    expect(find.text('Disconnect'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Rescan Library'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('Local Music Library'), findsOneWidget);
    expect(find.text('1 local tracks'), findsOneWidget);
    expect(find.text('Local Music Folders'), findsOneWidget);
    expect(find.text('Download Folder'), findsOneWidget);
    expect(find.text('Rescan Library'), findsOneWidget);

    controller.settings = controller.settings.copyWith(
      downloadFolder: '/custom/dropdeck_downloads',
    );
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('/custom/dropdeck_downloads'), findsOneWidget);
    expect(find.byTooltip('Reset download folder'), findsOneWidget);

    await tester.tap(find.text('Local Music Folders'));
    await tester.pumpAndSettle();

    expect(find.text('Default Folders'), findsOneWidget);
    expect(find.text('Custom Folders'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Default Folders'), findsNothing);
  });

  testWidgets('SettingsScreen Disconnect prompts to stop remote playback when playing and supports Keep Playing / Stop & Disconnect',
      (tester) async {
    final fakeApi = _FakeSettingsApi();
    const home = ServerProfile(
      id: 'home',
      name: 'Home',
      baseUrl: 'http://192.168.1.10:8877',
      username: 'alice',
      password: 'pw',
      token: 'tok',
    );
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )
      ..connected = true
      ..settings = const ConnectionSettings(
        baseUrl: 'http://192.168.1.10:8877',
        username: 'alice',
        password: 'pw',
        token: 'tok',
        servers: [home],
        activeServerId: 'home',
      )
      ..remotePlayerState = const PlayerState(
        status: 'playing',
        currentTrack: Track(
          sha256: 'abc',
          ext: '.mp3',
          originalFilename: 'song.mp3',
          title: 'Playing Song',
          artist: 'Artist',
          album: 'Album',
          trackNumber: 1,
          durationMs: 120000,
          fileSize: 1000,
          uploadedBy: 'alice',
          uploaders: ['alice'],
        ),
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: SettingsScreen(controller: controller, autoScanLan: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Disconnect'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    // Prompt appears because music is playing.
    expect(find.text('Stop remote playback?'), findsOneWidget);
    await tester.tap(find.text('Keep Playing'));
    await tester.pumpAndSettle();

    expect(fakeApi.stopCalls, 0);
    expect(fakeApi.logoutCalls, 1);
    expect(controller.connected, isFalse);
    expect(controller.settings.autoConnect, isFalse);
    expect(controller.settings.baseUrl, 'http://192.168.1.10:8877');
    expect(controller.settings.username, 'alice');
    expect(controller.settings.servers.length, 1);

    // Re-set connected + playing and choose Stop & Disconnect.
    controller
      ..connected = true
      ..remotePlayerState = const PlayerState(status: 'playing');
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.notifyListeners();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    expect(find.text('Stop remote playback?'), findsOneWidget);
    await tester.tap(find.text('Stop & Disconnect'));
    await tester.pumpAndSettle();

    expect(fakeApi.stopCalls, 1);
    expect(fakeApi.logoutCalls, 2);
    expect(controller.connected, isFalse);
    expect(controller.settings.autoConnect, isFalse);
  });

  testWidgets('SettingsScreen adds server and switches connection with stop-playback prompt',
      (tester) async {
    final fakeApi = _FakeSettingsApi();
    const home = ServerProfile(
      id: 'home',
      name: 'Home',
      baseUrl: 'http://home.local:8877',
      username: 'alice',
      token: 'tok1',
    );
    const office = ServerProfile(
      id: 'office',
      name: 'Office',
      baseUrl: 'http://office.local:8877',
      username: 'bob',
    );
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )
      ..connected = true
      ..settings = const ConnectionSettings(
        baseUrl: 'http://home.local:8877',
        username: 'alice',
        token: 'tok1',
        servers: [home, office],
        activeServerId: 'home',
      )
      ..remotePlayerState = const PlayerState(status: 'playing');
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: SettingsScreen(controller: controller, autoScanLan: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Office'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Stop remote playback?'), findsOneWidget);
    await tester.tap(find.text('Stop & Switch'));
    await tester.pumpAndSettle();

    expect(fakeApi.stopCalls, 1);
    expect(fakeApi.logoutCalls, 1);
    expect(fakeApi.lastLoginUrl, 'http://office.local:8877');
    expect(fakeApi.lastLoginUser, 'bob');
    expect(controller.connected, isTrue);
    expect(controller.settings.activeServerId, 'office');
    expect(controller.settings.servers.length, 2);
  });
}
