import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paws_music/core/services/database/app_database.dart';
import 'package:paws_music/core/services/radio/radio_browser_service.dart';
import 'package:paws_music/core/theme/app_theme.dart';
import 'package:paws_music/models/online_radio_station.dart';
import 'package:paws_music/providers/database_provider.dart';
import 'package:paws_music/providers/discovery_provider.dart';
import 'package:paws_music/providers/library_provider.dart';
import 'package:paws_music/providers/radio_browser_provider.dart';
import 'package:paws_music/providers/settings_provider.dart';
import 'package:paws_music/repositories/album_repository.dart';
import 'package:paws_music/repositories/artist_repository.dart';
import 'package:paws_music/repositories/playlist_repository.dart';
import 'package:paws_music/repositories/settings_repository.dart';
import 'package:paws_music/repositories/song_repository.dart';
import 'package:paws_music/screens/radio/radio_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Representative Radio Browser payloads (trimmed from live
/// `/json/stations/topvote` responses — field names are the API's own).
Map<String, dynamic> sampleStationJson() => {
      'stationuuid': 'b6fa9d93-97bf-48b0-8624-e8f84b817823',
      'name': 'Anon.FM',
      'url': 'https://icecast.anon.fm/radio',
      'url_resolved': 'https://icecast.anon.fm/radio',
      'homepage': 'https://anon.radio.fm/',
      'favicon': 'https://icecast.anon.fm/favicon.png',
      'tags': 'anime,dnb,jazz,rock',
      'country': 'The Russian Federation',
      'countrycode': 'RU',
      'state': 'Moskva',
      'language': 'english,russian',
      'votes': 1229,
      'codec': 'MP3',
      'bitrate': 192,
      'hls': 0,
      'clickcount': 4323,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OnlineRadioStation parsing', () {
    test('parses a full Radio Browser station payload', () {
      final station =
          OnlineRadioStation.fromRadioBrowserJson(sampleStationJson());

      expect(station.uuid, 'b6fa9d93-97bf-48b0-8624-e8f84b817823');
      expect(station.name, 'Anon.FM');
      expect(station.playableUrl, 'https://icecast.anon.fm/radio');
      expect(station.isSecure, isTrue);
      expect(station.tags, ['anime', 'dnb', 'jazz', 'rock']);
      expect(station.country, 'The Russian Federation');
      expect(station.countryCode, 'RU');
      expect(station.state, 'Moskva');
      expect(station.votes, 1229);
      expect(station.clickCount, 4323);
      expect(station.bitrate, 192);
      expect(station.codec, 'MP3');
      expect(station.isHls, isFalse);
      expect(station.locationLabel, 'Moskva, The Russian Federation');
      expect(station.qualityLabel, '192 kbps • MP3');
    });

    test('falls back to raw url when url_resolved is missing', () {
      final json = sampleStationJson()..remove('url_resolved');
      final station = OnlineRadioStation.fromRadioBrowserJson(json);
      expect(station.playableUrl, 'https://icecast.anon.fm/radio');
    });

    test('tolerates string numbers and missing fields', () {
      final station = OnlineRadioStation.fromRadioBrowserJson({
        'stationuuid': ' tz-1 ',
        'name': 'Dar FM',
        'url': 'http://stream.example.com/dar',
        'votes': '3478',
        'bitrate': '0',
      });
      expect(station.uuid, 'tz-1');
      expect(station.votes, 3478);
      expect(station.bitrate, 0);
      expect(station.isSecure, isFalse);
      expect(station.genreLabel, 'Live Radio');
      expect(station.qualityLabel, 'Live');
    });

    test('toSong maps into the shared player model as a live stream', () {
      final station =
          OnlineRadioStation.fromRadioBrowserJson(sampleStationJson());
      final song = station.toSong();

      expect(song.id, 'radio_b6fa9d93-97bf-48b0-8624-e8f84b817823');
      expect(song.title, 'Anon.FM');
      expect(song.album, contains('Radio Browser'));
      expect(song.duration, 0);
      expect(song.filePath, 'https://icecast.anon.fm/radio');
      expect(song.format, 'MP3');
      expect(song.bitrate, 192);
      expect(song.artworkPath, 'https://icecast.anon.fm/favicon.png');
    });

    test('stored JSON round-trips for favorites persistence', () {
      final station =
          OnlineRadioStation.fromRadioBrowserJson(sampleStationJson());
      final restored =
          OnlineRadioStation.fromStoredJson(station.toStoredJson());

      expect(restored.uuid, station.uuid);
      expect(restored.name, station.name);
      expect(restored.streamUrl, station.streamUrl);
      expect(restored.resolvedUrl, station.resolvedUrl);
      expect(restored.tags, station.tags);
      expect(restored.country, station.country);
      expect(restored.votes, station.votes);
      expect(restored.clickCount, station.clickCount);
    });

    test('equality is by station uuid', () {
      final a = OnlineRadioStation.fromRadioBrowserJson(sampleStationJson());
      final b = OnlineRadioStation.fromRadioBrowserJson(sampleStationJson());
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });
  });

  group('RadioBrowserService pure helpers', () {
    test('parseStations skips entries without uuid or playable url', () {
      final stations = RadioBrowserService.parseStations([
        sampleStationJson(),
        {'name': 'No uuid', 'url': 'https://x.example/stream'},
        {'stationuuid': 'no-url', 'name': 'No URL'},
        'garbage',
        42,
      ]);
      expect(stations, hasLength(1));
      expect(stations.single.name, 'Anon.FM');
    });

    test('parseStations accepts a bare object payload', () {
      final stations = RadioBrowserService.parseStations(sampleStationJson());
      expect(stations, hasLength(1));
    });

    test('preferSecure surfaces https stations first, order preserved', () {
      OnlineRadioStation station(String uuid, String url) =>
          OnlineRadioStation(uuid: uuid, name: uuid, streamUrl: url);
      final mixed = [
        station('http-1', 'http://a.example/1'),
        station('https-1', 'https://a.example/1'),
        station('http-2', 'http://a.example/2'),
        station('https-2', 'https://a.example/2'),
      ];
      final sorted = RadioBrowserService.preferSecure(mixed);
      expect(
        sorted.map((s) => s.uuid),
        ['https-1', 'https-2', 'http-1', 'http-2'],
      );
    });

    test('buildSearchParams encodes hygiene flags and omits blanks', () {
      final params = RadioBrowserService.buildSearchParams(
        name: ' jazz fm ',
        tag: '',
        sort: RadioBrowserSort.topClicked,
        limit: 5000,
      );
      expect(params['order'], 'clickcount');
      expect(params['reverse'], 'true');
      expect(params['hidebroken'], 'true');
      expect(params['limit'], '200');
      expect(params['name'], 'jazz fm');
      expect(params.containsKey('tag'), isFalse);
      expect(params.containsKey('country'), isFalse);
    });

    test('buildUri targets the mirror host over https', () {
      final uri = RadioBrowserService.buildUri(
        'de1.api.radio-browser.info',
        '/json/stations/search',
        {'country': 'Tanzania'},
      );
      expect(uri.scheme, 'https');
      expect(uri.host, 'de1.api.radio-browser.info');
      expect(uri.path, '/json/stations/search');
      expect(uri.queryParameters['country'], 'Tanzania');
    });

    test('parseFacets reads name + stationcount and drops blanks', () {
      final facets = RadioBrowserService.parseFacets([
        {'name': 'pop', 'stationcount': 1234},
        {'name': '', 'stationcount': 3},
        {'name': 'jazz', 'stationcount': '55'},
      ]);
      expect(facets, hasLength(2));
      expect(facets.first.name, 'pop');
      expect(facets.first.stationCount, 1234);
      expect(facets.last.stationCount, 55);
    });
  });

  group('RadioBrowserQuery', () {
    test('value equality supports family caching', () {
      const a = RadioBrowserQuery(country: 'Tanzania', tag: 'pop');
      const b = RadioBrowserQuery(country: 'Tanzania', tag: 'pop');
      const c = RadioBrowserQuery(country: 'Kenya', tag: 'pop');
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
      expect(a.hasFacets, isTrue);
      expect(const RadioBrowserQuery().hasFacets, isFalse);
    });

    test('copyWith clears individual facets', () {
      const query = RadioBrowserQuery(
        searchText: 'fm',
        tag: 'pop',
        country: 'Tanzania',
        language: 'english',
      );
      final cleared = query.copyWith(clearCountry: true, clearTag: true);
      expect(cleared.country, isNull);
      expect(cleared.tag, isNull);
      expect(cleared.searchText, 'fm');
      expect(cleared.language, 'english');
    });
  });

  group('Radio favorites persistence format', () {
    test('encode/decode round-trips stations', () {
      final station =
          OnlineRadioStation.fromRadioBrowserJson(sampleStationJson());
      final decoded = RadioFavoritesNotifier.decodeFavorites(
        RadioFavoritesNotifier.encodeFavorites([station]),
      );
      expect(decoded, hasLength(1));
      expect(decoded.single.uuid, station.uuid);
    });

    test('decode tolerates null and garbage payloads', () {
      expect(RadioFavoritesNotifier.decodeFavorites(null), isEmpty);
      expect(RadioFavoritesNotifier.decodeFavorites(''), isEmpty);
      expect(RadioFavoritesNotifier.decodeFavorites('not json'), isEmpty);
      expect(RadioFavoritesNotifier.decodeFavorites('{"a":1}'), isEmpty);
      expect(
        RadioFavoritesNotifier.decodeFavorites('[{"uuid":"","streamUrl":""}]'),
        isEmpty,
      );
    });
  });

  group('formatCompactCount', () {
    test('formats counters compactly', () {
      expect(formatCompactCount(0), '0');
      expect(formatCompactCount(999), '999');
      expect(formatCompactCount(3478), '3.5k');
      expect(formatCompactCount(12000), '12k');
      expect(formatCompactCount(1234567), '1.2M');
    });
  });

  group('Audentic RadioScreen Explore Online', () {
    late AppDatabase db;
    late SongRepository songRepo;
    late AlbumRepository albumRepo;
    late ArtistRepository artistRepo;
    late PlaylistRepository playlistRepo;
    late SettingsRepository settingsRepo;

    setUpAll(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.ryanheise.just_audio.methods'),
        (call) async {
          if (call.method == 'init') {
            return {'id': 'test_audentic_radio_player'};
          }
          return {};
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.ryanheise.audio_session'),
        (call) async => null,
      );
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
      songRepo = SongRepository(db);
      albumRepo = AlbumRepository(db);
      artistRepo = ArtistRepository(db);
      playlistRepo = PlaylistRepository(db);
      settingsRepo = SettingsRepository(
        database: db,
        songRepository: songRepo,
        albumRepository: albumRepo,
        artistRepository: artistRepo,
        playlistRepository: playlistRepo,
      );
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets(
      'renders Audentic hero, online search field and quick chips on 360dp',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              songRepositoryProvider.overrideWithValue(songRepo),
              albumRepositoryProvider.overrideWithValue(albumRepo),
              artistRepositoryProvider.overrideWithValue(artistRepo),
              playlistRepositoryProvider.overrideWithValue(playlistRepo),
              settingsRepositoryProvider.overrideWithValue(settingsRepo),
            ],
            child: MaterialApp(
              theme: AppTheme.oledDarkTheme,
              home: const RadioScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Free Live Radio'), findsOneWidget);
        expect(find.text('100% FREE'), findsOneWidget);
        expect(find.text('Radio Browser API'), findsOneWidget);
        expect(find.byKey(const Key('radio_online_search_field')), findsOneWidget);
        expect(find.text('Top Rated'), findsOneWidget);
        // Tanzania is the 3rd quick chip — built within the horizontal
        // ListView cache extent but clipped offscreen at 360dp, so it
        // needs skipOffstage:false to be found.
        expect(find.text('🇹🇿 Tanzania', skipOffstage: false), findsOneWidget);
        expect(find.text('Country'), findsOneWidget);
        expect(find.text('Genre'), findsOneWidget);
        expect(find.text('Language'), findsOneWidget);
        // Existing behavior is preserved below the fold.
        expect(find.text('Radio'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
