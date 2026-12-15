import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('SettingsScreen shows Local Music Library section offline and opens folders dialog',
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

    await tester.scrollUntilVisible(
      find.text('Rescan Library'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('Local Music Library'), findsOneWidget);
    expect(find.text('1 local tracks'), findsOneWidget);
    expect(find.text('Local Music Folders'), findsOneWidget);
    expect(find.text('Rescan Library'), findsOneWidget);

    await tester.tap(find.text('Local Music Folders'));
    await tester.pumpAndSettle();

    expect(find.text('Default Folders'), findsOneWidget);
    expect(find.text('Custom Folders'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Default Folders'), findsNothing);
  });
}
