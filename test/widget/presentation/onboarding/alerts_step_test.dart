import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/providers/notification_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/services/message_ingestion/sms_permission_service.dart';
import 'package:spendora/application/services/notifications/fake_notification_service.dart';
import 'package:spendora/application/services/notifications/notification_service.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/navigation/app_router.dart';
import 'package:spendora/presentation/navigation/onboarding_gate.dart';
import 'package:spendora/presentation/screens/onboarding/onboarding_screen.dart';
import 'package:spendora/presentation/screens/onboarding/steps/alerts_step.dart';

/// In-memory stand-in so the flow never reaches SQLite.
class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored = UserPreferences.defaults();
  int completions = 0;

  @override
  Future<UserPreferences> get() async => stored;

  @override
  Future<UserPreferences> update(UserPreferences preferences) async =>
      stored = preferences;

  @override
  Future<void> completeOnboarding() async {
    completions++;
    stored = stored.copyWith(onboardingCompleted: true);
  }

  @override
  Future<UserPreferences> reset() async => stored = UserPreferences.defaults();

  @override
  Stream<UserPreferences> watch() => Stream.value(stored);
}

/// A permission request that blows up, standing in for a platform channel
/// that is missing or a plugin that throws on an unusual OS build.
class _ThrowingNotificationService extends FakeNotificationService {
  @override
  Future<bool> requestPermission() async {
    throw StateError('permission channel unavailable');
  }
}

/// A permission request that never answers, standing in for the OEM builds
/// where the plugin's callback simply never arrives. Distinct from throwing:
/// nothing is raised for a catch to see, the future just stays pending.
class _HangingNotificationService extends FakeNotificationService {
  final Completer<bool> never = Completer<bool>();

  @override
  Future<bool> requestPermission() {
    permissionRequests++;
    return never.future;
  }
}

/// An `init()` that never completes. `readyNotificationServiceProvider`'s
/// future *is* that call, so this hangs one step earlier than
/// [_HangingNotificationService] and strands the user just as thoroughly.
class _HangingInitNotificationService extends FakeNotificationService {
  final Completer<void> never = Completer<void>();

  @override
  Future<void> init() => never.future;
}

/// Never reaches the platform: onboarding is walked on a desktop test host.
class _FakeSmsPermissionService implements SmsPermissionService {
  @override
  bool get isSupported => true;

  @override
  Future<SmsPermissionStatus> checkPermission() async =>
      SmsPermissionStatus.denied;

  @override
  Future<SmsPermissionStatus> requestPermission() async =>
      SmsPermissionStatus.denied;

  @override
  Future<bool> openAppSettings() async => false;

  @override
  Future<bool> shouldShowRationale() async => false;
}

void main() {
  late _FakeUserPreferencesRepository repository;
  late FakeNotificationService notifications;
  late OnboardingGate gate;
  late int advanced;

  setUp(() {
    repository = _FakeUserPreferencesRepository();
    notifications = FakeNotificationService();
    gate = OnboardingGate(completed: false);
    advanced = 0;
  });

  tearDown(() => gate.dispose());

  List<Override> overrides(NotificationService service) => [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
        notificationServiceProvider.overrideWithValue(service),
        smsPermissionServiceProvider.overrideWithValue(
          _FakeSmsPermissionService(),
        ),
        isIosProvider.overrideWithValue(false),
        onboardingGateProvider.overrideWithValue(gate),
      ];

  /// The step on its own, for assertions about what it stores and asks for.
  Widget step({NotificationService? service}) {
    return ProviderScope(
      overrides: overrides(service ?? notifications),
      child: MaterialApp(
        home: Scaffold(
          body: AlertsStep(onContinue: () => advanced++),
        ),
      ),
    );
  }

  /// The whole flow, for assertions about reaching Home.
  ///
  /// A miniature router: the point is that onboarding *ends*, and that needs
  /// somewhere to land without the database-backed screens of the real one.
  Widget flow({NotificationService? service}) {
    final router = GoRouter(
      initialLocation: AppRoutes.onboarding,
      routes: [
        GoRoute(
          path: AppRoutes.onboarding,
          builder: (context, state) => const OnboardingScreen(),
        ),
        GoRoute(
          path: AppRoutes.home,
          builder: (context, state) => const Scaffold(body: Text('Home stub')),
        ),
      ],
    );

    return ProviderScope(
      overrides: overrides(service ?? notifications),
      child: MaterialApp.router(routerConfig: router),
    );
  }

  Future<void> walkToTheEnd(WidgetTester tester) async {
    for (final label in const [
      'Get started',
      'Set this up later',
      'Continue',
      'Skip for now',
      'Finish',
    ]) {
      await tester.tap(find.text(label).hitTestable());
      await tester.pumpAndSettle();
    }
  }

  group('AlertsStep', () {
    testWidgets('offers the four alerts and the privacy toggle',
        (tester) async {
      await tester.pumpWidget(step());
      await tester.pumpAndSettle();

      expect(find.byType(SwitchListTile), findsNWidgets(5));
      expect(find.textContaining('lock screen'), findsWidgets);
    });

    testWidgets('an alert switched off is stored as false', (tester) async {
      await tester.pumpWidget(step());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(AlertsStep.summaryKey));
      await tester.pump();
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();

      expect(repository.stored.notifySummary, isFalse);
      // The three the user did not touch keep their defaults.
      expect(repository.stored.notifyEnvelopeThreshold, isTrue);
      expect(repository.stored.notifySalary, isTrue);
      expect(repository.stored.notifyNeedsReview, isTrue);
      expect(advanced, 1);
    });

    testWidgets('every alert switched off is stored as false', (tester) async {
      await tester.pumpWidget(step());
      await tester.pumpAndSettle();

      // All four are flipped because `true` is also the default: a test that
      // only ever asserts `isTrue` cannot tell a preference that was written
      // from one that was never written at all, and two of these setters could
      // be deleted outright without a single assertion noticing.
      for (final key in const [
        AlertsStep.thresholdKey,
        AlertsStep.salaryKey,
        AlertsStep.summaryKey,
        AlertsStep.needsReviewKey,
      ]) {
        await tester.tap(find.byKey(key));
        await tester.pump();
      }

      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();

      expect(repository.stored.notifyEnvelopeThreshold, isFalse);
      expect(repository.stored.notifySalary, isFalse);
      expect(repository.stored.notifySummary, isFalse);
      expect(repository.stored.notifyNeedsReview, isFalse);
    });

    testWidgets('the privacy toggle is stored', (tester) async {
      await tester.pumpWidget(step());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(AlertsStep.genericKey));
      await tester.pump();
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();

      expect(repository.stored.genericNotifications, isTrue);
    });

    testWidgets('finishing asks the OS for notification permission',
        (tester) async {
      await tester.pumpWidget(step());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();

      // Nothing else in the app ever asks. Without this call every alert the
      // subsystem produces is dropped silently on Android 13+.
      expect(notifications.permissionRequests, 1);
      expect(notifications.initialized, isTrue);
      expect(advanced, 1);
    });
  });

  group('finishing onboarding', () {
    testWidgets('a granted permission completes and navigates',
        (tester) async {
      await tester.pumpWidget(flow());
      await tester.pumpAndSettle();

      await walkToTheEnd(tester);

      expect(notifications.permissionRequests, 1);
      expect(repository.completions, 1);
      expect(gate.isCompleted, isTrue);
      expect(find.text('Home stub'), findsOneWidget);
    });

    testWidgets('a denied permission still completes and navigates',
        (tester) async {
      notifications.permissionGranted = false;
      await tester.pumpWidget(flow());
      await tester.pumpAndSettle();

      await walkToTheEnd(tester);

      // Saying no to notifications must leave a working budgeting app, not a
      // user stranded on the last page of onboarding.
      expect(notifications.permissionRequests, 1);
      expect(repository.completions, 1);
      expect(gate.isCompleted, isTrue);
      expect(find.text('Home stub'), findsOneWidget);
    });

    testWidgets('a permission request that throws still completes',
        (tester) async {
      final service = _ThrowingNotificationService();
      await tester.pumpWidget(flow(service: service));
      await tester.pumpAndSettle();

      await walkToTheEnd(tester);

      expect(repository.completions, 1);
      expect(gate.isCompleted, isTrue);
      expect(find.text('Home stub'), findsOneWidget);
    });

    testWidgets('a permission request that never answers still completes',
        (tester) async {
      final service = _HangingNotificationService();
      await tester.pumpWidget(flow(service: service));
      await tester.pumpAndSettle();

      for (final label in const [
        'Get started',
        'Set this up later',
        'Continue',
        'Skip for now',
      ]) {
        await tester.tap(find.text(label).hitTestable());
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Finish').hitTestable());
      await tester.pumpAndSettle();

      // The request is out and will never come back, so Finish is disabled and
      // there is no way off this page.
      expect(service.permissionRequests, 1);
      expect(repository.completions, 0);
      expect(find.text('Choose your alerts'), findsOneWidget);

      // Fake time, so the ceiling costs the suite nothing to wait for.
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();

      expect(repository.completions, 1);
      expect(gate.isCompleted, isTrue);
      expect(find.text('Home stub'), findsOneWidget);
    });

    testWidgets('an init that never completes still lets onboarding finish',
        (tester) async {
      final service = _HangingInitNotificationService();
      await tester.pumpWidget(flow(service: service));
      await tester.pumpAndSettle();

      for (final label in const [
        'Get started',
        'Set this up later',
        'Continue',
        'Skip for now',
      ]) {
        await tester.tap(find.text(label).hitTestable());
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Finish').hitTestable());
      await tester.pumpAndSettle();

      expect(repository.completions, 0);

      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();

      // Never got as far as asking, and finished anyway.
      expect(service.permissionRequests, 0);
      expect(repository.completions, 1);
      expect(find.text('Home stub'), findsOneWidget);
    });

    testWidgets('preferences chosen on the last step survive completion',
        (tester) async {
      await tester.pumpWidget(flow());
      await tester.pumpAndSettle();

      for (final label in const [
        'Get started',
        'Set this up later',
        'Continue',
        'Skip for now',
      ]) {
        await tester.tap(find.text(label).hitTestable());
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(AlertsStep.salaryKey));
      await tester.pump();
      await tester.tap(find.text('Finish').hitTestable());
      await tester.pumpAndSettle();

      expect(repository.stored.notifySalary, isFalse);
      expect(repository.stored.onboardingCompleted, isTrue);
    });
  });
}
