import 'dart:async';

import 'package:dropdeck_client/app.dart';
import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/ws_client.dart';
import 'package:dropdeck_client/features/settings/settings_screen.dart';
import 'package:dropdeck_client/widgets/web_login_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopWsClient extends WsClient {
  bool _connected = false;
  bool _reconnect = false;

  @override
  bool get isConnected => _connected;

  @override
  bool get shouldReconnect => _reconnect;

  @override
  void connect(String baseUrl, String token) {
    _connected = true;
    _reconnect = true;
  }

  @override
  void ensureConnected({bool forceReconnect = false}) {}

  @override
  void disconnect() {
    _connected = false;
    _reconnect = false;
  }

  @override
  void dispose() {
    _connected = false;
    _reconnect = false;
    super.dispose();
  }
}

class _FakeWebAuthApi extends ApiClient {
  final Map<String, String> passwordsByUser;
  final Set<String> validTokens;
  Completer<void>? healthGate;
  PlayerState playerStateToReturn;
  int loginCalls = 0;
  int logoutCalls = 0;
  int stopCalls = 0;
  String? lastLoginUsername;
  String? lastLoginPassword;

  _FakeWebAuthApi({
    Map<String, String>? passwordsByUser,
    Set<String>? validTokens,
    this.playerStateToReturn = const PlayerState(),
  })  : passwordsByUser = passwordsByUser ?? {'alice': '', 'bob': 'secret'},
        validTokens = validTokens ?? {},
        super(baseUrl: 'http://localhost:8877');

  @override
  Future<Map<String, dynamic>> health() async {
    if (healthGate != null) {
      await healthGate!.future;
    }
    return {'status': 'ok', 'audio_mode': 'noop', 'version': '0.9.0'};
  }

  @override
  Future<String> login(String username, String password) async {
    loginCalls++;
    lastLoginUsername = username;
    lastLoginPassword = password;
    final expectedPassword = passwordsByUser[username];
    if (expectedPassword != null && expectedPassword.isNotEmpty && expectedPassword != password) {
      throw ApiException(401, 'invalid username or password');
    }
    final tok = 'tok-$username-$loginCalls';
    validTokens.add(tok);
    token = tok;
    this.username = username;
    return tok;
  }

  @override
  Future<void> logout() async {
    logoutCalls++;
    if (token != null) {
      validTokens.remove(token);
    }
    token = null;
  }

  @override
  Future<PlayerState> stop() async {
    stopCalls++;
    playerStateToReturn = const PlayerState(status: 'stopped');
    return playerStateToReturn;
  }

  @override
  Future<PlayerState> getPlayerState() async {
    if (token == null || !validTokens.contains(token)) {
      throw ApiException(401, 'unauthorized');
    }
    return playerStateToReturn;
  }

  @override
  Future<PlayerState> setMode({
    bool? shuffle,
    String? repeat,
    bool? gapless,
    bool? optimize,
  }) async {
    return playerStateToReturn;
  }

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

  @override
  Future<List<PlaylistSummary>> listPlaylists({String q = ''}) async => const [];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Web startup shows loading indicator during init and WebLoginDialog when unauthenticated',
      (tester) async {
    final gate = Completer<void>();
    final api = _FakeWebAuthApi()..healthGate = gate;
    SharedPreferences.setMockInitialValues({
      'dropdeck_username': 'alice',
      'dropdeck_token': 'tok-existing',
      'dropdeck_auto_connect': true,
    });
    api.validTokens.add('tok-existing');

    final controller = DropDeckController(
      apiClient: api,
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(controller.dispose);

    unawaited(controller.init());
    await tester.pumpWidget(DropDeckApp(controller: controller));
    await tester.pump();

    expect(find.text('Connecting to DropDeck...'), findsOneWidget);
    expect(find.byType(WebLoginDialog), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Connecting to DropDeck...'), findsNothing);
    expect(find.byType(WebLoginDialog), findsNothing);
    expect(controller.connected, isTrue);

    // Fresh unauthenticated controller shows WebLoginDialog with Username & optional Password.
    SharedPreferences.setMockInitialValues({});
    final freshController = DropDeckController(
      apiClient: _FakeWebAuthApi(),
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(freshController.dispose);

    await freshController.init();
    await tester.pumpWidget(DropDeckApp(controller: freshController));
    await tester.pumpAndSettle();

    expect(find.byType(WebLoginDialog), findsOneWidget);
    expect(find.text('Log in to DropDeck'), findsOneWidget);
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Password (optional)'), findsOneWidget);
    expect(find.text('Log in'), findsOneWidget);
  });

  testWidgets('WebLoginDialog validates empty username and shows auth errors inline',
      (tester) async {
    final api = _FakeWebAuthApi();
    final controller = DropDeckController(
      apiClient: api,
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(controller.dispose);

    await controller.init();
    await tester.pumpWidget(DropDeckApp(controller: controller));
    await tester.pumpAndSettle();

    // Empty username validation.
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();

    expect(api.loginCalls, 0);
    expect(find.text('Please enter a username'), findsOneWidget);
    expect(find.byType(WebLoginDialog), findsOneWidget);

    // Wrong password shows inline error and does not persist credentials.
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'bob');
    await tester.enterText(find.widgetWithText(TextField, 'Password (optional)'), 'wrong');
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();

    expect(api.loginCalls, 1);
    expect(controller.connected, isFalse);
    expect(find.text('invalid username or password'), findsOneWidget);
    expect(find.byType(WebLoginDialog), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('dropdeck_token'), isNull);
    expect(prefs.getString('dropdeck_username'), isNull);
  });

  testWidgets('Web login persists token without password and stays logged in across reload',
      (tester) async {
    final api = _FakeWebAuthApi();
    final controller = DropDeckController(
      apiClient: api,
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(controller.dispose);

    await controller.init();
    await tester.pumpWidget(DropDeckApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'bob');
    await tester.enterText(find.widgetWithText(TextField, 'Password (optional)'), 'secret');
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();

    expect(controller.connected, isTrue);
    expect(controller.settings.username, 'bob');
    expect(controller.settings.password, isEmpty);
    expect(controller.settings.token, isNotEmpty);
    expect(find.byType(WebLoginDialog), findsNothing);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('dropdeck_username'), 'bob');
    expect(prefs.getString('dropdeck_password'), '');
    expect(prefs.getString('dropdeck_token'), controller.settings.token);
    expect(prefs.getBool('dropdeck_auto_connect'), isTrue);

    // Simulate page reload with a brand-new controller reading SharedPreferences.
    final reloadedController = DropDeckController(
      apiClient: api,
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(reloadedController.dispose);

    await reloadedController.init();
    await tester.pumpWidget(DropDeckApp(controller: reloadedController));
    await tester.pumpAndSettle();

    expect(reloadedController.connected, isTrue);
    expect(reloadedController.settings.username, 'bob');
    expect(find.byType(WebLoginDialog), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
  });

  testWidgets('Web Settings hides Connection Settings, keeps music playing on Log out, and reopens WebLoginDialog',
      (tester) async {
    const playingTrack = Track(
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
    );
    final api = _FakeWebAuthApi(
      playerStateToReturn: const PlayerState(
        status: 'playing',
        currentTrack: playingTrack,
      ),
    );
    final controller = DropDeckController(
      apiClient: api,
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(controller.dispose);

    await controller.init();
    await tester.pumpWidget(DropDeckApp(controller: controller));
    await tester.pumpAndSettle();

    // Passwordless login as alice.
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'alice');
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();

    expect(controller.connected, isTrue);
    expect(find.byType(WebLoginDialog), findsNothing);

    // Navigate to Settings tab.
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('Signed in as alice'), findsOneWidget);
    expect(find.text('Log out'), findsOneWidget);
    expect(find.text('Connection Settings'), findsNothing);
    expect(find.text('Backend URL'), findsNothing);
    expect(find.text('Save & Connect'), findsNothing);
    expect(find.text('Local Music Library'), findsNothing);

    // Log out immediately without stopping remote playback, bringing back WebLoginDialog.
    await tester.tap(find.text('Log out'));
    await tester.pumpAndSettle();

    expect(api.stopCalls, 0);
    expect(api.logoutCalls, 1);
    expect(controller.connected, isFalse);
    expect(controller.settings.username, isEmpty);
    expect(controller.settings.token, isEmpty);
    expect(find.text('Stop remote playback?'), findsNothing);
    expect(find.byType(WebLoginDialog), findsOneWidget);

    // Username field should be blank so a different user can log in.
    final userField = tester.widget<TextField>(find.widgetWithText(TextField, 'Username'));
    expect(userField.controller?.text ?? '', isEmpty);

    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'bob');
    await tester.enterText(find.widgetWithText(TextField, 'Password (optional)'), 'secret');
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();

    expect(controller.connected, isTrue);
    expect(controller.settings.username, 'bob');
    expect(find.byType(WebLoginDialog), findsNothing);

    // After switching user, HomeShell returned to Library tab.
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Signed in as bob'), findsOneWidget);
  });

  testWidgets('Expired token on Web reload clears stale token and opens WebLoginDialog',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'dropdeck_username': 'bob',
      'dropdeck_token': 'expired-token',
      'dropdeck_auto_connect': true,
    });
    final api = _FakeWebAuthApi(); // 'expired-token' is not in validTokens, and bob requires a password.
    final controller = DropDeckController(
      apiClient: api,
      wsClient: _NoopWsClient(),
      localEngine: NoopLocalPlaybackEngine(),
      isWeb: true,
    );
    addTearDown(controller.dispose);

    await controller.init();
    await tester.pumpWidget(DropDeckApp(controller: controller));
    await tester.pumpAndSettle();

    expect(controller.connected, isFalse);
    expect(controller.settings.token, isEmpty);
    expect(controller.settings.username, 'bob');
    expect(find.byType(WebLoginDialog), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('dropdeck_token'), '');
  });
}
