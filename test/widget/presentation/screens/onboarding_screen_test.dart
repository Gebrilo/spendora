import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/providers/notification_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/services/notifications/fake_notification_service.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/navigation/app_router.dart';
import 'package:spendora/presentation/navigation/onboarding_gate.dart';
import 'package:spendora/presentation/screens/onboarding/onboarding_screen.dart';
import 'package:spendora/presentation/screens/onboarding/steps/envelopes_step.dart';

/// In-memory stand-in so the flow never reaches SQLite.
class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored = UserPreferences.defaults();
  int completions = 0;
  bool failCompletion = false;

  @override
  Future<UserPreferences> get() async => stored;

  @override
  Future<UserPreferences> update(UserPreferences preferences) async =>
      stored = preferences;

  @override
  Future<void> completeOnboarding() async {
    completions++;
    if (failCompletion) throw Exception('write failed');
    stored = stored.copyWith(onboardingCompleted: true);
  }

  @override
  Future<UserPreferences> reset() async => stored = UserPreferences.defaults();

  @override
  Stream<UserPreferences> watch() => Stream.value(stored);
}

void main() {
  late _FakeUserPreferencesRepository repository;
  late OnboardingGate gate;

  setUp(() {
    repository = _FakeUserPreferencesRepository();
    gate = OnboardingGate(completed: false);
  });

  tearDown(() => gate.dispose());

  /// A miniature router: the flow's job is to leave onboarding for home, and
  /// that needs somewhere to land without pulling in the database-backed
  /// screens of the real router.
  Widget subject() {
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
      overrides: [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
        onboardingGateProvider.overrideWithValue(gate),
        // Pins the messages step to its iOS branch, which touches no platform
        // channel. Otherwise the step's shape depends on what the *test host*
        // answers about SMS support, and this test is about the container.
        isIosProvider.overrideWithValue(true),
        // The alerts step asks for notification permission on Finish, and the
        // real service's `init()` throws `MissingPluginException` on a test
        // host. The step catches it and the test passes either way, but the
        // run dumps a Riverpod stack trace that teaches everyone to skim past
        // test output. The fake keeps the container's own failures legible.
        notificationServiceProvider.overrideWithValue(FakeNotificationService()),
      ],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  /// Taps through every step's own primary button, in order.
  ///
  /// The container finishes when the *last* step calls `onContinue`, so a test
  /// about completion has to walk the whole sequence. Kept as one helper so
  /// adding a step is a one-line change here rather than an edit per test.
  Future<void> walkToTheEnd(WidgetTester tester) async {
    for (final label in const [
      'Get started',
      'Set this up later',
      'Continue',
      'Continue',
      'Finish',
    ]) {
      // `hitTestable` disambiguates: the PageView keeps neighbouring pages in
      // the tree, so a label shared by two steps matches twice.
      await tester.tap(find.text(label).hitTestable());
      await tester.pumpAndSettle();
    }
  }

  group('OnboardingScreen', () {
    testWidgets('opens on the welcome step', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      expect(find.text('Welcome to Spendora'), findsOneWidget);
      expect(find.text('Get started'), findsOneWidget);
    });

    testWidgets('finishing persists completion, opens the gate, and goes home',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await walkToTheEnd(tester);

      expect(repository.completions, 1);
      expect(repository.stored.onboardingCompleted, isTrue);
      expect(gate.isCompleted, isTrue);
      expect(find.text('Home stub'), findsOneWidget);
    });

    testWidgets('the keyboard does not follow the user to the next step',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set this up later').hitTestable());
      await tester.pumpAndSettle();

      await tester.showKeyboard(
        find.byKey(EnvelopesStep.amountKey('Groceries')),
      );
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.text('Continue').hitTestable());
      await tester.pumpAndSettle();

      // The messages step has no text field at all, so the numeric keyboard
      // raised by the amount fields would be sitting over a page with nothing
      // to type into. The container drops focus because it owns the PageView:
      // one fix for every step.
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('going back puts the keyboard away as well', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set this up later').hitTestable());
      await tester.pumpAndSettle();

      await tester.showKeyboard(
        find.byKey(EnvelopesStep.amountKey('Groceries')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.text('Add your bank account'), findsOneWidget);
    });

    testWidgets('a failed write keeps the user in onboarding',
        (tester) async {
      repository.failCompletion = true;
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await walkToTheEnd(tester);

      expect(gate.isCompleted, isFalse);
      // Still on the last step rather than bounced back to the start: the user
      // retries the finish, they do not redo the flow.
      expect(find.text('Choose your alerts'), findsOneWidget);
      expect(find.textContaining('Could not save your setup'), findsOneWidget);
    });
  });
}
