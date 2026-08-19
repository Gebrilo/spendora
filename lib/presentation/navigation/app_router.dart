import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../domain/value_objects/entity_id.dart';

import '../screens/home/home_screen.dart';
import '../screens/transactions/transactions_screen.dart';
import '../screens/transactions/transaction_form_screen.dart';
import '../screens/transactions/review_inbox_screen.dart';
import '../screens/envelopes/envelopes_screen.dart';
import '../screens/envelopes/envelope_detail_screen.dart';
import '../screens/envelopes/envelope_form_screen.dart';
import '../screens/insights/insights_screen.dart';
import '../screens/onboarding/onboarding_screen.dart';
import '../screens/settings/settings_screen.dart';
import '../screens/import/import_messages_screen.dart';
import '../screens/import/ios_setup_screen.dart';
import 'onboarding_gate.dart';
import 'shell_scaffold.dart';

/// Application route paths.
abstract class AppRoutes {
  static const String home = '/';
  static const String transactions = '/transactions';
  static const String envelopes = '/envelopes';
  static const String insights = '/insights';
  static const String settings = '/settings';

  /// First-run flow. Deliberately outside the navigation shell: onboarding
  /// must not show the bottom navigation bar.
  static const String onboarding = '/onboarding';

  // Sub-routes
  static const String addTransaction = '/transactions/add';
  static const String transactionDetail = '/transactions/:id';
  static const String envelopeDetail = '/envelopes/:id';
  static const String envelopeCreate = '/envelopes/new';
  static const String reviewInbox = '/transactions/review';
  static const String accountDetail = '/accounts/:id';
  static const String importMessages = '/settings/import';
  static const String iosSetup = '/settings/ios-setup';
}

/// Decides where the onboarding gate should send a navigation.
///
/// Extracted as a pure function of ([onboardingCompleted], [location]) because
/// that pair *is* the gating rule; the router only supplies the arguments.
/// Returns null to let the navigation proceed untouched.
///
/// [location] is `GoRouterState.matchedLocation`.
String? resolveOnboardingRedirect({
  required bool onboardingCompleted,
  required String location,
}) {
  final atOnboarding = location == AppRoutes.onboarding;

  if (!onboardingCompleted) {
    // Nothing in the app means anything before a budget exists, so every route
    // funnels into onboarding until it is finished.
    return atOnboarding ? null : AppRoutes.onboarding;
  }

  // Onboarding is a one-shot flow: once done it is not somewhere to go back to,
  // whether via a stale deep link or a back gesture.
  return atOnboarding ? AppRoutes.home : null;
}

/// Creates the application router.
///
/// [onboardingGate] is passed in rather than read from a provider inside the
/// router: `redirect` runs on every navigation, so it must resolve the flag
/// synchronously and without touching the database.
GoRouter createRouter({required OnboardingGate onboardingGate}) {
  return GoRouter(
    initialLocation: AppRoutes.home,
    debugLogDiagnostics: true,
    // Re-runs `redirect` when onboarding completes, which is what moves the
    // user off /onboarding.
    refreshListenable: onboardingGate,
    redirect: (context, state) => resolveOnboardingRedirect(
      onboardingCompleted: onboardingGate.isCompleted,
      location: state.matchedLocation,
    ),
    routes: [
      // Shell route for bottom navigation
      ShellRoute(
        builder: (context, state, child) {
          return ShellScaffold(child: child);
        },
        routes: [
          GoRoute(
            path: AppRoutes.home,
            pageBuilder: (context, state) => const NoTransitionPage(
              child: HomeScreen(),
            ),
          ),
          GoRoute(
            path: AppRoutes.transactions,
            pageBuilder: (context, state) => const NoTransitionPage(
              child: TransactionsScreen(),
            ),
          ),
          GoRoute(
            path: AppRoutes.envelopes,
            pageBuilder: (context, state) => const NoTransitionPage(
              child: EnvelopesScreen(),
            ),
          ),
          GoRoute(
            path: AppRoutes.insights,
            pageBuilder: (context, state) => const NoTransitionPage(
              child: InsightsScreen(),
            ),
          ),
          GoRoute(
            path: AppRoutes.settings,
            pageBuilder: (context, state) => const NoTransitionPage(
              child: SettingsScreen(),
            ),
          ),
        ],
      ),
      // Routes outside of shell navigation (full-screen)
      // Registered before envelopeDetail so '/envelopes/new' is not
      // swallowed by the '/envelopes/:id' pattern.
      GoRoute(
        path: AppRoutes.onboarding,
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: AppRoutes.reviewInbox,
        builder: (context, state) => const ReviewInboxScreen(),
      ),
      GoRoute(
        path: AppRoutes.addTransaction,
        builder: (context, state) => TransactionFormScreen(
          kind: TransactionFormKind.fromName(
            state.uri.queryParameters['kind'],
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.envelopeCreate,
        builder: (context, state) => const EnvelopeFormScreen(),
      ),
      GoRoute(
        path: AppRoutes.envelopeDetail,
        builder: (context, state) => EnvelopeDetailScreen(
          envelopeId: EnvelopeId(state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.importMessages,
        builder: (context, state) => const ImportMessagesScreen(),
      ),
      GoRoute(
        path: AppRoutes.iosSetup,
        builder: (context, state) => const IosSetupScreen(),
      ),
    ],
  );
}

/// Extension for easy navigation.
extension GoRouterExtension on BuildContext {
  void goHome() => go(AppRoutes.home);
  void goTransactions() => go(AppRoutes.transactions);
  void goEnvelopes() => go(AppRoutes.envelopes);
  void goInsights() => go(AppRoutes.insights);
  void goSettings() => go(AppRoutes.settings);
}
