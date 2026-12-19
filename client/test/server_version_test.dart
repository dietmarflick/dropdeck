import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeVersionApiClient extends ApiClient {
  final Map<String, dynamic> healthPayload;
  bool loginCalled = false;

  _FakeVersionApiClient({required this.healthPayload})
      : super(baseUrl: 'http://localhost:8877');

  @override
  Future<Map<String, dynamic>> health() async => healthPayload;

  @override
  Future<String> login(String username, String password) async {
    loginCalled = true;
    token = 'tok';
    this.username = username;
    return 'tok';
  }

  @override
  Future<PlayerState> getPlayerState() async => const PlayerState();

  @override
  Future<List<Track>> listTracks({
    String sort = 'uploaded_at',
    String order = 'desc',
    String? uploadedBy,
    int? limit,
    int? offset,
    bool includeHidden = false,
  }) async =>
      const [];

  @override
  Future<List<Track>> listStarredTracks() async => const [];

  @override
  Future<List<RadioStation>> listRadioFavorites() async => const [];

  @override
  Future<CdState> getCdState() async => const CdState();

  @override
  Future<CdImportSettings> getCdSettings() async => const CdImportSettings();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('isServerVersionCompatible validates semantic versions', () {
    expect(isServerVersionCompatible('0.9.0'), isTrue);
    expect(isServerVersionCompatible('v0.9.0'), isTrue);
    expect(isServerVersionCompatible('0.9.1'), isTrue);
    expect(isServerVersionCompatible('0.10.0'), isTrue);
    expect(isServerVersionCompatible('1.0.0'), isTrue);

    expect(isServerVersionCompatible('0.8.0'), isFalse);
    expect(isServerVersionCompatible('0.8.99'), isFalse);
    expect(isServerVersionCompatible(''), isFalse);
    expect(isServerVersionCompatible(null), isFalse);
    expect(isServerVersionCompatible('invalid'), isFalse);
  });

  test('connectWithSettings rejects server with missing version before login', () async {
    final api = _FakeVersionApiClient(
      healthPayload: {'status': 'ok', 'audio_mode': 'noop'},
    );
    final controller = DropDeckController(
      apiClient: api,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);

    final ok = await controller.connectWithSettings(
      const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        password: 'secret',
      ),
    );

    expect(ok, isFalse);
    expect(api.loginCalled, isFalse);
    expect(controller.connected, isFalse);
    expect(controller.lastError, contains('v$minRequiredServerVersion'));
  });

  test('connectWithSettings rejects outdated server version before login', () async {
    final api = _FakeVersionApiClient(
      healthPayload: {'status': 'ok', 'audio_mode': 'noop', 'version': '0.8.0'},
    );
    final controller = DropDeckController(
      apiClient: api,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);

    final ok = await controller.connectWithSettings(
      const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        password: 'secret',
      ),
    );

    expect(ok, isFalse);
    expect(api.loginCalled, isFalse);
    expect(controller.connected, isFalse);
    expect(controller.lastError, contains('v0.8.0'));
  });

  test('connectWithSettings succeeds when server meets minimum version', () async {
    final api = _FakeVersionApiClient(
      healthPayload: {'status': 'ok', 'audio_mode': 'noop', 'version': '0.9.0'},
    );
    final controller = DropDeckController(
      apiClient: api,
      localEngine: NoopLocalPlaybackEngine(),
    );
    addTearDown(controller.dispose);

    final ok = await controller.connectWithSettings(
      const ConnectionSettings(
        baseUrl: 'http://localhost:8877',
        username: 'alice',
        password: 'secret',
      ),
    );

    expect(ok, isTrue);
    expect(api.loginCalled, isTrue);
    expect(controller.connected, isTrue);
    expect(controller.lastError, isNull);
  });
}
