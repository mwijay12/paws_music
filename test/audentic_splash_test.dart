import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:paws_music/core/constants/app_constants.dart';
import 'package:paws_music/core/l10n/app_strings.dart';
import 'package:paws_music/core/theme/app_theme.dart';
import 'package:paws_music/providers/settings_provider.dart';
import 'package:paws_music/screens/splash/splash_screen.dart';

/// Audentic premium splash: brand rendering, tap-to-skip, localized
/// tagline, and the test-environment fast path (no repeating ambient
/// animation, ~280ms auto-navigation — production choreography is
/// longer but never leaks into `pumpAndSettle`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  GoRouter buildRouter() {
    final router = GoRouter(
      initialLocation: AppRoutes.splash,
      routes: [
        GoRoute(
          path: AppRoutes.splash,
          builder: (_, _) => const SplashScreen(),
        ),
        GoRoute(
          path: AppRoutes.home,
          builder: (_, _) => const Scaffold(body: Text('HOME_ARRIVED')),
        ),
      ],
    );
    addTearDown(router.dispose);
    return router;
  }

  testWidgets('renders Audentic wordmark, logo and EN tagline, then auto-navigates',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          theme: AppTheme.darkTheme,
          routerConfig: buildRouter(),
        ),
      ),
    );

    expect(find.text('Audenic Music'), findsOneWidget);
    expect(find.text('Your Music, Local & Online'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);

    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('HOME_ARRIVED'), findsOneWidget);
  });

  testWidgets('tap anywhere skips the splash immediately', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          theme: AppTheme.darkTheme,
          routerConfig: buildRouter(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.text('Audenic Music'));
    await tester.pumpAndSettle();

    expect(find.text('HOME_ARRIVED'), findsOneWidget);
  });

  testWidgets('shows Vietnamese tagline when language is vi', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStringsProvider.overrideWithValue(const AppStrings.vi()),
        ],
        child: MaterialApp.router(
          theme: AppTheme.darkTheme,
          routerConfig: buildRouter(),
        ),
      ),
    );

    expect(find.text('Âm nhạc của bạn, Offline & Online'), findsOneWidget);
  });
}
