import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paws_music/core/animation/smooth_playback_position.dart';
import 'package:paws_music/core/l10n/app_strings.dart';
import 'package:paws_music/core/services/audio/native_audio_effects_service.dart';
import 'package:paws_music/core/services/database/app_database.dart';
import 'package:paws_music/core/services/lyrics/lrc_parser.dart';
import 'package:paws_music/core/services/lyrics/lrclib_service.dart';
import 'package:paws_music/core/services/lyrics/lyrics_aggregator_service.dart';
import 'package:paws_music/core/services/youtube/youtube_auth_service.dart';
import 'package:paws_music/core/services/youtube/youtube_backend.dart';
import 'package:paws_music/core/services/youtube/youtube_innertube_service.dart';
import 'package:paws_music/core/services/youtube/youtube_music_service.dart';
import 'package:paws_music/core/theme/app_theme.dart';
import 'package:paws_music/models/song.dart';
import 'package:paws_music/providers/database_provider.dart';
import 'package:paws_music/providers/discovery_provider.dart';
import 'package:paws_music/providers/library_provider.dart';
import 'package:paws_music/providers/online_music_provider.dart';
import 'package:paws_music/providers/settings_provider.dart';
import 'package:paws_music/repositories/album_repository.dart';
import 'package:paws_music/repositories/artist_repository.dart';
import 'package:paws_music/repositories/playlist_repository.dart';
import 'package:paws_music/repositories/settings_repository.dart';
import 'package:paws_music/repositories/song_repository.dart';
import 'package:paws_music/screens/search/search_screen.dart';
import 'package:paws_music/widgets/glass_container.dart';
import 'package:paws_music/widgets/ytm_feed_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAuthBridge implements YouTubeAuthBridge {
  @override
  Future<void> clearCookies() async {}

  @override
  Future<Map<String, String>?> startWebViewLogin() async => null;
}

class _SpyEffectsDelegate implements NativeAudioEffectsDelegate {
  int? attachedSessionId;
  bool? lastEqEnabled;
  List<double>? lastEqBands;
  bool? lastLoudnessEnabled;
  double? lastLoudnessGainDb;

  @override
  Future<AudioEffectsCapabilities> attachSession(int audioSessionId) async {
    attachedSessionId = audioSessionId;
    return const AudioEffectsCapabilities(
      equalizerSupported: true,
      loudnessSupported: true,
      bassBoostSupported: true,
      isHardwareSupported: true,
      hasProbedHardware: true,
      eqMinDecibels: -15.0,
      eqMaxDecibels: 15.0,
      eqCenterFrequenciesHz: [60.0, 230.0, 910.0, 3600.0, 14000.0],
    );
  }

  @override
  Future<AudioEffectsCapabilities> setEffects({
    required bool enabled,
    required double bassBoost,
    required double virtualizer,
    required int reverbPreset,
  }) async {
    return const AudioEffectsCapabilities(
      equalizerSupported: true,
      loudnessSupported: true,
      bassBoostSupported: true,
      isHardwareSupported: true,
      hasProbedHardware: true,
    );
  }

  @override
  Future<AudioEffectsCapabilities> setEqualizer({
    required bool enabled,
    required List<double> bands,
  }) async {
    lastEqEnabled = enabled;
    lastEqBands = bands;
    return const AudioEffectsCapabilities(
      equalizerSupported: true,
      loudnessSupported: true,
      isHardwareSupported: true,
      hasProbedHardware: true,
      eqMinDecibels: -15.0,
      eqMaxDecibels: 15.0,
      eqCenterFrequenciesHz: [60.0, 230.0, 910.0, 3600.0, 14000.0],
    );
  }

  @override
  Future<AudioEffectsCapabilities> setLoudnessGain({
    required bool enabled,
    required double targetGainDb,
  }) async {
    lastLoudnessEnabled = enabled;
    lastLoudnessGainDb = targetGainDb;
    return const AudioEffectsCapabilities(
      equalizerSupported: true,
      loudnessSupported: true,
      isHardwareSupported: true,
      hasProbedHardware: true,
    );
  }

  @override
  Future<void> release() async {}
}

Song _ytmSong(String videoId, String title, String artist) {
  return Song(
    id: 'ytm_$videoId',
    title: title,
    artist: artist,
    album: 'YouTube Music',
    albumArtist: artist,
    genre: 'Pop',
    year: 2026,
    trackNumber: 1,
    discNumber: 1,
    duration: 210000,
    filePath: 'ytm://$videoId',
    fileName: videoId,
    format: 'OPUS',
    bitrate: 160,
    sampleRate: 48000,
    fileSize: 0,
    artworkPath: null,
    dateAdded: DateTime(2026, 1, 1),
    playCount: 0,
    isFavorite: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
  });

  group('Issue 1 — NativeAudioEffectsService EQ & Loudness delegation', () {
    test('parses EQ hardware capabilities and clamps bands / loudness gain', () async {
      final spy = _SpyEffectsDelegate();
      final svc = NativeAudioEffectsService(delegate: spy);

      final caps = await svc.attachSession(42);
      expect(spy.attachedSessionId, 42);
      expect(caps.equalizerSupported, isTrue);
      expect(caps.loudnessSupported, isTrue);
      expect(caps.eqCenterFrequenciesHz, hasLength(5));

      await svc.setEqualizer(enabled: true, bands: [20.0, -25.0, double.nan]);
      expect(spy.lastEqEnabled, isTrue);
      expect(spy.lastEqBands, [15.0, -15.0, 0.0]);

      await svc.setLoudnessGain(enabled: true, targetGainDb: 22.0);
      expect(spy.lastLoudnessEnabled, isTrue);
      expect(spy.lastLoudnessGainDb, 15.0);
    });
  });

  group('Issue 2 — YouTube auto sign-out prevention & silent recovery', () {
    test('isLoggedOutResponseContext returns false when logged_in=1 is also present', () {
      final mixed = {
        'responseContext': {
          'serviceTrackingParams': [
            {
              'service': 'GFEEDBACK',
              'params': [
                {'key': 'logged_in', 'value': '0'},
              ],
            },
            {
              'service': 'CSI',
              'params': [
                {'key': 'logged_in', 'value': '1'},
              ],
            },
          ],
        },
      };
      expect(
        YouTubeInnerTubeService.isLoggedOutResponseContext(mixed),
        isFalse,
      );

      final trulyLoggedOut = {
        'responseContext': {
          'serviceTrackingParams': [
            {
              'service': 'GFEEDBACK',
              'params': [
                {'key': 'logged_in', 'value': '0'},
              ],
            },
          ],
        },
      };
      expect(
        YouTubeInnerTubeService.isLoggedOutResponseContext(trulyLoggedOut),
        isTrue,
      );
    });

    test('allows accounts.youtube.com cookies during Set-Cookie merge', () {
      const initial = YouTubeAccountSession(cookie: 'SAPISID=sapi_1; SID=sid_1');
      final merged = YouTubeAuthService.mergeResponseSetCookies(
        initial,
        {
          'set-cookie':
              '__Secure-1PSIDTS=fresh_acc_ts; Domain=.accounts.youtube.com; Path=/; Secure, '
              'EVIL=1; Domain=.google.com',
        },
        now: DateTime.utc(2026, 12, 28, 12, 0, 0),
      );
      expect(merged, isNotNull);
      final map = YouTubeAuthService.parseCookieMap(merged!.cookie);
      expect(map['__Secure-1PSIDTS'], 'fresh_acc_ts');
      expect(map.containsKey('EVIL'), isFalse);
    });

    test('_post silently recovers from 401 via RotateCookies and retries once without logout', () async {
      var menuCalls = 0;
      var rotateCalls = 0;
      final secureStore = InMemoryYouTubeSecureStorage();
      final authSvc = YouTubeAuthService(
        bridge: _FakeAuthBridge(),
        secureStorage: secureStore,
      );
      const session = YouTubeAccountSession(
        cookie: 'SAPISID=sapi_keep; __Secure-1PSIDTS=stale_ts',
      );
      await authSvc.saveSession(session);

      final innerTube = YouTubeInnerTubeService(
        client: MockClient((req) async {
          if (req.url.toString() == YouTubeInnerTubeService.rotateCookiesUrl) {
            rotateCalls++;
            return http.Response(
              '["1"]',
              200,
              headers: {
                'set-cookie':
                    '__Secure-1PSIDTS=fresh_ts; Domain=.youtube.com; Path=/; Secure',
              },
            );
          }
          menuCalls++;
          if (menuCalls == 1) {
            return http.Response('{"error":"unauthorized"}', 401);
          }
          expect(req.headers['Cookie'], contains('__Secure-1PSIDTS=fresh_ts'));
          return http.Response(
            jsonEncode({
              'actions': [
                {
                  'openPopupAction': {
                    'popup': {
                      'multiPageMenuRenderer': {
                        'header': {
                          'activeAccountHeaderRenderer': {
                            'accountName': {'simpleText': 'Recovered User'},
                          },
                        },
                      },
                    },
                  },
                },
              ],
            }),
            200,
          );
        }),
        nowFn: () => DateTime.utc(2026, 12, 28, 12, 0, 0),
      );
      addTearDown(innerTube.close);

      final musicSvc = YouTubeMusicService.forTesting();
      addTearDown(musicSvc.dispose);
      final backend = YouTubeBackend(
        authService: authSvc,
        innerTubeService: innerTube,
        musicService: musicSvc,
        connectivityChecker: () async => true,
      );

      final profile = await backend.getAccountInfo(session);
      expect(profile?.name, 'Recovered User');
      expect(rotateCalls, 1);
      expect(menuCalls, 2);
      expect(await authSvc.loadSession(), isNotNull);
    });

    test('checkIsPremium 401 does NOT sign out the music.youtube.com session', () async {
      final secureStore = InMemoryYouTubeSecureStorage();
      final authSvc = YouTubeAuthService(
        bridge: _FakeAuthBridge(),
        secureStorage: secureStore,
      );
      const session = YouTubeAccountSession(cookie: 'SAPISID=sapi_prem');
      await authSvc.saveSession(session);

      final innerTube = YouTubeInnerTubeService(
        client: MockClient((req) async => http.Response('unauthorized', 401)),
      );
      addTearDown(innerTube.close);
      final musicSvc = YouTubeMusicService.forTesting();
      addTearDown(musicSvc.dispose);
      final backend = YouTubeBackend(
        authService: authSvc,
        innerTubeService: innerTube,
        musicService: musicSvc,
        connectivityChecker: () async => true,
      );

      var authExpiredFired = false;
      final sub = backend.authExpiredStream.listen((_) => authExpiredFired = true);
      addTearDown(sub.cancel);

      final isPrem = await backend.checkIsPremium(session: session);
      await Future<void>.delayed(Duration.zero);
      expect(isPrem, isFalse);
      expect(authExpiredFired, isFalse);
      expect(await authSvc.loadSession(), isNotNull);
    });
  });

  group('Issue 3 — Multi-channel scanning on same Gmail', () {
    test('parseAccountChannels parses accountItem, brandAccountItem, and derives pageId from dataSyncId', () {
      final payload = {
        'contents': {
          'accountItemSectionRenderer': {
            'contents': [
              {
                'accountItem': {
                  'accountName': {'simpleText': 'Primary Gmail'},
                  'channelHandle': {'simpleText': '@primary'},
                  'isSelected': true,
                  'serviceEndpoint': {
                    'selectActiveIdentityEndpoint': {
                      'supportedTokens': [
                        {
                          'datasyncIdToken': {
                            'datasyncIdToken': '111222333||',
                          },
                        },
                      ],
                    },
                  },
                },
              },
              {
                'brandAccountItem': {
                  'accountName': {'simpleText': 'Brand Channel Two'},
                  'channelHandle': {'simpleText': '@brand2'},
                  'isSelected': false,
                  'dataSyncId': '999888777||111222333',
                },
              },
            ],
          },
        },
      };

      final channels = YouTubeInnerTubeService.parseAccountChannels(payload);
      expect(channels, hasLength(2));
      expect(channels[0].name, 'Primary Gmail');
      expect(channels[0].pageId, isNull);
      expect(channels[1].name, 'Brand Channel Two');
      expect(channels[1].pageId, '999888777');
    });

    test('getAccountChannels omits X-Goog-PageId and falls back to www.youtube.com WEB endpoint', () async {
      final seenHosts = <String>[];
      String? ytmPageIdHeader;

      final innerTube = YouTubeInnerTubeService(
        client: MockClient((req) async {
          seenHosts.add(req.url.host);
          if (req.url.host == 'music.youtube.com') {
            ytmPageIdHeader = req.headers['X-Goog-PageId'];
            return http.Response(
              jsonEncode({
                'contents': [
                  {
                    'accountItem': {
                      'accountName': {'simpleText': 'Only Primary'},
                      'isSelected': true,
                    },
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'contents': [
                {
                  'accountItem': {
                    'accountName': {'simpleText': 'Only Primary'},
                    'isSelected': true,
                  },
                },
                {
                  'brandAccountItem': {
                    'accountName': {'simpleText': 'Sibling Brand'},
                    'channelHandle': {'simpleText': '@sibling'},
                    'pageId': '555666777',
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(innerTube.close);

      const brandSession = YouTubeAccountSession(
        cookie: 'SAPISID=sapi_br',
        pageId: '555666777',
      );
      final channels = await innerTube.getAccountChannels(brandSession);
      expect(ytmPageIdHeader, isNull);
      expect(seenHosts, ['music.youtube.com', 'www.youtube.com']);
      expect(channels, hasLength(2));
      expect(channels.any((c) => c.name == 'Sibling Brand'), isTrue);
      expect(
        channels.firstWhere((c) => c.name == 'Sibling Brand').isSelected,
        isTrue,
      );
      expect(
        channels.firstWhere((c) => c.name == 'Only Primary').isSelected,
        isFalse,
      );
    });

    test('getAccountChannels does NOT duplicate a renamed personal channel (returns strictly 2 channels)', () async {
      final innerTube = YouTubeInnerTubeService(
        client: MockClient((req) async {
          return http.Response(
            jsonEncode({
              'contents': [
                {
                  'accountItem': {
                    'accountName': {'simpleText': 'PawsLab'},
                    'channelHandle': {'simpleText': '@pawslab'},
                    'isSelected': true,
                  },
                },
                {
                  'brandAccountItem': {
                    'accountName': {'simpleText': 'PawsTaleVN'},
                    'channelHandle': {'simpleText': '@pawstalevn1'},
                    'pageId': '222333444',
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(innerTube.close);

      const staleSession = YouTubeAccountSession(
        cookie: 'SAPISID=sapi_active',
        accountName: 'PawsTale',
        accountHandle: '@pawstale1',
      );
      final channels = await innerTube.getAccountChannels(staleSession);
      expect(channels, hasLength(2));
      expect(channels.any((c) => c.name == 'PawsTale'), isFalse);
      expect(
        channels.firstWhere((c) => c.name == 'PawsLab').isSelected,
        isTrue,
      );
      expect(
        channels.firstWhere((c) => c.name == 'PawsTaleVN').isSelected,
        isFalse,
      );

      // Empty server list still falls back to cached active session.
      final emptyInnerTube = YouTubeInnerTubeService(
        client: MockClient(
          (req) async => http.Response(jsonEncode({'contents': []}), 200),
        ),
      );
      addTearDown(emptyInnerTube.close);
      final fallback = await emptyInnerTube.getAccountChannels(staleSession);
      expect(fallback, hasLength(1));
      expect(fallback.first.name, 'PawsTale');
      expect(fallback.first.isSelected, isTrue);
    });

    test('YtmAccountNotifier._revalidateSession updates stale renamed accountName, handle, and avatar from getAccountInfo', () async {
      final storage = InMemoryYouTubeSecureStorage();
      final authService = YouTubeAuthService(
        bridge: _FakeAuthBridge(),
        secureStorage: storage,
      );
      const staleSession = YouTubeAccountSession(
        cookie: 'SAPISID=sapi_rename',
        accountName: 'PawsTale',
        accountHandle: '@pawstale1',
        avatarUrl: 'https://example.com/old.jpg',
      );
      await authService.saveSession(staleSession);

      final innerTube = YouTubeInnerTubeService(
        client: MockClient((req) async {
          if (req.url.path.contains('account/account_menu')) {
            return http.Response(
              jsonEncode({
                'actions': [
                  {
                    'openPopupAction': {
                      'popup': {
                        'multiPageMenuRenderer': {
                          'header': {
                            'activeAccountHeaderRenderer': {
                              'accountName': {
                                'runs': [
                                  {'text': 'PawsLab'},
                                ],
                              },
                              'channelHandle': {
                                'runs': [
                                  {'text': '@pawslab'},
                                ],
                              },
                              'accountPhoto': {
                                'thumbnails': [
                                  {'url': 'https://example.com/new.jpg'},
                                ],
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        }),
      );
      addTearDown(innerTube.close);

      final backend = YouTubeBackend(
        authService: authService,
        innerTubeService: innerTube,
      );
      final container = ProviderContainer(
        overrides: [
          youtubeBackendProvider.overrideWithValue(backend),
        ],
      );
      addTearDown(container.dispose);

      final loaded = await container.read(ytmAccountProvider.future);
      expect(loaded?.accountName, 'PawsTale');

      await container.read(ytmAccountProvider.notifier).revalidateSessionForTest();

      final updated = container.read(ytmAccountProvider).asData?.value;
      expect(updated?.accountName, 'PawsLab');
      expect(updated?.accountHandle, '@pawslab');
      expect(updated?.avatarUrl, 'https://example.com/new.jpg');

      final persisted = await authService.loadSession();
      expect(persisted?.accountName, 'PawsLab');
      expect(persisted?.accountHandle, '@pawslab');
      expect(persisted?.avatarUrl, 'https://example.com/new.jpg');
    });
  });

  group('Issue 4 — Centered Liquid Glass YouTube account modal', () {
    testWidgets('renders centered GlassContainer dialog with scanned channels', (
      tester,
    ) async {
      const session = YouTubeAccountSession(
        cookie: 'SAPISID=abc',
        accountName: 'PawsLab',
        accountHandle: '@pawslab',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ytmAccountChannelsProvider.overrideWith(
              (ref) async => const [
                YtmAccountChannel(
                  name: 'PawsLab',
                  handle: '@pawslab',
                  isSelected: true,
                ),
                YtmAccountChannel(
                  name: 'PawsStudio',
                  handle: '@pawsstudio',
                  pageId: '123456',
                ),
              ],
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () => showYtmAccountQuickSheet(
                      ctx,
                      session: session,
                      strings: const AppStrings.vi(),
                    ),
                    child: const Text('Open Account'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Account'));
      await tester.pumpAndSettle();

      final dialog = find.byKey(const ValueKey('ytm_account_liquid_glass_dialog'));
      expect(dialog, findsOneWidget);
      expect(tester.widget(dialog), isA<GlassContainer>());
      expect(find.text('PawsStudio'), findsOneWidget);
      expect(find.text('@pawsstudio'), findsOneWidget);

      // Verify centered vertically (not pinned to bottom edge)
      final center = tester.getCenter(dialog);
      final screenCenter =
          tester.getSize(find.byType(MaterialApp)).center(Offset.zero);
      expect((center.dy - screenCenter.dy).abs(), lessThan(80));
    });
  });

  group('Issue 5 — Unified YouTube Music primary search', () {
    testWidgets('renders YTM songs as primary without a split YouTube Music chip', (
      tester,
    ) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final songRepo = SongRepository(db);
      final albumRepo = AlbumRepository(db);
      final artistRepo = ArtistRepository(db);
      final playlistRepo = PlaylistRepository(db);
      final settingsRepo = SettingsRepository(
        database: db,
        songRepository: songRepo,
        albumRepository: albumRepo,
        artistRepository: artistRepo,
        playlistRepository: playlistRepo,
      );
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            songRepositoryProvider.overrideWithValue(songRepo),
            albumRepositoryProvider.overrideWithValue(albumRepo),
            artistRepositoryProvider.overrideWithValue(artistRepo),
            playlistRepositoryProvider.overrideWithValue(playlistRepo),
            settingsRepositoryProvider.overrideWithValue(settingsRepo),
            ytmUnifiedSearchProvider.overrideWith((ref, args) async {
              if (args.query.isEmpty) return const YtmSearchResult();
              return YtmSearchResult(
                songs: [
                  _ytmSong('vid_1', 'YTM Primary Song', 'Sơn Tùng'),
                ],
              );
            }),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const SearchScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('YouTube Music'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Son Tung');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(find.text('YTM Primary Song'), findsOneWidget);
      expect(find.byKey(const ValueKey('search_top_result_card')), findsOneWidget);
    });

    test('parseUnifiedSearchResults uses Top Result artist as fallback for embedded card shelf songs', () {
      final payload = {
        'contents': {
          'tabbedSearchResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'content': {
                    'sectionListRenderer': {
                      'contents': [
                        {
                          'musicCardShelfRenderer': {
                            'title': {
                              'runs': [
                                {
                                  'text': 'keshi',
                                  'navigationEndpoint': {
                                    'browseEndpoint': {
                                      'browseId': 'UCkeshiArtist',
                                    },
                                  },
                                },
                              ],
                            },
                            'subtitle': {
                              'runs': [
                                {'text': 'Artist • 5.87M monthly audience'},
                              ],
                            },
                            'contents': [
                              {
                                'musicResponsiveListItemRenderer': {
                                  'playlistItemData': {'videoId': 'vidLimbo'},
                                  'flexColumns': [
                                    {
                                      'musicResponsiveListItemFlexColumnRenderer': {
                                        'text': {
                                          'runs': [
                                            {'text': 'LIMBO'},
                                          ],
                                        },
                                      },
                                    },
                                    {
                                      'musicResponsiveListItemFlexColumnRenderer': {
                                        'text': {
                                          'runs': [
                                            {'text': 'Song'},
                                            {'text': ' • '},
                                            {'text': '3:33'},
                                          ],
                                        },
                                      },
                                    },
                                  ],
                                },
                              },
                            ],
                          },
                        },
                      ],
                    },
                  },
                },
              },
            ],
          },
        },
      };

      final parsed = YouTubeInnerTubeService.parseUnifiedSearchResults(payload);
      expect(parsed.topResult?.title, 'keshi');
      expect(parsed.songs, hasLength(1));
      expect(parsed.songs.first.title, 'LIMBO');
      expect(parsed.songs.first.artist, 'keshi');
    });
  });

  group('Issue 6 — Faster parallel lyrics & tighter sync', () {
    test('LrcLibService scores duration match and rejects mismatched remix/live', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/get') {
          return http.Response('not found', 404);
        }
        return http.Response(
          jsonEncode([
            {
              'trackName': 'My Song (Remix)',
              'artistName': 'Artist A',
              'duration': 240,
              'syncedLyrics': '[00:05.00]Wrong remix lyrics',
            },
            {
              'trackName': 'My Song',
              'artistName': 'Artist A',
              'duration': 200,
              'syncedLyrics': '[00:04.00]Exact original lyrics',
            },
          ]),
          200,
        );
      });
      final svc = LrcLibService(client: client);
      addTearDown(svc.close);

      final result = await svc.fetchLyrics(
        title: 'My Song',
        artist: 'Artist A',
        durationSeconds: 201,
      );
      expect(result, '[00:04.00]Exact original lyrics');
    });

    test('LyricsAggregatorService fetches providers concurrently and picks word-synced over plain', () async {
      var activeConcurrent = 0;
      var maxConcurrent = 0;
      final client = MockClient((req) async {
        activeConcurrent++;
        if (activeConcurrent > maxConcurrent) maxConcurrent = activeConcurrent;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        activeConcurrent--;

        if (req.url.host.contains('simpmusic')) {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': [
                {
                  'vote': 5,
                  'richSyncLyrics': '[00:01.00]<00:01.00>Word <00:01.50>synced',
                },
              ],
            }),
            200,
          );
        }
        if (req.url.host == 'lrclib.net' && req.url.path == '/api/get') {
          return http.Response(
            jsonEncode({'plainLyrics': 'Plain text only'}),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      final aggregator = LyricsAggregatorService(
        client: client,
        lrcLibService: LrcLibService(client: client),
      );
      addTearDown(aggregator.close);

      final result = await aggregator.fetchLyrics(
        title: 'Fast Track',
        artist: 'Fast Artist',
        durationSeconds: 180,
        videoId: 'vidFast',
      );
      expect(maxConcurrent, greaterThan(1));
      expect(result, contains('<00:01.00>Word'));
    });

    testWidgets('SmoothPlaybackPositionController ignores small backward jitter and converges forward briskly', (
      tester,
    ) async {
      final controller = SmoothPlaybackPositionController(
        vsync: tester,
        initialPosition: const Duration(milliseconds: 10000),
        initialDuration: const Duration(seconds: 180),
        initialIsPlaying: true,
      );

      // First pump starts the ticker frame at elapsed=0; second pump advances 100ms.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final advancedMs = controller.value.inMilliseconds;
      expect(advancedMs, greaterThan(10050));

      // Stale forward tick that is still >= lastReported (10000) but slightly
      // behind the ticker (-40ms drift) must NOT pull lyrics backwards.
      controller.sync(position: Duration(milliseconds: advancedMs - 40));
      expect(controller.value.inMilliseconds, advancedMs);

      // Forward lag (+120ms ahead of ticker) converges briskly (75% = +90ms).
      controller.sync(position: Duration(milliseconds: advancedMs + 120));
      expect(controller.value.inMilliseconds, advancedMs + 90);
      controller.dispose();
    });

    test('LrcParser decodes HTML entities in synced, word-synced, and plain lyrics', () {
      const enhanced =
          '[00:45.00]<00:45.00>I just been <00:46.20>goin&#x27; <00:47.00>through &quot;motions&quot;';
      final parsed = LrcParser.parse(enhanced);
      expect(parsed.lines.single.text, 'I just been goin\' through "motions"');
      expect(parsed.lines.single.words[1].text, "goin' ");

      final plain = LrcParser.parse("Don&#39;t stop &amp; dance");
      expect(plain.lines.single.text, "Don't stop & dance");
    });
  });
}
