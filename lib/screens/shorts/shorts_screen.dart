import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';

import '../../core/l10n/app_strings.dart';
import '../../models/short_video.dart';
import '../../providers/settings_provider.dart';
import '../../providers/shorts_provider.dart';

/// Full-screen vertical Shorts feed over portrait videos downloaded
/// on this phone (MediaStore scan — see [shortsProvider]). Pages
/// snap vertically like Reels: the current clip autoplays (looping),
/// neighbours are pre-initialized, everything else is disposed to
/// keep memory flat. Tap toggles play/pause; the speaker button
/// toggles mute for all clips.
class ShortsScreen extends ConsumerStatefulWidget {
  const ShortsScreen({super.key});

  @override
  ConsumerState<ShortsScreen> createState() => _ShortsScreenState();
}

class _ShortsScreenState extends ConsumerState<ShortsScreen>
    with WidgetsBindingObserver {
  final PageController _pageController = PageController();
  final Map<int, VideoPlayerController> _controllers = {};
  final Set<int> _failedIndexes = {};
  List<ShortVideoItem> _items = const [];
  int _currentPage = 0;
  bool _muted = false;
  bool _userPaused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final controller in _controllers.values) {
      unawaited(controller.dispose());
    }
    _controllers.clear();
    _pageController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _pauseCurrent();
    } else if (state == AppLifecycleState.resumed) {
      _resumeCurrentUnlessUserPaused();
    }
  }

  void _pauseCurrent() {
    final controller = _controllers[_currentPage];
    if (controller != null && controller.value.isInitialized) {
      unawaited(controller.pause());
    }
  }

  void _resumeCurrentUnlessUserPaused() {
    if (_userPaused) return;
    final controller = _controllers[_currentPage];
    if (controller != null && controller.value.isInitialized) {
      unawaited(controller.play());
    }
  }

  VideoPlayerController _createController(ShortVideoItem item) {
    final source = item.playableSource;
    if (item.isContentUri) {
      return VideoPlayerController.networkUrl(Uri.parse(source));
    }
    return VideoPlayerController.file(File(source));
  }

  Future<void> _ensureController(int index) async {
    if (index < 0 || index >= _items.length) return;
    if (_failedIndexes.contains(index) || _controllers.containsKey(index)) {
      return;
    }
    final controller = _createController(_items[index]);
    _controllers[index] = controller;
    try {
      // Bound initialization: some downloaded videos (unusual
      // codecs/containers) can hang initialize() forever, which
      // previously left the feed on a bare spinner indefinitely.
      // A timeout lands in the failed state instead (tap to retry).
      await controller
          .initialize()
          .timeout(const Duration(seconds: 12));
      await controller.setLooping(true);
      await controller.setVolume(_muted ? 0 : 1);
      if (!mounted) return;
      if (index == _currentPage && !_userPaused) {
        await controller.play();
      }
      setState(() {});
    } catch (_) {
      _failedIndexes.add(index);
      _controllers.remove(index);
      unawaited(controller.dispose());
      if (mounted) setState(() {});
    }
  }

  void _pruneControllers({required int keepAround}) {
    final stale = _controllers.keys
        .where((index) => (index - keepAround).abs() > 1)
        .toList(growable: false);
    for (final index in stale) {
      final controller = _controllers.remove(index);
      if (controller != null) unawaited(controller.dispose());
    }
  }

  void _onPageChanged(int index) {
    final previous = _controllers[_currentPage];
    if (previous != null && previous.value.isInitialized) {
      unawaited(previous.pause());
    }
    setState(() {
      _currentPage = index;
      _userPaused = false;
    });
    unawaited(_ensureController(index));
    unawaited(_ensureController(index + 1));
    unawaited(_ensureController(index - 1));
    _pruneControllers(keepAround: index);
  }

  void _togglePlay(int index) {
    // Tapping a failed video retries initialization instead of
    // doing nothing on the error tile.
    if (_failedIndexes.contains(index)) {
      setState(() => _failedIndexes.remove(index));
      unawaited(_ensureController(index));
      return;
    }
    final controller = _controllers[index];
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isPlaying) {
      unawaited(controller.pause());
      setState(() => _userPaused = true);
    } else {
      setState(() => _userPaused = false);
      unawaited(controller.play());
    }
  }

  void _toggleMute() {
    final nextMuted = !_muted;
    setState(() => _muted = nextMuted);
    for (final controller in _controllers.values) {
      if (controller.value.isInitialized) {
        unawaited(controller.setVolume(nextMuted ? 0 : 1));
      }
    }
  }

  Future<void> _refresh() async {
    ref.invalidate(shortsProvider);
    try {
      await ref.read(shortsProvider.future);
    } catch (_) {
      // Error state renders from shortsProvider itself.
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    ref.listen(shortsProvider, (_, next) {
      final items = next.asData?.value;
      if (items == null || !mounted) return;
      final firstLoad = _items.isEmpty && items.isNotEmpty;
      setState(() => _items = items);
      if (firstLoad) {
        _currentPage = 0;
        unawaited(_ensureController(0));
        unawaited(_ensureController(1));
      }
    });
    final shortsAsync = ref.watch(shortsProvider);
    final topPadding = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          shortsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, _) => _buildError(strings),
            data: (items) => items.isEmpty
                ? _buildEmpty(strings)
                : PageView.builder(
                    controller: _pageController,
                    scrollDirection: Axis.vertical,
                    itemCount: items.length,
                    onPageChanged: _onPageChanged,
                    itemBuilder: (context, index) =>
                        _buildPage(index, items[index]),
                  ),
          ),
          // Floating top bar (Reels-style) over the video surface.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(4, topPadding + 4, 12, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded,
                        color: Colors.white),
                    onPressed: () => context.pop(),
                  ),
                  Text(
                    strings.shortsTitle,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: Icon(
                      _muted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      color: Colors.white,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.35),
                    ),
                    onPressed: _toggleMute,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(AppStrings strings) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline_rounded,
                size: 56, color: Colors.white54),
            const SizedBox(height: 16),
            Text(
              strings.shortsLoadError,
              style: const TextStyle(color: Colors.white70, fontSize: 16),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(strings.retry),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(AppStrings strings) {
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.movie_filter_rounded,
                      size: 72,
                      color: Colors.white.withValues(alpha: 0.25),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      strings.shortsEmptyTitle,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      strings.shortsEmptySub,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.65),
                        fontSize: 14,
                        height: 1.45,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage(int index, ShortVideoItem item) {
    final strings = ref.read(appStringsProvider);
    final controller = _controllers[index];
    final failed = _failedIndexes.contains(index);
    final meta = [
      if (item.formattedDuration.isNotEmpty) item.formattedDuration,
      if (item.formattedSize.isNotEmpty) item.formattedSize,
    ].join(' • ');
    final accent = Theme.of(context).colorScheme.primary;

    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.black),
        if (controller != null && controller.value.isInitialized)
          _VideoSurface(controller: controller)
        else if (failed)
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.videocam_off_rounded,
                    size: 56, color: Colors.white38),
                const SizedBox(height: 14),
                Text(
                  strings.shortsLoadError,
                  style: const TextStyle(color: Colors.white54),
                ),
              ],
            ),
          )
        else
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.videocam_outlined,
                  size: 48,
                  color: Colors.white38,
                ),
                const SizedBox(height: 14),
                const SizedBox(
                  width: 34,
                  height: 34,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
              ],
            ),
          ),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _togglePlay(index),
          child: Container(color: Colors.transparent),
        ),
        if (index == _currentPage &&
            _userPaused &&
            controller != null &&
            controller.value.isInitialized)
          const Center(
            child: IgnorePointer(
              child: Icon(
                Icons.play_arrow_rounded,
                size: 84,
                color: Colors.white70,
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(18, 36, 90, 26),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.72),
                  Colors.black.withValues(alpha: 0),
                ],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.displayTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    meta,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.75),
                      fontSize: 13,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (controller != null && controller.value.isInitialized)
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: VideoProgressIndicator(
              controller,
              allowScrubbing: false,
              padding: EdgeInsets.zero,
              colors: VideoProgressColors(
                playedColor: accent,
                bufferedColor: Colors.white24,
                backgroundColor: Colors.white12,
              ),
            ),
          ),
      ],
    );
  }
}

class _VideoSurface extends StatelessWidget {
  const _VideoSurface({required this.controller});

  final VideoPlayerController controller;

  @override
  Widget build(BuildContext context) {
    final size = controller.value.size;
    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: size.width,
        height: size.height,
        child: VideoPlayer(controller),
      ),
    );
  }
}
