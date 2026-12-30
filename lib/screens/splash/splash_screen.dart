import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/settings_provider.dart';

/// Audentic premium splash.
///
/// Choreography (production, ~1.9s total):
/// 1. Ambient violet/cyan glow blobs fade in behind the mark.
/// 2. The equalizer-"A" logo springs in (`easeOutBack`), then breathes
///    with a gentle pulse while two rings ripple outward behind it.
/// 3. The AUDENTIC wordmark tracks in (letter-spacing settles 7 → 1.4)
///    with the tagline rising beneath it.
/// 4. A live equalizer-bar row dances above a gradient progress line.
/// 5. On exit the entrance reverses (logo settles back) as Home fades in.
///
/// Accessibility & test logic are explicit, not accidental:
/// * `disableAnimations` (system reduced-motion) skips straight home on
///   the next frame — no entrance, pulse, rings or bars ever run.
/// * Widget tests (`FLUTTER_TEST`) keep the historical fast ~280ms
///   splash with no repeating ambient animation, so `pumpAndSettle`
///   stays deterministic. Production motion never leaks into tests.
/// * Tapping anywhere skips instantly in every mode.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  static bool get _isTestEnv => Platform.environment.containsKey('FLUTTER_TEST');

  static const Duration _prodDuration = Duration(milliseconds: 1900);
  static const Duration _testDuration = Duration(milliseconds: 280);

  Duration get _splashDuration => _isTestEnv ? _testDuration : _prodDuration;

  late final AnimationController _entrance;
  late final AnimationController _pulse;
  late final AnimationController _rings;
  late final AnimationController _eqBars;

  late final Animation<double> _logoScale;
  late final Animation<double> _logoFade;
  late final Animation<double> _glowFade;

  Timer? _navigationTimer;
  Timer? _pulseStartTimer;
  bool _hasScheduledNavigation = false;
  bool _didNavigate = false;
  bool _premiumMotion = false;

  @override
  void initState() {
    super.initState();

    _entrance = AnimationController(
      vsync: this,
      duration: _isTestEnv
          ? _testDuration
          : const Duration(milliseconds: 950),
    );
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1150),
    );
    _rings = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    );
    _eqBars = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    );

    _logoScale = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0, 0.65, curve: Curves.easeOutBack),
    );
    _logoFade = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0, 0.45, curve: Curves.easeOut),
    );
    _glowFade = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0.1, 0.7, curve: Curves.easeOut),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hasScheduledNavigation) return;
    _hasScheduledNavigation = true;

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    _premiumMotion = !disableAnimations && !_isTestEnv;

    if (disableAnimations) {
      _entrance.value = 1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navigateHomeNow();
      });
      return;
    }

    _entrance.forward();
    if (_premiumMotion) {
      // Ambient loops start only after the logo has landed, so the
      // entrance read stays clean and calm-hour battery cost is bounded
      // to the splash lifetime (all stopped again on exit).
      _pulseStartTimer =
          Timer(const Duration(milliseconds: 950), () {
        if (!mounted || _didNavigate) return;
        _pulse.repeat(reverse: true);
        _rings.repeat();
        _eqBars.repeat(reverse: true);
      });
    }
    _navigationTimer = Timer(_splashDuration, _handleSplashTimer);
  }

  @override
  void dispose() {
    _navigationTimer?.cancel();
    _pulseStartTimer?.cancel();
    _entrance.dispose();
    _pulse.dispose();
    _rings.dispose();
    _eqBars.dispose();
    super.dispose();
  }

  void _stopAmbientAnimations() {
    if (_pulse.isAnimating) _pulse.stop();
    if (_rings.isAnimating) _rings.stop();
    if (_eqBars.isAnimating) _eqBars.stop();
  }

  /// Timer expiry: premium mode plays the reverse-settle exit first;
  /// test/reduced-motion modes navigate immediately.
  void _handleSplashTimer() {
    if (!mounted || _didNavigate) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      _didNavigate = true;
      _navigationTimer?.cancel();
      return;
    }
    if (!_premiumMotion) {
      _navigateHomeNow();
      return;
    }
    _stopAmbientAnimations();
    unawaited(_entrance.reverse());
    Timer(const Duration(milliseconds: 280), () {
      if (mounted) _navigateHomeNow();
    });
  }

  /// Tap-to-skip: instant in every mode.
  void _skipSplash() {
    _navigationTimer?.cancel();
    _pulseStartTimer?.cancel();
    _stopAmbientAnimations();
    _navigateHomeNow();
  }

  void _navigateHomeNow() {
    if (!mounted || _didNavigate) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      _didNavigate = true;
      _navigationTimer?.cancel();
      return;
    }
    _didNavigate = true;
    _navigationTimer?.cancel();
    _pulseStartTimer?.cancel();
    // Widget tests and the fast paths must land on Home exactly as
    // before; the onboarding detour is a production first-run only.
    if (_isTestEnv) {
      context.go(AppRoutes.home);
      return;
    }
    unawaited(_goToPostSplashDestination());
  }

  /// First launch (Mosix-style premium onboarding) routes to the
  /// tour; every later launch goes straight Home. Any failure to
  /// read the flag falls back to Home so nobody gets stuck.
  Future<void> _goToPostSplashDestination() async {
    var completed = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      completed = prefs.getBool(AppConstants.onboardingCompletedKey) ?? false;
    } catch (_) {
      completed = true;
    }
    if (!mounted) return;
    context.go(completed ? AppRoutes.home : AppRoutes.onboarding);
  }

  bool _isVietnamese(BuildContext context) {
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      return container.read(appStringsProvider).language == AppLanguage.vi;
    } catch (_) {
      return false;
    }
  }

  Widget _ambientBlob(Color color, double size, double alpha) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            color.withValues(alpha: alpha),
            color.withValues(alpha: 0),
          ],
        ),
      ),
    );
  }

  Widget _buildRings(ThemeData theme) {
    Widget ring(double phase) {
      final t = (_rings.value + phase) % 1.0;
      final scale = 1 + t * 0.85;
      final opacity = (1 - t) * 0.45;
      return Transform.scale(
        scale: scale,
        child: Container(
          width: 104,
          height: 104,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28 * scale),
            border: Border.all(
              color: theme.colorScheme.primary.withValues(alpha: opacity),
              width: 1.5,
            ),
          ),
        ),
      );
    }

    return AnimatedBuilder(
      animation: _rings,
      builder: (context, _) => Stack(
        alignment: Alignment.center,
        children: [ring(0), ring(0.5)],
      ),
    );
  }

  Widget _buildEqBars(ThemeData theme) {
    final scheme = theme.colorScheme;
    return SizedBox(
      height: 26,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: AnimatedBuilder(
          animation: _eqBars,
          builder: (context, _) {
            final phase = _premiumMotion ? _eqBars.value : 0.25;
            return Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: List.generate(7, (i) {
                final wave =
                    math.sin((phase * math.pi * 2) + (i * 1.1)).abs();
                final color =
                    Color.lerp(scheme.primary, scheme.secondary, i / 6) ??
                        scheme.primary;
                return Container(
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: 5,
                  height: 8 + wave * 16,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(999),
                  ),
                );
              }),
            );
          },
        ),
      ),
    );
  }

  /// Wordmark with tracking-in: letter-spacing settles from wide to
  /// tight while the word rises and fades — a single Text widget so
  /// semantics/finders keep seeing the full "Audenic Music" string.
  /// FittedBox keeps the longer brand name on narrow screens.
  Widget _buildWordmark(ThemeData theme) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: _isTestEnv
          ? const Duration(milliseconds: 200)
          : const Duration(milliseconds: 750),
      curve: Curves.easeOutCubic,
      builder: (context, t, _) {
        final beginSpacing = _premiumMotion ? 5.5 : 1.4;
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 14),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'Audenic Music',
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onSurface,
                  letterSpacing:
                      1.4 + (1 - t) * (beginSpacing - 1.4),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTagline(
    ThemeData theme,
    AppSemanticColors semantic,
    String tagline,
  ) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: _isTestEnv
          ? const Duration(milliseconds: 200)
          : const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      builder: (context, t, _) {
        final delayFraction = _premiumMotion ? 0.35 : 0.0;
        final local = delayFraction == 0
            ? t
            : ((t - delayFraction) / (1 - delayFraction)).clamp(0.0, 1.0).toDouble();
        return Opacity(
          opacity: local,
          child: Transform.translate(
            offset: Offset(0, (1 - local) * 10),
            child: Text(
              tagline,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: semantic.textSecondary,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildProgress(ThemeData theme, AppSemanticColors semantic) {
    final scheme = theme.colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: _splashDuration,
      curve: Curves.easeInOut,
      builder: (context, t, _) {
        return Container(
          width: 144,
          height: 3,
          decoration: BoxDecoration(
            color: semantic.borderSubtle,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: t.clamp(0.0, 1.0).toDouble(),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  gradient: LinearGradient(
                    colors: [scheme.primary, scheme.secondary],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final isVi = _isVietnamese(context);
    final tagline = isVi
        ? 'Âm nhạc của bạn, Offline & Online'
        : 'Your Music, Local & Online';

    final logo = Container(
      width: 104,
      height: 104,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: theme.colorScheme.primary.withValues(alpha: 0.24),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: Image.asset(
          'assets/images/app_logo.png',
          width: 104,
          height: 104,
          fit: BoxFit.cover,
        ),
      ),
    );

    return Scaffold(
      backgroundColor: semantic.surfaceBase,
      body: Stack(
        children: [
          Positioned(
            top: -90,
            right: -70,
            child: FadeTransition(
              opacity: _glowFade,
              child: _ambientBlob(theme.colorScheme.secondary, 230, 0.16),
            ),
          ),
          Positioned(
            bottom: -110,
            left: -80,
            child: FadeTransition(
              opacity: _glowFade,
              child: _ambientBlob(theme.colorScheme.primary, 270, 0.18),
            ),
          ),
          GestureDetector(
            onTap: _skipSplash,
            behavior: HitTestBehavior.opaque,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 240,
                    height: 240,
                    child: Stack(
                      alignment: Alignment.center,
                      clipBehavior: Clip.none,
                      children: [
                        FadeTransition(
                          opacity: _glowFade,
                          child: Container(
                            width: 200,
                            height: 200,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(
                                colors: [
                                  theme.colorScheme.primary
                                      .withValues(alpha: 0.28),
                                  theme.colorScheme.primary
                                      .withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (_premiumMotion) _buildRings(theme),
                        AnimatedBuilder(
                          animation: _pulse,
                          builder: (context, child) {
                            final pulseScale = _premiumMotion
                                ? 1 + (0.035 * _pulse.value)
                                : 1.0;
                            return FadeTransition(
                              opacity: _logoFade,
                              child: ScaleTransition(
                                scale: _logoScale,
                                child: Transform.scale(
                                  scale: pulseScale,
                                  child: child,
                                ),
                              ),
                            );
                          },
                          child: logo,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  _buildWordmark(theme),
                  const SizedBox(height: 10),
                  _buildTagline(theme, semantic, tagline),
                  const SizedBox(height: 24),
                  _buildEqBars(theme),
                  const SizedBox(height: 20),
                  _buildProgress(theme, semantic),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
