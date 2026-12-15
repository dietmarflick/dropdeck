import 'package:dropdeck_client/core/api_client.dart';
import 'package:dropdeck_client/core/controller.dart';
import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:dropdeck_client/core/settings_service.dart';
import 'package:dropdeck_client/features/radio/radio_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRadioApiClient extends ApiClient {
  final List<RadioStation> favorites = [];
  final List<({String query, String scope, String countryCode})> searchCalls = [];
  RadioStation? lastPlayed;

  final List<RadioStation> countryStations = const [
    RadioStation(
      stationUuid: 'de-1',
      name: 'DLF Kultur',
      streamUrl: 'https://stream.example.de/dlf.mp3',
      country: 'Germany',
      countryCode: 'DE',
      codec: 'MP3',
      bitrate: 128,
      tags: 'culture,news',
    ),
  ];

  final List<RadioStation> internationalStations = const [
    RadioStation(
      stationUuid: 'us-1',
      name: 'SomaFM Groove Salad',
      streamUrl: 'https://stream.example.com/groove.mp3',
      country: 'United States',
      countryCode: 'US',
      codec: 'AAC',
      bitrate: 128,
      tags: 'ambient,chill',
    ),
  ];

  @override
  Future<List<RadioStation>> searchRadioStations({
    String query = '',
    String scope = 'country',
    String countryCode = '',
    int limit = 40,
    int offset = 0,
  }) async {
    searchCalls.add((query: query, scope: scope, countryCode: countryCode));
    if (scope == 'international') {
      return internationalStations
          .where((s) => query.isEmpty || s.name.toLowerCase().contains(query.toLowerCase()))
          .toList();
    }
    if (countryCode == 'DE') {
      return countryStations
          .where((s) => query.isEmpty || s.name.toLowerCase().contains(query.toLowerCase()))
          .toList();
    }
    return const [];
  }

  @override
  Future<List<RadioCountry>> listRadioCountries() async => const [
        RadioCountry(code: 'DE', name: 'Germany', stationCount: 5000),
        RadioCountry(code: 'US', name: 'United States', stationCount: 8000),
      ];

  @override
  Future<List<RadioStation>> listRadioFavorites() async => List.of(favorites);

  @override
  Future<RadioStation> addRadioFavorite(RadioStation station) async {
    favorites.removeWhere((s) => s.stationUuid == station.stationUuid);
    favorites.insert(0, station);
    return station;
  }

  @override
  Future<void> removeRadioFavorite(String stationUuid) async {
    favorites.removeWhere((s) => s.stationUuid == stationUuid);
  }

  @override
  Future<PlayerState> playRadioStation(
    RadioStation station, {
    List<RadioStation>? queueStations,
  }) async {
    lastPlayed = station;
    final track = Track(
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
    return PlayerState(
      status: 'playing',
      currentTrack: track,
      queueIndex: 0,
      queue: [track],
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('RadioScreen supports My Country vs International search, country override, play, and favourite',
      (tester) async {
    final fakeApi = _FakeRadioApiClient();
    final controller = DropDeckController(
      apiClient: fakeApi,
      localEngine: NoopLocalPlaybackEngine(),
    )
      ..connected = true
      ..settings = const ConnectionSettings(radioCountryCode: 'DE');
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: RadioScreen(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    // Initially loads My Country (DE) stations.
    expect(find.text('My Country (DE)'), findsOneWidget);
    expect(find.text('DLF Kultur'), findsOneWidget);
    expect(find.text('SomaFM Groove Salad'), findsNothing);

    // Switch to International -> loads international stations.
    await tester.tap(find.text('International'));
    await tester.pumpAndSettle();
    expect(find.text('SomaFM Groove Salad'), findsOneWidget);
    expect(fakeApi.searchCalls.last.scope, 'international');

    // Favourite the international station.
    await tester.tap(find.byTooltip('Add to favourite radio'));
    await tester.pumpAndSettle();
    expect(controller.isRadioStationFavorite('us-1'), isTrue);
    expect(find.byTooltip('Remove from favourite radio'), findsOneWidget);

    // Tap station to play on backend.
    await tester.tap(find.text('SomaFM Groove Salad'));
    await tester.pumpAndSettle();
    expect(fakeApi.lastPlayed?.stationUuid, 'us-1');
    expect(controller.playerState.currentTrack?.isRadioTrack, isTrue);
    expect(controller.isLocalActive, isFalse);

    // Change country via picker sheet.
    await tester.tap(find.byTooltip('Choose country'));
    await tester.pumpAndSettle();
    expect(find.text('Germany'), findsOneWidget);
    await tester.tap(find.text('Germany'));
    await tester.pumpAndSettle();
    expect(controller.radioSearchScope, 'country');
    expect(find.text('DLF Kultur'), findsOneWidget);
  });
}
