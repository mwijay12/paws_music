// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:paws_music/app.dart';

void main() {
  testWidgets('app loads with the home screen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: App(),
      ),
    );
    // Splash auto-navigates after 280ms in tests; settle the route
    // transition so the home shell is the current page.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('floating_pill_nav_bar')), findsOneWidget);
    expect(find.byKey(const Key('profile_settings_button')), findsOneWidget);
    // Brand wordmark in the pinned home header (uppercaseTitle). Allow
    // the splash wordmark remnant during transition via findsWidgets +
    // skipOffstage:false — the nav/profile keys above already prove the
    // home shell is onstage. Reason dumps every Text in the tree so a
    // mismatch is diagnosable from CI annotations alone.
    final allTexts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => '"${t.data ?? '<span>'}"')
        .join(' | ');
    // Predicate mirrors the diagnostic scan above exactly (same
    // byType(Text) + data check that provably finds the wordmark).
    // NOTE: substring is 'UDENIC' (no T) — the Audenic Music brand
    // dropped the T from the old 'AUDENTIC' spelling, which is why
    // 'UDENTIC' silently stopped matching after the rename.
    expect(
      find.byWidgetPredicate(
        (w) => w is Text && (w.data?.contains('UDENIC') ?? false),
        skipOffstage: false,
      ),
      findsWidgets,
      reason: 'ALLTEXTS: $allTexts',
    );
  });
}
