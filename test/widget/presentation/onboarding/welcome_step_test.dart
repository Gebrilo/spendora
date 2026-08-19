import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/screens/onboarding/steps/welcome_step.dart';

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
