import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MultiServerFakeApi extends ApiClient {
  int stopCalls = 0;
  int logoutCalls = 0;
  int loginCalls = 0;
  final List<String> loggedOutUrls = [];
  final List<String> loginUrls = [];

  _MultiServerFakeApi() : super(baseUrl: 'http://srv-a:8877');

  @override
  Future<Map<String, dynamic>> health() async => {'status': 'ok', 'version': '0.9.0'};

  @override
  Future<String> login(String username, String password) async {
    loginCalls++;
    loginUrls.add(baseUrl);
    token = 'tok_${username}_$loginCalls';
    this.username = username;
    return token!;
  }

  @override
  Future<void> logout() async {
    logoutCalls++;
    loggedOutUrls.add(baseUrl);
    token = null;
  }

  @override
  Future<PlayerState> stop() async {
    stopCalls++;
    return const PlayerState(status: 'stopped');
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
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('SettingsService migrates legacy single-server keys into a ServerProfile', () async {
    SharedPreferences.setMockInitialValues({
      'dropdeck_base_url': 'http://legacy.local:8877/',
      'dropdeck_username': 'alice',
      'dropdeck_password': 'secret',
      'dropdeck_token': 'tok-legacy',
      'dropdeck_auto_connect': true,
    });

    final service = SettingsService();
    final loaded = await service.load();

    expect(loaded.servers.length, 1);
    expect(loaded.activeServerId, 'default');
    expect(loaded.activeServer?.normalizedUrl, 'http://legacy.local:8877');
    expect(loaded.activeServer?.username, 'alice');
    expect(loaded.activeServer?.password, 'secret');
    expect(loaded.activeServer?.token, 'tok-legacy');
    expect(loaded.baseUrl, 'http://legacy.local:8877');
    expect(loaded.username, 'alice');
  });

  test('SettingsService persists multiple profiles including same URL with different usernames', () async {
    final service = SettingsService();
    const s1 = ServerProfile(
      id: 'srv_1',
      name: 'Home (Alice)',
      baseUrl: 'http://home.local:8877/',
      username: 'alice',
      token: 't1',
    );
    const s2 = ServerProfile(
      id: 'srv_2',
      name: 'Home (Bob)',
      baseUrl: 'http://home.local:8877',
      username: 'bob',
    );

    await service.save(
      const ConnectionSettings(
        baseUrl: 'http://home.local:8877',
        username: 'alice',
        token: 't1',
        servers: [s1, s2],
        activeServerId: 'srv_1',
      ),
    );

    final reloaded = await service.load();
    expect(reloaded.servers.length, 2);
    expect(reloaded.servers[0].id, 'srv_1');
    expect(reloaded.servers[0].normalizedUrl, 'http://home.local:8877');
    expect(reloaded.servers[0].username, 'alice');
    expect(reloaded.servers[1].id, 'srv_2');
    expect(reloaded.servers[1].username, 'bob');
    expect(reloaded.activeServerId, 'srv_1');
  });

  test('connectToServer disconnects old server, clears remote stars/hidden items, and preserves local data', () async {
    final api = _MultiServerFakeApi();
    final controller = DropDeckController(
      apiClient: api,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);

    const a = ServerProfile(
      id: 'a',
      name: 'Server A',
      baseUrl: 'http://srv-a:8877',
      username: 'alice',
    );
    const b = ServerProfile(
      id: 'b',
      name: 'Server B',
      baseUrl: 'http://srv-b:8877',
      username: 'bob',
    );
    await controller.saveServerProfile(a);
    await controller.saveServerProfile(b);

    expect(await controller.connectToServer('a'), isTrue);
    controller.starredSha256s = {'remote_sha_from_a'};
    controller.starredLocalPaths = {'/local/song.mp3'};
    controller.hiddenItems = const [
      HiddenItem(kind: HiddenItemKind.track, key: 'h_local', localPath: '/local/hide.mp3'),
      HiddenItem(kind: HiddenItemKind.track, key: 'h_remote', sha256: 'remote_hide_sha'),
    ];

    expect(await controller.connectToServer('b', stopRemotePlayback: true), isTrue);

    expect(api.stopCalls, 1);
    expect(api.loggedOutUrls, ['http://srv-a:8877']);
    expect(api.loginUrls, ['http://srv-a:8877', 'http://srv-b:8877']);
    expect(controller.settings.activeServerId, 'b');
    expect(controller.settings.servers.length, 2);
    expect(controller.settings.servers.firstWhere((s) => s.id == 'a').token, isEmpty);
    expect(controller.settings.servers.firstWhere((s) => s.id == 'b').token, isNotEmpty);

    // Remote state from A is cleared; local state is preserved.
    expect(controller.starredSha256s, isEmpty);
    expect(controller.starredLocalPaths, {'/local/song.mp3'});
    expect(controller.hiddenItems.map((h) => h.key).toList(), ['h_local']);
  });

  test('saveServerProfile applies name-only edits live and clears token on credential changes', () async {
    final controller = DropDeckController(
      apiClient: _MultiServerFakeApi(),
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);

    const p = ServerProfile(
      id: 'p1',
      name: 'Old Name',
      baseUrl: 'http://srv-a:8877',
      username: 'alice',
      token: 'tok-keep',
    );
    controller.settings = const ConnectionSettings(
      baseUrl: 'http://srv-a:8877',
      username: 'alice',
      token: 'tok-keep',
      servers: [p],
      activeServerId: 'p1',
    );

    await controller.saveServerProfile(p.copyWith(name: 'New Name'));
    expect(controller.settings.activeServer?.name, 'New Name');
    expect(controller.settings.token, 'tok-keep');

    await controller.saveServerProfile(p.copyWith(name: 'New Name', username: 'alice2'));
    expect(controller.settings.activeServer?.username, 'alice2');
    expect(controller.settings.token, isEmpty);
  });

  test('deleteServerProfile disconnects when removing active connected server and keeps others', () async {
    final api = _MultiServerFakeApi();
    final controller = DropDeckController(
      apiClient: api,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);

    const a = ServerProfile(
      id: 'a',
      name: 'A',
      baseUrl: 'http://srv-a:8877',
      username: 'alice',
    );
    const b = ServerProfile(
      id: 'b',
      name: 'B',
      baseUrl: 'http://srv-b:8877',
      username: 'bob',
    );
    await controller.saveServerProfile(a);
    await controller.saveServerProfile(b);
    await controller.connectToServer('a');
    expect(controller.connected, isTrue);

    await controller.deleteServerProfile('a');
    expect(controller.connected, isFalse);
    expect(api.logoutCalls, 1);
    expect(controller.settings.activeServerId, isEmpty);
    expect(controller.settings.autoConnect, isFalse);
    expect(controller.settings.servers.map((s) => s.id).toList(), ['b']);
  });
}
