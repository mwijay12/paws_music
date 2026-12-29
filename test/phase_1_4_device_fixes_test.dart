import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:paws_music/core/constants/app_constants.dart';
import 'package:paws_music/core/routes/app_router.dart';
import 'package:paws_music/core/services/database/app_database.dart';
import 'package:paws_music/core/services/music/music_library_service.dart';
import 'package:paws_music/core/services/update/update_models.dart';
import 'package:paws_music/core/services/youtube/youtube_auth_service.dart';
import 'package:paws_music/main.dart' show pawsProviderRetry;
import 'package:paws_music/models/song.dart';
import 'package:paws_music/providers/database_provider.dart';
import 'package:paws_music/providers/discovery_provider.dart';
import 'package:paws_music/providers/library_provider.dart';
import 'package:paws_music/providers/online_music_provider.dart';
import 'package:paws_music/providers/player_provider.dart';
import 'package:paws_music/providers/settings_provider.dart';
import 'package:paws_music/providers/update_provider.dart';
import 'package:paws_music/repositories/album_repository.dart';
import 'package:paws_music/repositories/artist_repository.dart';
import 'package:paws_music/repositories/playlist_repository.dart';
import 'package:paws_music/repositories/settings_repository.dart';
import 'package:paws_music/repositories/song_repository.dart';
import 'package:paws_music/screens/library/library_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _IdleUpdateNotifier extends UpdateNotifier {
  @override
  UpdateState build() => const UpdateState();
}

class _SignedOutYtmAccountNotifier extends YtmAccountNotifier {
  @override
  Future<YouTubeAccountSession?> build() async => null;
}

Song _makeSong({
  required String id,
  required String title,
  required String artist,
  String album = 'Test Album',
  String? filePath,
}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: album,
    albumArtist: artist,
    genre: 'Pop',
    year: 2026,
    trackNumber: 1,
    discNumber: 1,
    duration: 180000,
    filePath: filePath ?? '/music/$id.mp3',
    fileName: '$id.mp3',
    format: 'MP3',
    bitrate: 192,
    sampleRate: 44100,
    fileSize: 1024000,
    artworkPath: null,
    dateAdded: DateTime(2026, 12, 29),
    playCount: 0,
    isFavorite: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 1.4 Reliability & Real-Device UX Fixes', () {
    test('pawsProviderRetry fails fast on DB/offline/domain errors and bounds transient retries', () {
      expect(pawsProviderRetry(0, StateError('db')), isNull);
      expect(
        pawsProviderRetry(
          0,
          SqliteException(extendedResultCode: 1, message: 'disk I/O error'),
        ),
        isNull,
      );
      expect(pawsProviderRetry(0, const FormatException('bad json')), isNull);
      expect(pawsProviderRetry(0, const FileSystemException('missing')), isNull);
      expect(pawsProviderRetry(0, PlatformException(code: 'ERR')), isNull);
      expect(pawsProviderRetry(0, MusicLibraryException('denied')), isNull);
      expect(pawsProviderRetry(0, const SocketException('offline')), isNull);

      expect(
        pawsProviderRetry(0, TimeoutException('slow')),
        const Duration(milliseconds: 300),
      );
      expect(
        pawsProviderRetry(1, http.ClientException('reset')),
        const Duration(milliseconds: 900),
      );
      expect(
        pawsProviderRetry(0, const HandshakeException('tls')),
        const Duration(milliseconds: 300),
      );
      expect(pawsProviderRetry(2, TimeoutException('still slow')), isNull);
    });

    test('SongRepository.searchSongsPage escapes LIKE wildcards (%, _, \\)', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SongRepository(db);

      await repo.upsertSongs([
        _makeSong(
          id: 's_pct',
          title: '100% Pure',
          artist: 'A_B',
          album: r'C:\Mix',
          filePath: '/music/pct.mp3',
        ),
        _makeSong(
          id: 's_other',
          title: '1000 Nights',
          artist: 'AxB',
          album: 'Normal',
          filePath: '/music/other.mp3',
        ),
      ]);

      final pctResults = await repo.searchSongsPage(
        query: '100%',
        limit: 20,
        offset: 0,
      );
      expect(pctResults.map((s) => s.id), ['s_pct']);

      final underResults = await repo.searchSongsPage(
        query: 'A_B',
        limit: 20,
        offset: 0,
      );
      expect(underResults.map((s) => s.id), ['s_pct']);

      final slashResults = await repo.searchSongsPage(
        query: r'C:\Mix',
        limit: 20,
        offset: 0,
      );
      expect(slashResults.map((s) => s.id), ['s_pct']);
    });

    testWidgets(
      'LibraryScreen Add/Scan bottom sheet renders on root navigator above MiniPlayer and accepts taps',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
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

        final activeSong = _makeSong(
          id: 'active_1',
          title: 'Active MiniPlayer Track',
          artist: 'Active Artist',
        );

        final router = GoRouter(
          initialLocation: AppRoutes.library,
          routes: [
            ShellRoute(
              builder: (context, state, child) => AppShell(child: child),
              routes: [
                GoRoute(
                  path: AppRoutes.library,
                  builder: (context, state) => const LibraryScreen(),
                ),
              ],
            ),
            GoRoute(
              path: AppRoutes.player,
              builder: (context, state) => const Scaffold(
                body: Center(child: Text('PlayerRoute')),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              songRepositoryProvider.overrideWithValue(songRepo),
              albumRepositoryProvider.overrideWithValue(albumRepo),
              artistRepositoryProvider.overrideWithValue(artistRepo),
              playlistRepositoryProvider.overrideWithValue(playlistRepo),
              settingsRepositoryProvider.overrideWithValue(settingsRepo),
              updateStateProvider.overrideWith(_IdleUpdateNotifier.new),
              permissionsStatusProvider.overrideWith(
                (ref) async => {'audio': true, 'storage': true},
              ),
              ytmAccountProvider.overrideWith(_SignedOutYtmAccountNotifier.new),
              currentSongProvider.overrideWith(
                (ref) => Stream.value(activeSong),
              ),
              isPlayingProvider.overrideWith((ref) => Stream.value(false)),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Active MiniPlayer Track'), findsOneWidget);

        await tester.tap(find.byTooltip('Add or Scan Music'));
        await tester.pumpAndSettle();

        final scanTile = find.text('Scan Local Music');
        expect(scanTile, findsOneWidget);

        // Tapping Scan Local Music must hit the bottom sheet (root navigator)
        // rather than being intercepted by MiniPlayer and opening PlayerRoute.
        await tester.tap(scanTile);
        await tester.pumpAndSettle();

        expect(find.text('PlayerRoute'), findsNothing);
      },
    );
  });
}
