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
import '../screens/settings/settings_screen.dart';
import '../screens/import/import_messages_screen.dart';
import '../screens/import/ios_setup_screen.dart';
import 'shell_scaffold.dart';

/// Application route paths.
abstract class AppRoutes {
  static const String home = '/';
  static const String transactions = '/transactions';
  static const String envelopes = '/envelopes';
  static const String insights = '/insights';
  static const String settings = '/settings';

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

/// Creates the application router.
GoRouter createRouter() {
  return GoRouter(
    initialLocation: AppRoutes.home,
    debugLogDiagnostics: true,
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
