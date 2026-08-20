import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/screens/onboarding/steps/welcome_step.dart';
import 'package:spendora/presentation/widgets/spendora_logo.dart';

/// In-memory stand-in so the step never reaches SQLite.
class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored = UserPreferences.defaults();

  @override
  Future<UserPreferences> get() async => stored;

  @override
  Future<UserPreferences> update(UserPreferences preferences) async =>
      stored = preferences;

  @override
  Future<void> completeOnboarding() async =>
      stored = stored.copyWith(onboardingCompleted: true);

  @override
  Future<UserPreferences> reset() async => stored = UserPreferences.defaults();

  @override
  Stream<UserPreferences> watch() => Stream.value(stored);
}

void main() {
  late _FakeUserPreferencesRepository repository;
  late int advanced;

  setUp(() {
    repository = _FakeUserPreferencesRepository();
    advanced = 0;
  });

  Widget subject() {
    return ProviderScope(
      overrides: [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: WelcomeStep(onContinue: () => advanced++),
        ),
      ),
    );
  }

  group('WelcomeStep', () {
    testWidgets('centres its content in a viewport taller than it needs',
        (tester) async {
      // The first screen of a first run, so a page that reads as half-finished
      // is worth a test. A Column inside a SingleChildScrollView is given an
      // unbounded height and shrinks to its children, which leaves
      // MainAxisAlignment.center nothing to distribute: the content lands
      // against the top with the rest of the screen empty below it. Only a
      // viewport taller than the content can tell the difference, which is why
      // the size is set explicitly rather than left at the 800x600 default.
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      final Rect logo = tester.getRect(find.byType(SpendoraLogo));
      final Rect button = tester.getRect(
        find.widgetWithText(FilledButton, 'Get started'),
      );
      final double contentCentre = (logo.top + button.bottom) / 2;

      // Measured against the Scaffold, deliberately, and not against
      // OnboardingStepBody's own rect. Without the min-height constraint the
      // scroll view collapses to its content, so the body and the content
      // shrink *together* and their centres agree at 210 instead of 1200 --
      // an assertion that passes whether the bug is present or not. The
      // Scaffold stays the full 2400 either way, so it is the only reference
      // here that does not move with the thing being measured.
      final Rect screen = tester.getRect(find.byType(Scaffold));
      expect(
        contentCentre,
        closeTo(screen.center.dy, 24),
        reason: 'content should be centred, not pinned to the top',
      );
    });
    testWidgets('introduces the app and its on-device promise',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      expect(find.text('Welcome to Spendora'), findsOneWidget);
      expect(find.byType(TextFormField), findsOneWidget);
      // Envelope budgeting is what the app *is*. A first screen that describes
      // only the privacy promise leaves the reader without the concept every
      // later step assumes.
      expect(find.textContaining('envelopes'), findsOneWidget);
    });

    testWidgets('stores the entered name before advancing', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField), 'Ahmed');
      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, 'Ahmed');
      expect(advanced, 1);
    });

    testWidgets('the Done key puts the keyboard away without advancing',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField), 'Ahmed');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      // Done is how most people dismiss a keyboard. Reading it as "leave this
      // page" moves them past a step they may still have been reading.
      expect(advanced, 0);
      expect(repository.stored.displayName, isNull);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('an empty name advances and stores nothing', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, isNull);
      expect(advanced, 1);
    });

    testWidgets('a whitespace-only name is treated as no name',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField), '   ');
      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, isNull);
      expect(advanced, 1);
    });
  });
}
