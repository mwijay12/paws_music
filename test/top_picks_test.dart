import 'package:flutter_test/flutter_test.dart';
import 'package:paws_music/models/song.dart';
import 'package:paws_music/providers/library_provider.dart';
import 'package:paws_music/widgets/top_picks_widgets.dart';

Song _song(String id) => Song(
      id: id,
      title: 'Track $id',
      artist: 'Artist $id',
      album: 'Album $id',
      albumArtist: 'Artist $id',
      genre: 'Pop',
      year: 2025,
      trackNumber: 1,
      discNumber: 1,
      duration: 180000,
      filePath: '/storage/music/$id.mp3',
      fileName: '$id.mp3',
      format: 'MP3',
      bitrate: 320,
      sampleRate: 44100,
      fileSize: 4000000,
      artworkPath: null,
      dateAdded: DateTime(2025, 1, 1),
      playCount: 0,
      isFavorite: false,
    );

void main() {
  group('pickLocalTopPicks', () {
    test('interleaves the four personal signals round-robin', () {
      final picks = pickLocalTopPicks(
        mostPlayed: [_song('m1'), _song('m2')],
        recentlyPlayed: [_song('r1'), _song('r2')],
        recentlyAdded: [_song('a1')],
        favorites: [_song('f1')],
      );
      expect(
        picks.map((s) => s.id).toList(),
        ['m1', 'r1', 'a1', 'f1', 'm2', 'r2'],
      );
    });

    test('de-duplicates by id across sources', () {
      final picks = pickLocalTopPicks(
        mostPlayed: [_song('x'), _song('y')],
        recentlyPlayed: [_song('x'), _song('z')],
        recentlyAdded: const [],
        favorites: const [],
      );
      expect(picks.map((s) => s.id).toList(), ['x', 'y', 'z']);
    });

    test('respects the count cap and empty inputs', () {
      final picks = pickLocalTopPicks(
        mostPlayed: [_song('1'), _song('2'), _song('3')],
        recentlyPlayed: const [],
        recentlyAdded: const [],
        favorites: const [],
        count: 2,
      );
      expect(picks.length, 2);
      expect(
        pickLocalTopPicks(
          mostPlayed: const [],
          recentlyPlayed: const [],
          recentlyAdded: const [],
          favorites: const [],
        ),
        isEmpty,
      );
    });
  });

  group('buildLocalMixes', () {
    HomeScreenData data({
      List<Song> mostPlayed = const [],
      List<Song> recentlyPlayed = const [],
      List<Song> recentlyAdded = const [],
      List<Song> favorites = const [],
    }) =>
        HomeScreenData(
          recentlyPlayed: recentlyPlayed,
          recentlyAdded: recentlyAdded,
          favorites: favorites,
          mostPlayed: mostPlayed,
          continueListening: const [],
        );

    test('builds top, favorites and fresh mixes in order', () {
      final mixes = buildLocalMixes(data(
        mostPlayed: [_song('t1')],
        favorites: [_song('f1')],
        recentlyAdded: [_song('n1')],
      ));
      expect(mixes.map((m) => m.key).toList(), ['top', 'favorites', 'fresh']);
    });

    test('tops up the top mix with recent plays, de-duplicated', () {
      final mixes = buildLocalMixes(data(
        mostPlayed: [_song('a')],
        recentlyPlayed: [_song('a'), _song('b')],
      ));
      expect(mixes.single.key, 'top');
      expect(mixes.single.songs.map((s) => s.id).toList(), ['a', 'b']);
    });

    test('drops empty mixes entirely', () {
      expect(buildLocalMixes(data()), isEmpty);
      final mixes = buildLocalMixes(data(favorites: [_song('f')]));
      expect(mixes.map((m) => m.key).toList(), ['favorites']);
    });
  });
}
