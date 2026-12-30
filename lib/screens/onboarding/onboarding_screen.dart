import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/settings_provider.dart';
import '../../widgets/top_picks_widgets.dart';

/// Premium first-run onboarding (Mosix-inspired): a short glass
/// tour — welcome, on-device music (incl. SnapTube downloads),
/// YouTube Music, and Shorts + synced lyrics — shown once on first
/// launch. The splash screen routes here while
/// [AppConstants.onboardingCompletedKey] is unset; finishing saves
/// the flag, asks for audio permission, and lands on Home.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingPageData {
  const _OnboardingPageData({
    required this.title,
    required this.body,
    this.icon,
    this.gradientColors,
    this.showLogo = false,
  });

  final String title;
  final String body;
  final IconData? icon;
  final List<Color>? gradientColors;
  final bool showLogo;
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _index = 0;

  static bool get _isTestEnv =>
      Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _requestAudioQuietly() async {
    try {
      await Permission.audio.request();
    } catch (_) {
      // Library screen re-asks with its own explainer if needed.
    }
  }

  Future<void> _finish() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(AppConstants.onboardingCompletedKey, true);
    } catch (_) {
      // If the flag cannot be saved, Home is still the right landing.
    }
    if (!mounted) return;
    if (!_isTestEnv) {
      unawaited(_requestAudioQuietly());
    }
    context.go(AppRoutes.home);
  }

  void _next(int pageCount) {
    HapticFeedback.selectionClick();
    if (_index >= pageCount - 1) {
      unawaited(_finish());
      return;
    }
    unawaited(
      _pageController.animateToPage(
        _index + 1,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final isLast = _index >= 3;

    final pages = <_OnboardingPageData>[
      _OnboardingPageData(
        title: strings.onboardingWelcomeTitle,
        body: strings.onboardingWelcomeBody,
        showLogo: true,
      ),
      _OnboardingPageData(
        title: strings.onboardingMusicTitle,
        body: strings.onboardingMusicBody,
        icon: Icons.library_music_rounded,
        gradientColors: const [Color(0xFF7C5CFF), Color(0xFF00C2D1)],
      ),
      _OnboardingPageData(
        title: strings.onboardingStreamTitle,
        body: strings.onboardingStreamBody,
        icon: Icons.play_circle_fill_rounded,
        gradientColors: const [Color(0xFFFF5E8A), Color(0xFFFF9E5E)],
      ),
      _OnboardingPageData(
        title: strings.onboardingPerksTitle,
        body: strings.onboardingPerksBody,
        icon: Icons.bolt_rounded,
        gradientColors: const [Color(0xFF00C58E), Color(0xFF2D9CDB)],
      ),
    ];

    return Scaffold(
      backgroundColor: semantic.surfaceBase,
      body: Stack(
        children: [
          // Ambient violet/cyan glow blobs behind the glass tour.
          Positioned(
            top: -90,
            left: -70,
            child: IgnorePointer(
              child: Container(
                width: 320,
                height: 320,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF7C5CFF).withValues(alpha: 0.32),
                      const Color(0xFF7C5CFF).withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: -110,
            right: -80,
            child: IgnorePointer(
              child: Container(
                width: 340,
                height: 340,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF00C2D1).withValues(alpha: 0.24),
                      const Color(0xFF00C2D1).withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: isLast
                        ? const SizedBox(width: 72, height: 48)
                        : TextButton(
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              unawaited(_finish());
                            },
                            child: Text(strings.onboardingSkip),
                          ),
                  ),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: pages.length,
                    onPageChanged: (index) =>
                        setState(() => _index = index),
                    itemBuilder: (context, pageIndex) =>
                        _buildPage(context, pages[pageIndex]),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < pages.length; i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        curve: Curves.easeOutCubic,
                        width: i == _index ? 22 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: i == _index
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.35),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
                  child: Row(
                    children: [
                      const Spacer(),
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => _next(pages.length),
                          child: Container(
                            height: 54,
                            padding: const EdgeInsets.symmetric(horizontal: 22),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              gradient: const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color(0xFF7C5CFF),
                                  Color(0xFF00C2D1),
                                ],
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(
                                    0xFF7C5CFF,
                                  ).withValues(alpha: 0.4),
                                  blurRadius: 18,
                                  offset: const Offset(0, 8),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  isLast
                                      ? strings.onboardingGetStarted
                                      : strings.onboardingNext,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Icon(
                                  isLast
                                      ? Icons.check_rounded
                                      : Icons.arrow_forward_rounded,
                                  size: 19,
                                  color: Colors.white,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage(BuildContext context, _OnboardingPageData page) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          StaggeredReveal(
            index: 0,
            child: page.showLogo
                ? Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(32),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF7C5CFF)
                              .withValues(alpha: 0.45),
                          blurRadius: 32,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(32),
                      child: Image.asset(
                        'assets/images/app_logo.png',
                        width: 136,
                        height: 136,
                        errorBuilder: (context, error, stackTrace) =>
                            _buildOrb(page),
                      ),
                    ),
                  )
                : _buildOrb(page),
          ),
          const SizedBox(height: 34),
          StaggeredReveal(
            index: 1,
            child: Text(
              page.title,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 14),
          StaggeredReveal(
            index: 2,
            child: Text(
              page.body,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.45,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrb(_OnboardingPageData page) {
    return Container(
      width: 136,
      height: 136,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: page.gradientColors ??
              const [Color(0xFF7C5CFF), Color(0xFF00C2D1)],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
        boxShadow: [
          BoxShadow(
            color: (page.gradientColors?.first ?? const Color(0xFF7C5CFF))
                .withValues(alpha: 0.45),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Icon(
        page.icon ?? Icons.music_note_rounded,
        size: 62,
        color: Colors.white,
      ),
    );
  }
}
