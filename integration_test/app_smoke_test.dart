import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:paws_music/core/constants/app_constants.dart';
import 'package:paws_music/core/routes/app_router.dart';
import 'package:paws_music/core/services/audio/audio_player_service.dart';
import 'package:paws_music/core/services/audio/paws_audio_handler.dart';
import 'package:paws_music/screens/equalizer/equalizer_screen.dart';
import 'package:paws_music/screens/explore/explore_screen.dart';
import 'package:paws_music/screens/home/home_screen.dart';
import 'package:paws_music/screens/library/library_screen.dart';
import 'package:paws_music/screens/player/player_screen.dart';
import 'package:paws_music/screens/playlists/playlist_detail_screen.dart';
import 'package:paws_music/screens/radio/radio_screen.dart';
import 'package:paws_music/screens/search/search_screen.dart';
import 'package:paws_music/screens/settings/settings_screen.dart';
import 'package:paws_music/screens/splash/splash_screen.dart';
import 'package:paws_music/widgets/animated_play_pause_button.dart';
import 'package:paws_music/widgets/empty_state_view.dart';
import 'package:paws_music/widgets/error_state_view.dart';

import 'helpers/integration_test_harness.dart';

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await PawsMediaSessionService.init();
  });

  group('Paws Music Android Integration Suite', () {
    testWidgets(
      'Flow A: Application startup transitions cleanly from Splash to HomeShell',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.splash,
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.splash);

        expect(
          PawsMediaSessionService.isInitialized,
          isTrue,
          reason: 'PawsMediaSessionService.init() must initialize AudioService on Android',
        );

        // SplashScreen starts as initialLocation and auto-navigates to Home.
        await pumpUntilCondition(
          tester,
          () => find.byType(SplashScreen).evaluate().isNotEmpty ||
              find.byType(HomeScreen).evaluate().isNotEmpty,
          reason: 'App must render SplashScreen or HomeScreen on cold launch',
        );

        await pumpUntilGone(
          tester,
          find.byType(SplashScreen),
          reason: 'SplashScreen must automatically exit into AppShell',
        );
        await pumpUntilFound(
          tester,
          find.byType(HomeScreen),
          reason: 'HomeScreen must render after SplashScreen exits',
        );
        await pumpUntilCondition(
          tester,
          () => findPrimaryNav().evaluate().isNotEmpty,
          reason: 'Primary navigation bar/rail must render inside AppShell',
        );
        await pumpUntilGone(
          tester,
          find.byType(LinearProgressIndicator),
          reason: 'Initial loading indicator should finish cleanly',
        );

        env.errorRecorder.expectNoErrors(tester, context: 'Flow A startup');
      },
    );

    testWidgets(
      'Flow B: Navigation switches across all 5 primary tabs and Settings round-trip',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.home,
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.home);
        await pumpUntilFound(tester, find.byType(HomeScreen));
        await pumpUntilCondition(
          tester,
          () => findPrimaryNav().evaluate().isNotEmpty,
          reason: 'Primary nav must be ready before tab traversal',
        );

        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.explore,
          fallbackIcon: Icons.grid_view_outlined,
        );
        await pumpUntilFound(tester, find.byType(ExploreScreen));
        env.errorRecorder.expectNoErrors(tester, context: 'Flow B explore');

        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.radio,
          fallbackIcon: Icons.radio_outlined,
        );
        await pumpUntilFound(tester, find.byType(RadioScreen));
        env.errorRecorder.expectNoErrors(tester, context: 'Flow B radio');

        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.library,
          fallbackIcon: Icons.library_music_outlined,
        );
        await pumpUntilFound(tester, find.byType(LibraryScreen));
        env.errorRecorder.expectNoErrors(tester, context: 'Flow B library');

        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.search,
          fallbackIcon: Icons.search_outlined,
        );
        await pumpUntilFound(tester, find.byType(SearchScreen));
        env.errorRecorder.expectNoErrors(tester, context: 'Flow B search');

        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.home,
          fallbackIcon: Icons.home_outlined,
        );
        await pumpUntilFound(tester, find.byType(HomeScreen));

        final settingsButton = find.byKey(const Key('profile_settings_button'));
        await pumpUntilFound(tester, settingsButton);
        await tester.tap(settingsButton);
        await pumpUntilFound(tester, find.byType(SettingsScreen));

        final backButton = find.byIcon(Icons.arrow_back_rounded);
        await pumpUntilFound(tester, backButton);
        await tester.tap(backButton.first);
        await pumpUntilFound(tester, find.byType(HomeScreen));

        env.errorRecorder.expectNoErrors(tester, context: 'Flow B complete');
      },
    );

    testWidgets(
      'Flow C: Music library empty state, seeded playlist detail, and search filtering',
      (tester) async {
        // C1: Empty DB -> Library Songs shows EmptyStateView
        final emptyEnv = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.library,
        );
        await emptyEnv.mountAt(tester, AppRoutes.library);
        await pumpUntilFound(tester, find.byType(LibraryScreen));

        final songsChip = find.widgetWithText(ChoiceChip, 'Songs');
        await pumpUntilFound(tester, songsChip);
        await tester.ensureVisible(songsChip);
        await tester.pump();
        await tester.tap(songsChip);
        await pumpUntilFound(tester, find.byType(EmptyStateView));
        expect(find.text('No Songs in Library'), findsOneWidget);
        emptyEnv.errorRecorder.expectNoErrors(tester, context: 'Flow C empty');
        await emptyEnv.dispose();

        // C2: Populated DB -> Library playlist -> PlaylistDetailScreen -> Search
        final seededEnv = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.library,
        );
        addTearDown(seededEnv.dispose);

        final songAlpha = seededEnv.buildSong(
          id: 'song_alpha',
          title: 'Aurora Drift',
          artist: 'Northlight',
        );
        final songBeta = seededEnv.buildSong(
          id: 'song_beta',
          title: 'Copper Rain',
          artist: 'Harbor Signal',
        );
        final songGamma = seededEnv.buildSong(
          id: 'song_gamma',
          title: 'Midnight Static',
          artist: 'Echo Field',
        );
        await seededEnv.seedSongs([songAlpha, songBeta, songGamma]);
        await seededEnv.seedPlaylist(
          name: 'Night Drive',
          description: 'Curated test playlist',
          songs: [songAlpha, songBeta],
        );

        await seededEnv.mountAt(tester, AppRoutes.library);
        await pumpUntilFound(tester, find.byType(LibraryScreen));

        // Filter to Playlists so seeded playlist card sits cleanly above the fold.
        final playlistsChip = find.widgetWithText(ChoiceChip, 'Playlists');
        await pumpUntilFound(tester, playlistsChip);
        await tester.ensureVisible(playlistsChip);
        await tester.pump();
        await tester.tap(playlistsChip);
        await pumpUntilFound(tester, find.text('Night Drive'));

        await tester.tap(find.text('Night Drive'));
        await pumpUntilFound(tester, find.byType(PlaylistDetailScreen));
        await pumpUntilFound(tester, find.text('Aurora Drift'));
        expect(find.text('Copper Rain'), findsOneWidget);

        // Pop back to LibraryScreen and switch to Search tab
        AppRouter.router.pop();
        await pumpUntilFound(tester, find.byType(LibraryScreen));

        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.search,
          fallbackIcon: Icons.search_outlined,
        );
        await pumpUntilFound(tester, find.byType(SearchScreen));

        final searchField = find.byType(TextField);
        await pumpUntilFound(tester, searchField);
        await tester.enterText(searchField, 'Aurora');
        await tester.testTextInput.receiveAction(TextInputAction.search);

        await pumpUntilFound(tester, find.text('Aurora Drift'));
        expect(find.text('Copper Rain'), findsNothing);
        expect(find.text('Midnight Static'), findsNothing);

        seededEnv.errorRecorder.expectNoErrors(tester, context: 'Flow C complete');
      },
    );

    testWidgets(
      'Flow D: Player plays real silent WAV audio, toggles play/pause, skips, and shows queue',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.home,
        );
        addTearDown(env.dispose);

        final baseDir = await getTemporaryDirectory();
        final audioDir = Directory(
          '${baseDir.path}${Platform.pathSeparator}paws_integration_audio',
        );
        addTearDown(() async {
          if (await audioDir.exists()) {
            await audioDir.delete(recursive: true);
          }
        });

        final wav1 = await generateSilentWavFile(audioDir, 'track_1.wav', durationSeconds: 30);
        final wav2 = await generateSilentWavFile(audioDir, 'track_2.wav', durationSeconds: 30);
        final wav3 = await generateSilentWavFile(audioDir, 'track_3.wav', durationSeconds: 30);

        final songs = [
          env.buildSong(
            id: 'wav_1',
            title: 'Signal One',
            artist: 'Test Tone',
            durationMs: 30000,
            filePath: wav1.path,
          ),
          env.buildSong(
            id: 'wav_2',
            title: 'Signal Two',
            artist: 'Test Tone',
            durationMs: 30000,
            filePath: wav2.path,
          ),
          env.buildSong(
            id: 'wav_3',
            title: 'Signal Three',
            artist: 'Test Tone',
            durationMs: 30000,
            filePath: wav3.path,
          ),
        ];
        await env.seedSongs(songs);

        await env.mountAt(tester, AppRoutes.home);
        await pumpUntilFound(tester, find.byType(HomeScreen));

        final playerSvc = AudioPlayerService.instance;
        // AudioPlayer.play() completes only when playback ends/stops; match
        // HomeScreen's fire-and-forget usage and await state deterministically.
        unawaited(playerSvc.playQueue(songs, startIndex: 0));

        final miniPlayer = find.byKey(const ValueKey('mini_player_active'));
        await pumpUntilFound(
          tester,
          miniPlayer,
          reason:
              'Expected mini_player_active after playQueue (current=${playerSvc.currentState.currentSong?.title})',
        );
        await pumpUntilCondition(
          tester,
          () => playerSvc.currentState.currentSong?.id == 'wav_1',
          reason:
              'Track 1 must be current in AudioPlayerService (actual=${playerSvc.currentState.currentSong?.id})',
        );
        await pumpUntilFound(
          tester,
          find.descendant(of: miniPlayer, matching: find.text('Signal One')),
          reason: 'MiniPlayer must show Track 1 title (Signal One)',
        );

        await tester.tap(miniPlayer);
        final playerScreen = find.byType(PlayerScreen);
        await pumpUntilFound(tester, playerScreen);
        await pumpUntilFound(
          tester,
          find.descendant(of: playerScreen, matching: find.text('Signal One')),
        );

        final playPauseBtn = find.descendant(
          of: playerScreen,
          matching: find.byType(AnimatedPlayPauseButton),
        );
        await pumpUntilFound(tester, playPauseBtn);

        final playingBeforeToggle = playerSvc.currentState.isPlaying;
        await tester.tap(playPauseBtn);
        await pumpUntilCondition(
          tester,
          () => playerSvc.currentState.isPlaying != playingBeforeToggle,
          reason:
              'Tapping AnimatedPlayPauseButton must toggle real ExoPlayer playback state (stuck=$playingBeforeToggle)',
        );

        final skipNext = find.descendant(
          of: playerScreen,
          matching: find.byIcon(Icons.skip_next_rounded),
        );
        await pumpUntilFound(tester, skipNext);
        await tester.tap(skipNext);
        await pumpUntilCondition(
          tester,
          () => playerSvc.currentState.currentSong?.id == 'wav_2',
          reason: 'Skip next must advance to Track 2',
        );
        await pumpUntilFound(
          tester,
          find.descendant(of: playerScreen, matching: find.text('Signal Two')),
        );

        final skipPrevious = find.descendant(
          of: playerScreen,
          matching: find.byIcon(Icons.skip_previous_rounded),
        );
        await pumpUntilFound(tester, skipPrevious);
        await tester.tap(skipPrevious);
        await pumpUntilCondition(
          tester,
          () => playerSvc.currentState.currentSong?.id == 'wav_1',
          reason: 'Skip previous must return to Track 1',
        );
        await pumpUntilFound(
          tester,
          find.descendant(of: playerScreen, matching: find.text('Signal One')),
        );

        // Queue tab is player_mode_tab_2 (player_mode_tab_1 is Lyrics).
        final queueTab = find.byKey(const ValueKey('player_mode_tab_2'));
        await pumpUntilFound(tester, queueTab);
        await tester.tap(queueTab);
        final queueView = find.byKey(const ValueKey('player_tab_queue'));
        await pumpUntilFound(tester, queueView);
        await pumpUntilFound(
          tester,
          find.descendant(of: queueView, matching: find.text('Signal One')),
        );
        await pumpUntilFound(
          tester,
          find.descendant(of: queueView, matching: find.text('Signal Two')),
        );
        await pumpUntilFound(
          tester,
          find.descendant(of: queueView, matching: find.text('Signal Three')),
        );

        await playerSvc.stop();
        await pumpUntilCondition(
          tester,
          () => !playerSvc.currentState.isPlaying,
          reason: 'Player must stop cleanly',
        );

        env.errorRecorder.expectNoErrors(tester, context: 'Flow D complete');
      },
    );

    testWidgets(
      'Flow E: Settings Bento grid renders and 4+ sub-pages open and return cleanly',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.settings,
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.settings);
        await pumpUntilFound(tester, find.byType(SettingsScreen));

        Future<void> openAndVerifySubPage(
          String cardTitle,
          Finder expectedContent,
        ) async {
          final card = find.text(cardTitle);
          await tester.scrollUntilVisible(
            card,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await pumpUntilFound(tester, card);
          await tester.tap(card);
          await pumpUntilFound(tester, expectedContent);
          env.errorRecorder.expectNoErrors(tester, context: 'Settings -> $cardTitle');

          final backBtn = find.byIcon(Icons.arrow_back_rounded);
          await pumpUntilFound(tester, backBtn);
          await tester.tap(backBtn.first);
          await pumpUntilFound(tester, find.byType(SettingsScreen));
        }

        await openAndVerifySubPage('Playback', find.text('Resume Playback'));
        await openAndVerifySubPage('Equalizer', find.byType(EqualizerScreen));
        await openAndVerifySubPage(
          'Downloads, storage',
          find.text('Scan / Rescan Music'),
        );
        await openAndVerifySubPage('App', find.text('Language'));
        await openAndVerifySubPage('About', find.text('Supported Formats'));

        env.errorRecorder.expectNoErrors(tester, context: 'Flow E complete');
      },
    );

    testWidgets(
      'Flow F1: Database unavailable renders ErrorStateView without uncaught exceptions',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.library,
          songRepositoryFactory: (db) => FailingSongRepository(
            db,
            StateError('Database unavailable'),
          ),
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.library);
        await pumpUntilFound(tester, find.byType(LibraryScreen));

        final songsChip = find.widgetWithText(ChoiceChip, 'Songs');
        await pumpUntilFound(tester, songsChip);
        await tester.ensureVisible(songsChip);
        await tester.pump();
        await tester.tap(songsChip);

        await pumpUntilFound(
          tester,
          find.byType(ErrorStateView),
          timeout: const Duration(seconds: 6),
          reason:
              'Library Songs view should display ErrorStateView when songRepositoryProvider fails',
        );

        env.errorRecorder.expectNoErrors(tester, context: 'Flow F1 DB error');
      },
    );

    testWidgets(
      'Flow F2: MediaStore permission denied displays graceful access-off UI',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.library,
          audioPermissionGranted: false,
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.library);
        await pumpUntilFound(tester, find.byType(LibraryScreen));

        await pumpUntilFound(tester, find.text('Local files'));
        await pumpUntilFound(tester, find.text('0 saved · access off'));

        await tester.tap(find.text('Local files'));
        await pumpUntilFound(tester, find.text('MediaStore access is off'));
        await pumpUntilFound(tester, find.byIcon(Icons.folder_off_rounded));

        env.errorRecorder.expectNoErrors(tester, context: 'Flow F2 permission denied');
      },
    );

    testWidgets(
      'Flow F3: Empty DB and unmatched search query render EmptyStateView cleanly',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.search,
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.search);
        await pumpUntilFound(tester, find.byType(SearchScreen));

        final searchField = find.byType(TextField);
        await pumpUntilFound(tester, searchField);
        await tester.enterText(searchField, 'zzznomatch999');
        await tester.testTextInput.receiveAction(TextInputAction.search);

        await pumpUntilFound(tester, find.byType(EmptyStateView));
        expect(find.text('No Results Found'), findsOneWidget);

        env.errorRecorder.expectNoErrors(tester, context: 'Flow F3 empty search');
      },
    );

    testWidgets(
      'Flow F4: Network unavailable renders offline ErrorStateView and keeps nav responsive',
      (tester) async {
        final env = await IntegrationTestEnv.create(
          initialRoute: AppRoutes.home,
          homeFeedError: const SocketException('Network unavailable'),
        );
        addTearDown(env.dispose);

        await env.mountAt(tester, AppRoutes.home);
        await pumpUntilFound(tester, find.byType(HomeScreen));
        await pumpUntilFound(tester, find.byType(ErrorStateView));
        expect(
          find.textContaining('No internet connection'),
          findsOneWidget,
        );

        // Navigation must remain responsive after network error.
        await tapPrimaryNavTab(
          tester,
          route: AppRoutes.library,
          fallbackIcon: Icons.library_music_outlined,
        );
        await pumpUntilFound(tester, find.byType(LibraryScreen));

        env.errorRecorder.expectNoErrors(tester, context: 'Flow F4 network error');
      },
    );
  });
}
