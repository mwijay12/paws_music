import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/constants/app_constants.dart';
import '../models/song.dart';
import '../providers/library_provider.dart';
import '../providers/player_provider.dart';
import '../providers/settings_provider.dart';
import 'artwork_image.dart';

/// Local discovery shelves for Home & Library, inspired by Mosix
/// Music Player's "Top Picks for You" banner shelf and animated mix
/// cards — but fed entirely by the on-device library (most played,
/// recently played, favorites, freshly added). No network needed,
/// and both sections collapse to nothing while the library is empty
/// or still loading.

bool get _isTestEnv => Platform.environment.containsKey('FLUTTER_TEST');

List<Song> _dedupById(Iterable<Song> songs) {
  final seen = <String>{};
  final out = <Song>[];
  for (final song in songs) {
    if (seen.add(song.id)) out.add(song);
  }
  return out;
}

/// Picks up to [count] local songs for the Top Picks shelf by
/// round-robin interleaving the four personal signals (most played,
/// recently played, recently added, favorites), de-duplicated by id.
/// Deterministic for a given library state.
List<Song> pickLocalTopPicks({
  required List<Song> mostPlayed,
  required List<Song> recentlyPlayed,
  required List<Song> recentlyAdded,
  required List<Song> favorites,
  int count = 9,
}) {
  final sources = <List<Song>>[
    mostPlayed,
    recentlyPlayed,
    recentlyAdded,
    favorites,
  ];
  final seen = <String>{};
  final out = <Song>[];
  var round = 0;
  var progressed = true;
  while (out.length < count && progressed) {
    progressed = false;
    for (final source in sources) {
      if (out.length >= count) break;
      if (round < source.length) {
        progressed = true;
        final song = source[round];
        if (seen.add(song.id)) out.add(song);
      }
    }
    round++;
  }
  return out;
}

/// One auto-built local mix. [key] is `top`, `favorites` or `fresh`
/// and selects the card title, icon and gradient in the UI.
class LocalMix {
  const LocalMix({required this.key, required this.songs});

  final String key;
  final List<Song> songs;
}

/// The three personal mixes shown as animated cards: most played
/// (topped up with recent plays), favorites, and freshly added.
List<LocalMix> buildLocalMixes(HomeScreenData data) {
  final mixes = <LocalMix>[
    LocalMix(
      key: 'top',
      songs: _dedupById([...data.mostPlayed, ...data.recentlyPlayed]).take(30).toList(),
    ),
    LocalMix(key: 'favorites', songs: data.favorites.take(30).toList()),
    LocalMix(key: 'fresh', songs: data.recentlyAdded.take(30).toList()),
  ];
  return mixes.where((mix) => mix.songs.isNotEmpty).toList();
}

/// Staggered fade + slide-up entrance (Mosix-style list reveals).
/// Each item starts [baseDelay] + index * [stepDelay] later.
/// Respects system reduced-motion and settles instantly when
/// animations are disabled.
class StaggeredReveal extends StatefulWidget {
  const StaggeredReveal({
    super.key,
    required this.index,
    required this.child,
    this.baseDelay = const Duration(milliseconds: 40),
    this.stepDelay = const Duration(milliseconds: 55),
    this.duration = const Duration(milliseconds: 420),
  });

  final int index;
  final Widget child;
  final Duration baseDelay;
  final Duration stepDelay;
  final Duration duration;

  @override
  State<StaggeredReveal> createState() => _StaggeredRevealState();
}

class _StaggeredRevealState extends State<StaggeredReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _progress;

  @override
  void initState() {
    super.initState();
    final clampedIndex = widget.index.clamp(0, 8);
    final delay = widget.baseDelay + widget.stepDelay * clampedIndex;
    final total = delay + widget.duration;
    final begin = total.inMilliseconds <= 0
        ? 0.0
        : (delay.inMilliseconds / total.inMilliseconds).clamp(0.0, 0.95);
    _controller = AnimationController(vsync: this, duration: total);
    _progress = CurvedAnimation(
      parent: _controller,
      curve: Interval(begin, 1, curve: Curves.easeOutCubic),
    );
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return AnimatedBuilder(
      animation: _progress,
      child: widget.child,
      builder: (context, child) {
        final t = _progress.value;
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 16),
            child: child,
          ),
        );
      },
    );
  }
}

void _playLocalQueue(
  BuildContext context,
  WidgetRef ref,
  Song song,
  List<Song> queue,
  void Function(Song song, List<Song> queue)? onSongTap,
) {
  HapticFeedback.lightImpact();
  if (onSongTap != null) {
    onSongTap(song, queue);
    return;
  }
  final startIndex = queue.indexWhere((s) => s.id == song.id);
  unawaited(
    ref.read(audioPlayerServiceProvider).playQueue(
          queue,
          startIndex: startIndex >= 0 ? startIndex : 0,
        ),
  );
  context.push(AppRoutes.player);
}

/// "Top Picks for You": a horizontal shelf of wide banner cards
/// built from the listener's own local library.
class TopPicksForYouSection extends ConsumerWidget {
  const TopPicksForYouSection({super.key, this.onSongTap});

  final void Function(Song song, List<Song> queue)? onSongTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final data = ref.watch(homeScreenDataProvider).asData?.value;
    if (data == null) return const SizedBox.shrink();
    final picks = pickLocalTopPicks(
      mostPlayed: data.mostPlayed,
      recentlyPlayed: data.recentlyPlayed,
      recentlyAdded: data.recentlyAdded,
      favorites: data.favorites,
    );
    if (picks.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF7C5CFF), Color(0xFF00C2D1)],
                  ),
                ),
                child: const Icon(
                  Icons.auto_awesome_rounded,
                  size: 17,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                strings.topPicksForYou,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              Text(
                '${picks.length} ${strings.itemsCountWord}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 158,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: picks.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final song = picks[index];
              return StaggeredReveal(
                index: index,
                child: _TopPickBannerCard(
                  song: song,
                  onTap: () =>
                      _playLocalQueue(context, ref, song, picks, onSongTap),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }
}

class _TopPickBannerCard extends StatelessWidget {
  const _TopPickBannerCard({required this.song, required this.onTap});

  final Song song;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final artwork = song.artworkPath;
    final hasArtwork = artwork != null && artwork.isNotEmpty;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          width: 272,
          height: 158,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (hasArtwork)
                  ArtworkImage(
                    artworkPath: artwork,
                    width: 272,
                    height: 158,
                    placeholder: const _BannerGradientFallback(),
                  )
                else
                  const _BannerGradientFallback(),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.82),
                      ],
                      stops: const [0.32, 1],
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  top: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.22),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.bolt_rounded,
                          size: 12,
                          color: Colors.white,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'TOP PICK',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 14,
                  right: 64,
                  bottom: 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: 0.75),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.28),
                      ),
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      size: 22,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BannerGradientFallback extends StatelessWidget {
  const _BannerGradientFallback();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF7C5CFF), Color(0xFF2D9CDB), Color(0xFF00C2D1)],
        ),
      ),
      child: const Center(
        child: Icon(
          Icons.music_note_rounded,
          size: 56,
          color: Colors.white54,
        ),
      ),
    );
  }
}

/// "Mixes for You": three animated gradient glass cards (top mix,
/// favorites mix, fresh mix) built from the local library.
class MixesForYouSection extends ConsumerWidget {
  const MixesForYouSection({super.key, this.onPlayMix});

  final void Function(List<Song> songs)? onPlayMix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final data = ref.watch(homeScreenDataProvider).asData?.value;
    if (data == null) return const SizedBox.shrink();
    final mixes = buildLocalMixes(data);
    if (mixes.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFFF5E8A), Color(0xFFFF9E5E)],
                  ),
                ),
                child: const Icon(
                  Icons.queue_music_rounded,
                  size: 17,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                strings.mixesForYou,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < mixes.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: StaggeredReveal(
                    index: i,
                    child: _MixCard(
                      mix: mixes[i],
                      title: switch (mixes[i].key) {
                        'favorites' => strings.favoritesMix,
                        'fresh' => strings.freshMix,
                        _ => strings.yourTopMix,
                      },
                      subtitle:
                          '${mixes[i].songs.length} ${strings.itemsCountWord}',
                      onTap: () {
                        HapticFeedback.lightImpact();
                        if (onPlayMix != null) {
                          onPlayMix!(mixes[i].songs);
                        } else {
                          unawaited(
                            ref
                                .read(audioPlayerServiceProvider)
                                .playQueue(mixes[i].songs),
                          );
                          context.push(AppRoutes.player);
                        }
                      },
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }
}

class _MixCard extends StatefulWidget {
  const _MixCard({
    required this.mix,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final LocalMix mix;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  State<_MixCard> createState() => _MixCardState();
}

class _MixCardState extends State<_MixCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep;

  ({List<Color> colors, IconData icon}) get _style => switch (widget.mix.key) {
        'favorites' => (
            colors: const [Color(0xFFFF5E8A), Color(0xFFFF9E5E)],
            icon: Icons.favorite_rounded,
          ),
        'fresh' => (
            colors: const [Color(0xFF00C58E), Color(0xFF2D9CDB)],
            icon: Icons.fiber_new_rounded,
          ),
        _ => (
            colors: const [Color(0xFF7C5CFF), Color(0xFF00C2D1)],
            icon: Icons.local_fire_department_rounded,
          ),
      };

  @override
  void initState() {
    super.initState();
    _sweep = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isTestEnv) return;
      if (MediaQuery.disableAnimationsOf(context)) return;
      _sweep.repeat();
    });
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = _style;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          height: 122,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: style.colors,
            ),
            boxShadow: [
              BoxShadow(
                color: style.colors.first.withValues(alpha: 0.35),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Stack(
              children: [
                AnimatedBuilder(
                  animation: _sweep,
                  builder: (context, _) {
                    final t = _sweep.value;
                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final dx = (t * 1.7 - 0.35) * constraints.maxWidth;
                        return Positioned(
                          left: dx,
                          top: -24,
                          bottom: -24,
                          width: 52,
                          child: Transform.rotate(
                            angle: 0.35,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                  colors: [
                                    Colors.white.withValues(alpha: 0),
                                    Colors.white.withValues(alpha: 0.16),
                                    Colors.white.withValues(alpha: 0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withValues(alpha: 0.22),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Icon(style.icon, size: 18, color: Colors.white),
                      ),
                      const Spacer(),
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.8),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
