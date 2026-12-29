import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paws_music/app.dart';
import 'package:paws_music/core/constants/app_constants.dart';
import 'package:paws_music/core/l10n/app_strings.dart';
import 'package:paws_music/core/routes/app_router.dart';
import 'package:paws_music/core/services/audio/audio_player_service.dart';
import 'package:paws_music/core/services/database/app_database.dart';
import 'package:paws_music/core/services/update/update_models.dart';
import 'package:paws_music/core/services/youtube/youtube_auth_service.dart';
import 'package:paws_music/core/services/youtube/youtube_innertube_service.dart';
import 'package:paws_music/models/song.dart';
import 'package:paws_music/providers/database_provider.dart';
import 'package:paws_music/providers/online_music_provider.dart';
import 'package:paws_music/providers/settings_provider.dart';
import 'package:paws_music/providers/update_provider.dart';
import 'package:paws_music/repositories/song_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Generates a valid 44.1 kHz, 16-bit, mono PCM silent `.wav` file on disk
/// so real ExoPlayer playback works deterministically with zero network or
/// personal device audio dependency.
Future<File> generateSilentWavFile(
  Directory dir,
  String name, {
  int durationSeconds = 2,
}) async {
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  const sampleRate = 44100;
  const channels = 1;
  const bitsPerSample = 16;
  const byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
  const blockAlign = channels * (bitsPerSample ~/ 8);
  final dataSize = byteRate * durationSeconds;
  final fileSize = 36 + dataSize;

  final header = ByteData(44);
  void writeAscii(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      header.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  header.setUint32(4, fileSize, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little); // PCM subchunk size
  header.setUint16(20, 1, Endian.little); // PCM audio format
  header.setUint16(22, channels, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, byteRate, Endian.little);
  header.setUint16(32, blockAlign, Endian.little);
  header.setUint16(34, bitsPerSample, Endian.little);
  writeAscii(36, 'data');
  header.setUint32(40, dataSize, Endian.little);

  final file = File('${dir.path}${Platform.pathSeparator}$name');
  final bytes = Uint8List(44 + dataSize);
  bytes.setRange(0, 44, header.buffer.asUint8List());
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

/// Captures all Flutter framework errors raised during an integration test and
/// restores the previous [FlutterError.onError] handler on [dispose].
class IntegrationErrorRecorder {
  IntegrationErrorRecorder() : _previousOnError = FlutterError.onError {
    FlutterError.onError = (FlutterErrorDetails details) {
      _errors.add(details);
      _previousOnError?.call(details);
    };
  }

  final FlutterExceptionHandler? _previousOnError;
  final List<FlutterErrorDetails> _errors = <FlutterErrorDetails>[];
  bool _disposed = false;

  List<FlutterErrorDetails> get errors => List.unmodifiable(_errors);

  void expectNoErrors(WidgetTester tester, {String? context}) {
    final pendingException = tester.takeException();
    final suffix = context == null ? '' : ' [$context]';
    if (pendingException != null) {
      fail('Unexpected framework exception$suffix: $pendingException');
    }
    if (_errors.isNotEmpty) {
      final summary = _errors
          .map((e) => '${e.exceptionAsString()}\n${e.stack ?? ''}'.trim())
          .join('\n---\n');
      fail('Unexpected FlutterError(s) recorded$suffix:\n$summary');
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    FlutterError.onError = _previousOnError;
  }
}

/// Pumps frames until [condition] returns `true` or throws [TestFailure].
Future<void> pumpUntilCondition(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 12),
  Duration step = const Duration(milliseconds: 100),
}) async {
  final stopwatch = Stopwatch()..start();
  while (stopwatch.elapsed < timeout) {
    await tester.pump(step);
    if (condition()) {
      return;
    }
  }
  await tester.pump();
  if (condition()) {
    return;
  }
  fail(
    'Timed out after ${timeout.inMilliseconds}ms waiting for condition: $reason',
  );
}

/// Pumps frames until [finder] matches at least one widget or throws.
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 12),
  Duration step = const Duration(milliseconds: 100),
  String? reason,
}) {
  return pumpUntilCondition(
    tester,
    () => finder.evaluate().isNotEmpty,
    reason: reason ?? 'finder to match: $finder',
    timeout: timeout,
    step: step,
  );
}

/// Pumps frames until [finder] matches zero widgets or throws.
Future<void> pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 12),
  Duration step = const Duration(milliseconds: 100),
  String? reason,
}) {
  return pumpUntilCondition(
    tester,
    () => finder.evaluate().isEmpty,
    reason: reason ?? 'finder to disappear: $finder',
    timeout: timeout,
    step: step,
  );
}

class _IdleUpdateNotifier extends UpdateNotifier {
  @override
  UpdateState build() => const UpdateState();

  @override
  Future<bool> checkForUpdates({bool isManual = false}) async => false;

  @override
  Future<void> onAppResumed() async {}
}

class _SignedOutYtmAccountNotifier extends YtmAccountNotifier {
  @override
  Future<YouTubeAccountSession?> build() async => null;
}

class _StubYtmHomeFeedNotifier extends YtmHomeFeedNotifier {
  _StubYtmHomeFeedNotifier({this.error});

  final Object? error;

  @override
  Future<YtmHomeFeedState> build() async {
    if (error != null) {
      throw error!;
    }
    return const YtmHomeFeedState();
  }

  @override
  Future<void> refresh({bool force = false}) async {
    if (error != null) {
      state = AsyncError<YtmHomeFeedState>(error!, StackTrace.current);
      return;
    }
    state = const AsyncData<YtmHomeFeedState>(YtmHomeFeedState());
  }

  @override
  Future<void> loadMore() async {}

  @override
  Future<void> selectChip(YtmHomeChip chip) async {}

  @override
  Future<void> syncIfStale({Duration maxAge = const Duration(minutes: 2)}) async {}
}

class _StubYtmNewFeedNotifier extends YtmNewFeedNotifier {
  @override
  Future<YtmHomeFeedState> build() async => const YtmHomeFeedState();

  @override
  Future<void> refresh({bool force = false}) async {
    state = const AsyncData<YtmHomeFeedState>(YtmHomeFeedState());
  }

  @override
  Future<void> loadMore() async {}

  @override
  Future<void> selectChip(YtmHomeChip chip) async {}

  @override
  Future<void> syncIfStale({Duration maxAge = const Duration(minutes: 10)}) async {}
}

class _StubYtmRadioFeedNotifier extends YtmRadioFeedNotifier {
  @override
  Future<YtmRadioFeedState> build() async => const YtmRadioFeedState();

  @override
  Future<void> refresh({bool force = false}) async {
    state = const AsyncData<YtmRadioFeedState>(YtmRadioFeedState());
  }

  @override
  Future<void> loadMore() async {}

  @override
  Future<void> selectMood(YtmMoodCategory? category) async {}

  @override
  Future<void> selectChip(YtmMoodCategory category) async {}

  @override
  Future<void> syncIfStale({Duration maxAge = const Duration(minutes: 10)}) async {}
}

class _FixedAppLanguageNotifier extends AppLanguageNotifier {
  _FixedAppLanguageNotifier(this._language);

  final AppLanguage _language;

  @override
  Future<AppLanguage> build() async => _language;
}

/// Throws [failure] on song repository reads to verify DB error handling paths
/// without mutating production code.
class FailingSongRepository extends SongRepository {
  FailingSongRepository(super.database, this.failure);

  final Object failure;

  Never _fail() => throw failure;

  @override
  Future<List<Song>> getAllSongs() async => _fail();

  @override
  Future<int> getSongCount() async => _fail();

  @override
  Future<List<Song>> getSongsPage({
    required int limit,
    required int offset,
    String sortBy = 'title',
    bool ascending = true,
  }) async =>
      _fail();

  @override
  Future<Song?> getSongById(String id) async => _fail();

  @override
  Future<List<Song>> getSongsByIds(List<String> ids) async => _fail();

  @override
  Future<List<Song>> searchSongsPage({
    required String query,
    required int limit,
    required int offset,
    String sortBy = 'title',
    bool ascending = true,
  }) async =>
      _fail();

  @override
  Future<int> getDownloadedSongCount() async => _fail();

  @override
  Future<int> getLocalDeviceSongCount() async => _fail();

  @override
  Future<List<Song>> getDownloadedSongs({
    int limit = 500,
    int offset = 0,
  }) async =>
      _fail();

  @override
  Future<Set<String>> getDownloadedSongIds() async => _fail();

  @override
  Future<List<Song>> getSongsByAlbum(String albumName) async => _fail();

  @override
  Future<List<Song>> getSongsByArtist(String artistName) async => _fail();

  @override
  Future<List<Song>> getSongsByGenre(String genreName) async => _fail();

  @override
  Future<List<Song>> searchSongs(String query, {int limit = 50}) async => _fail();

  @override
  Future<Map<String, int>> getGenres() async => _fail();
}

/// Deterministic test harness that boots the real [App], [AppRouter.router],
/// [AppDatabase] (in-memory SQLite), repositories, and [AudioPlayerService]
/// while isolating only external network / OS permission edges.
class IntegrationTestEnv {
  IntegrationTestEnv._({
    required this.database,
    required this.songRepository,
    required this.errorRecorder,
    required this.audioPermissionGranted,
    required this.homeFeedError,
  });

  final AppDatabase database;
  final SongRepository songRepository;
  final IntegrationErrorRecorder errorRecorder;
  final bool audioPermissionGranted;
  final Object? homeFeedError;

  static Future<IntegrationTestEnv> create({
    bool audioPermissionGranted = true,
    Object? homeFeedError,
    SongRepository Function(AppDatabase db)? songRepositoryFactory,
    String initialRoute = AppRoutes.home,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();

    await AudioPlayerService.instance.stop();
    await AudioPlayerService.instance.clearQueue();

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final songRepo = songRepositoryFactory?.call(db) ?? SongRepository(db);
    final errorRecorder = IntegrationErrorRecorder();

    if (AppRouter.router.routerDelegate.navigatorKey.currentContext != null) {
      AppRouter.router.go(initialRoute);
    }

    return IntegrationTestEnv._(
      database: db,
      songRepository: songRepo,
      errorRecorder: errorRecorder,
      audioPermissionGranted: audioPermissionGranted,
      homeFeedError: homeFeedError,
    );
  }

  /// Mounts the app with a fresh [ProviderScope] (disabling Riverpod 3 auto-retry
  /// so error-path tests assert immediate failure states cleanly) and navigates
  /// deterministically to [route] once the router context is attached.
  Future<void> mountAt(WidgetTester tester, String route) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();
    AppRouter.router.go(route);
    await tester.pump();
  }

  Widget buildApp() {
    return ProviderScope(
      key: UniqueKey(),
      retry: (retryCount, error) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        songRepositoryProvider.overrideWithValue(songRepository),
        appLanguageProvider.overrideWith(
          () => _FixedAppLanguageNotifier(AppLanguage.en),
        ),
        updateStateProvider.overrideWith(_IdleUpdateNotifier.new),
        ytmAccountProvider.overrideWith(_SignedOutYtmAccountNotifier.new),
        ytmHomeFeedProvider.overrideWith(
          () => _StubYtmHomeFeedNotifier(error: homeFeedError),
        ),
        ytmNewFeedProvider.overrideWith(_StubYtmNewFeedNotifier.new),
        ytmRadioFeedProvider.overrideWith(_StubYtmRadioFeedNotifier.new),
        ytmUnifiedSearchProvider.overrideWith(
          (ref, args) async => const YtmSearchResult(),
        ),
        permissionsStatusProvider.overrideWith(
          (ref) async => <String, bool>{
            'audio': audioPermissionGranted,
            'storage': audioPermissionGranted,
            'notification': true,
          },
        ),
      ],
      child: const App(),
    );
  }

  Song buildSong({
    required String id,
    required String title,
    required String artist,
    String album = 'Integration Test Album',
    String genre = 'Ambient',
    int durationMs = 2000,
    String? filePath,
    String format = 'WAV',
  }) {
    final resolvedPath = filePath ?? '/tmp/$id.wav';
    return Song(
      id: id,
      title: title,
      artist: artist,
      album: album,
      albumArtist: artist,
      genre: genre,
      year: 2026,
      trackNumber: 1,
      discNumber: 1,
      duration: durationMs,
      filePath: resolvedPath,
      fileName: resolvedPath.split(Platform.pathSeparator).last,
      format: format,
      bitrate: 705,
      sampleRate: 44100,
      fileSize: 176444,
      artworkPath: null,
      dateAdded: DateTime(2026, 1, 1),
      playCount: 0,
      isFavorite: false,
    );
  }

  Future<void> seedSongs(List<Song> songs) async {
    for (final song in songs) {
      await database.into(database.musicSongs).insert(song.toCompanion());
    }
  }

  Future<String> seedPlaylist({
    required String name,
    String description = '',
    List<Song> songs = const <Song>[],
  }) async {
    final playlistId = await database.transaction(() async {
      final id = 'pl_${DateTime.now().microsecondsSinceEpoch}';
      await database.into(database.playlists).insert(
            PlaylistsCompanion.insert(
              id: id,
              name: name,
              description: Value(description),
            ),
          );
      for (var i = 0; i < songs.length; i++) {
        await database.into(database.playlistEntries).insert(
              PlaylistEntriesCompanion.insert(
                playlistId: id,
                songId: songs[i].id,
                position: Value(i),
              ),
            );
      }
      return id;
    });
    return playlistId;
  }

  /// Navigates cleanly to [route] using the active router when mounted.
  Future<void> goTo(WidgetTester tester, String route) async {
    AppRouter.router.go(route);
    await tester.pump();
  }

  Future<void> dispose() async {
    try {
      await AudioPlayerService.instance.stop();
      await AudioPlayerService.instance.clearQueue();
    } catch (_) {}
    await database.close();
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    errorRecorder.dispose();
  }
}

/// Ensures the primary navigation widget renders (bottom floating pill bar on
/// phones or navigation rail on wide screens).
Finder findPrimaryNav() {
  final pill = find.byKey(const Key('floating_pill_nav_bar'));
  if (pill.evaluate().isNotEmpty) return pill;
  return find.byKey(const ValueKey('adaptive_navigation_rail'));
}

/// Taps a primary nav tab strictly by route key (phone) or rail icon/label.
Future<void> tapPrimaryNavTab(
  WidgetTester tester, {
  required String route,
  required IconData fallbackIcon,
}) async {
  final tabByKey = find.byKey(ValueKey('nav_tab_$route'));
  if (tabByKey.evaluate().isNotEmpty) {
    await tester.tap(tabByKey);
    await tester.pump();
    return;
  }
  final rail = find.byKey(const ValueKey('adaptive_navigation_rail'));
  expect(
    rail,
    findsOneWidget,
    reason: 'Expected either nav_tab_$route or adaptive_navigation_rail',
  );
  final iconInRail = find.descendant(of: rail, matching: find.byIcon(fallbackIcon));
  expect(
    iconInRail,
    findsOneWidget,
    reason: 'Expected icon $fallbackIcon inside adaptive_navigation_rail for $route',
  );
  await tester.tap(iconInRail);
  await tester.pump();
}
