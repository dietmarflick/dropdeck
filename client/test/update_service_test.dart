import 'dart:convert';

import 'package:dropdeck_client/app.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/update_service.dart';
import 'package:dropdeck_client/widgets/update_available_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeUpdateService extends UpdateService {
  final ReleaseInfo? result;
  int calls = 0;

  _FakeUpdateService({
    required super.currentVersion,
    this.result,
  });

  @override
  Future<ReleaseInfo?> checkForUpdate() async {
    calls++;
    return result;
  }
}

void main() {
  group('isNewerVersion', () {
    test('detects newer major, minor, and patch versions', () {
      expect(isNewerVersion('0.17.1', 'v0.17.2'), isTrue);
      expect(isNewerVersion('v0.17.1', '0.18.0'), isTrue);
      expect(isNewerVersion('0.17.1', 'v1.0.0'), isTrue);
      expect(isNewerVersion('0.17.1+42', 'v0.17.2'), isTrue);
    });

    test('returns false for equal, older, or invalid versions', () {
      expect(isNewerVersion('0.17.1', 'v0.17.1'), isFalse);
      expect(isNewerVersion('0.17.1', '0.17.0'), isFalse);
      expect(isNewerVersion('1.0.0', 'v0.99.99'), isFalse);
      expect(isNewerVersion('', 'v0.18.0'), isFalse);
      expect(isNewerVersion('0.17.1', 'not-a-version'), isFalse);
    });

    test('handles prerelease versions correctly', () {
      expect(isNewerVersion('1.0.0-alpha.1', '1.0.0-alpha.2'), isTrue);
      expect(isNewerVersion('1.0.0-alpha.1', '1.0.0'), isTrue);
      expect(isNewerVersion('1.0.0', '1.0.0-rc.1'), isFalse);
    });
  });

  group('UpdateService.checkForUpdate', () {
    test('skips HTTP request when currentVersion is empty', () async {
      var requested = false;
      final client = MockClient((_) async {
        requested = true;
        return http.Response('{}', 200);
      });
      final service = UpdateService(
        httpClient: client,
        currentVersion: '',
      );

      final result = await service.checkForUpdate();
      expect(result, isNull);
      expect(requested, isFalse);
    });

    test('returns ReleaseInfo when remote tag is newer', () async {
      final client = MockClient((req) async {
        expect(req.url.toString(), kLatestReleaseApiUrl);
        expect(req.headers['Accept'], 'application/vnd.github+json');
        return http.Response(
          jsonEncode({
            'tag_name': 'v0.18.0',
            'name': 'DropDeck v0.18.0',
            'html_url':
                'https://github.com/dietmarflick/dropdeck/releases/tag/v0.18.0',
            'body': '### Highlights\n- Added update check',
            'draft': false,
            'prerelease': false,
          }),
          200,
        );
      });
      final service = UpdateService(
        httpClient: client,
        currentVersion: '0.17.1',
      );

      final result = await service.checkForUpdate();
      expect(result, isNotNull);
      expect(result!.tagName, 'v0.18.0');
      expect(result.name, 'DropDeck v0.18.0');
      expect(
        result.htmlUrl,
        'https://github.com/dietmarflick/dropdeck/releases/tag/v0.18.0',
      );
      expect(result.body, contains('Added update check'));
    });

    test('returns null for equal/older, draft, prerelease, or errors',
        () async {
      final cases = <http.Response>[
        http.Response(
          jsonEncode({
            'tag_name': 'v0.17.1',
            'html_url': 'https://example.com/r1',
          }),
          200,
        ),
        http.Response(
          jsonEncode({
            'tag_name': 'v0.18.0',
            'html_url': 'https://example.com/r2',
            'draft': true,
          }),
          200,
        ),
        http.Response(
          jsonEncode({
            'tag_name': 'v0.18.0',
            'html_url': 'https://example.com/r3',
            'prerelease': true,
          }),
          200,
        ),
        http.Response('Not Found', 404),
        http.Response('Server Error', 500),
        http.Response('not json', 200),
      ];

      for (final response in cases) {
        final service = UpdateService(
          httpClient: MockClient((_) async => response),
          currentVersion: '0.17.1',
        );
        expect(await service.checkForUpdate(), isNull);
      }

      final failingService = UpdateService(
        httpClient: MockClient((_) async => throw http.ClientException('boom')),
        currentVersion: '0.17.1',
      );
      expect(await failingService.checkForUpdate(), isNull);
    });
  });

  group('UpdateAvailableDialog', () {
    const release = ReleaseInfo(
      tagName: 'v0.18.0',
      name: 'v0.18.0',
      htmlUrl: 'https://github.com/dietmarflick/dropdeck/releases/tag/v0.18.0',
      body: '### Highlights\n- Cool new feature',
    );

    testWidgets(
      'shows link, collapses release notes initially, and opens URL in browser',
      (tester) async {
        Uri? openedUri;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => showUpdateAvailableDialog(
                    context,
                    currentVersion: '0.17.1',
                    release: release,
                    onOpenUrl: (uri) async {
                      openedUri = uri;
                      return true;
                    },
                  ),
                  child: const Text('Show'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Show'));
        await tester.pumpAndSettle();

        expect(find.text('Update available'), findsOneWidget);
        expect(find.textContaining('v0.17.1 → v0.18.0'), findsOneWidget);
        expect(find.text(release.htmlUrl), findsOneWidget);
        // Release notes are collapsed by default.
        expect(find.text('Release notes'), findsOneWidget);
        expect(find.textContaining('Cool new feature'), findsNothing);

        // Expanding reveals the release notes.
        await tester.tap(find.text('Release notes'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Cool new feature'), findsOneWidget);

        // Open in Browser triggers callback.
        await tester.tap(find.text('Open in Browser'));
        await tester.pumpAndSettle();
        expect(openedUri, Uri.parse(release.htmlUrl));

        // Later closes the dialog.
        await tester.tap(find.text('Later'));
        await tester.pumpAndSettle();
        expect(find.text('Update available'), findsNothing);
      },
    );
  });

  group('HomeShell startup update check', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('shows popup on startup when a newer release exists',
        (tester) async {
      final controller = DropDeckController();
      addTearDown(controller.dispose);
      final fakeService = _FakeUpdateService(
        currentVersion: '0.17.1',
        result: const ReleaseInfo(
          tagName: 'v0.18.0',
          name: 'v0.18.0',
          htmlUrl:
              'https://github.com/dietmarflick/dropdeck/releases/tag/v0.18.0',
          body: '- Startup update check',
        ),
      );

      await tester.pumpWidget(
        DropDeckApp(
          controller: controller,
          updateService: fakeService,
        ),
      );
      await tester.pumpAndSettle();

      expect(fakeService.calls, 1);
      expect(find.text('Update available'), findsOneWidget);
      expect(find.textContaining('v0.17.1 → v0.18.0'), findsOneWidget);
    });

    testWidgets('does not show popup when up to date', (tester) async {
      final controller = DropDeckController();
      addTearDown(controller.dispose);
      final fakeService = _FakeUpdateService(
        currentVersion: '0.17.1',
        result: null,
      );

      await tester.pumpWidget(
        DropDeckApp(
          controller: controller,
          updateService: fakeService,
        ),
      );
      await tester.pumpAndSettle();

      expect(fakeService.calls, 1);
      expect(find.text('Update available'), findsNothing);
    });
  });
}
