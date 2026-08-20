import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:spendora/core/theme/app_theme.dart';
import 'package:spendora/presentation/navigation/app_router.dart';
import 'package:spendora/presentation/navigation/shell_scaffold.dart';

/// A router with the same shell as the app but trivial screens, so these tests
/// exercise navigation and layout without dragging in the database.
GoRouter _router({String initial = AppRoutes.home}) {
  Widget page(String label) => Center(child: Text(label));

  return GoRouter(
    initialLocation: initial,
    routes: <RouteBase>[
      ShellRoute(
        builder: (_, __, Widget child) => ShellScaffold(child: child),
        routes: <RouteBase>[
          GoRoute(path: AppRoutes.home, builder: (_, __) => page('home-body')),
          GoRoute(
            path: AppRoutes.transactions,
            builder: (_, __) => page('transactions-body'),
          ),
          GoRoute(
            path: AppRoutes.envelopes,
            builder: (_, __) => page('envelopes-body'),
          ),
          GoRoute(
            path: AppRoutes.insights,
            builder: (_, __) => page('insights-body'),
          ),
          GoRoute(
            path: AppRoutes.settings,
            builder: (_, __) => page('settings-body'),
          ),
        ],
      ),
    ],
  );
}

Widget _app(GoRouter router) =>
    MaterialApp.router(theme: AppTheme.light(), routerConfig: router);

/// Sends a system back gesture, the way Android's predictive back does.
Future<void> _pressBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  group('bottom navigation labels', () {
    testWidgets('the busiest destination is labelled Activity', (tester) async {
      // The reported bug was 'Transactions' wrapping onto two lines. Five
      // destinations split a 360dp phone into 72dp each and the word needs
      // roughly 70dp at 12sp, so no amount of type tuning fitted it.
      //
      // Deliberately NOT asserted by measuring the rendered text. `flutter
      // test` renders with Ahem, whose every glyph is a full-width square, so
      // 'Settings' measures 96dp there and 'wraps' at the default scale while
      // being perfectly comfortable on a real device. A width assertion here
      // would be measuring the wrong font and would fail for the wrong reason,
      // or pass for one. The fit itself is verified on a device; what is
      // guarded here is the decision.
      await tester.pumpWidget(_app(_router()));
      await tester.pumpAndSettle();

      expect(find.text('Activity'), findsOneWidget);
      expect(find.text('Transactions'), findsNothing);
    });
  });

  group('back gesture', () {
    testWidgets('from another tab it returns to Home rather than exiting', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_router(initial: AppRoutes.settings)));
      await tester.pumpAndSettle();
      expect(find.text('settings-body'), findsOneWidget);

      await _pressBack(tester);

      expect(find.text('home-body'), findsOneWidget);
      expect(find.text('settings-body'), findsNothing);
    });

    testWidgets('the first back on Home warns instead of leaving', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_router()));
      await tester.pumpAndSettle();

      await _pressBack(tester);

      // Still here, and told why. Without the hint the first press would look
      // like the gesture is simply broken.
      expect(find.text('home-body'), findsOneWidget);
      expect(find.text('Press back again to exit'), findsOneWidget);
    });

    testWidgets('the warning lapses, so a later single back does not exit', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_router()));
      await tester.pumpAndSettle();

      await _pressBack(tester);
      // Past the two-second window: the earlier press is forgotten, so this one
      // arms again rather than counting as the second of a pair. Without the
      // expiry, a back press now and another ten minutes later would exit.
      //
      // Settled after the wait so the first SnackBar has finished dismissing;
      // otherwise the second press races its exit animation and the assertion
      // reads the old one going out rather than the new one coming in.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      await _pressBack(tester);

      expect(find.text('home-body'), findsOneWidget);
      expect(find.text('Press back again to exit'), findsOneWidget);
    });
  });
}
