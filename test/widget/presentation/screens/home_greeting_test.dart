import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/providers/transaction_providers.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/screens/home/home_screen.dart';

/// In-memory stand-in so the screen never reaches SQLite.
class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  _FakeUserPreferencesRepository({String? displayName})
      : stored = UserPreferences.defaults().copyWith(displayName: displayName);

  UserPreferences stored;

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
  // Fixed instants, one per branch, so the assertions are on exact strings
  // rather than on whatever the machine clock happens to say when CI runs.
  final morning = DateTime(2026, 3, 4, 8, 30);
  final afternoon = DateTime(2026, 3, 4, 13, 15);
  final evening = DateTime(2026, 3, 4, 20, 45);

  group('homeGreeting', () {
    test('is byte-for-byte the time-of-day greeting when no name is set', () {
      // These three strings are the pre-Task-19 greeting verbatim. Anything
      // appended for a null name — a comma, a trailing space, an empty
      // interpolation — breaks this.
      expect(homeGreeting(now: morning), 'Good morning');
      expect(homeGreeting(now: afternoon), 'Good afternoon');
      expect(homeGreeting(now: evening), 'Good evening');
    });

    test('names the user in every time-of-day branch', () {
      expect(
        homeGreeting(now: morning, displayName: 'Ahmed'),
        'Good morning, Ahmed',
      );
      expect(
        homeGreeting(now: afternoon, displayName: 'Ahmed'),
        'Good afternoon, Ahmed',
      );
      expect(
        homeGreeting(now: evening, displayName: 'Ahmed'),
        'Good evening, Ahmed',
      );
    });

    test('crosses each boundary on the documented hour', () {
      expect(homeGreeting(now: DateTime(2026, 3, 4, 11, 59)), 'Good morning');
      expect(homeGreeting(now: DateTime(2026, 3, 4, 12)), 'Good afternoon');
      expect(homeGreeting(now: DateTime(2026, 3, 4, 16, 59)), 'Good afternoon');
      expect(homeGreeting(now: DateTime(2026, 3, 4, 17)), 'Good evening');
    });

    test('passes a stored name through untouched', () {
      // The UI must not re-trim or re-normalise: `setDisplayName` owns that,
      // and a name it accepted is shown exactly as stored.
      expect(
        homeGreeting(now: evening, displayName: 'Abd El-Rahman'),
        'Good evening, Abd El-Rahman',
      );
    });
  });

  group('HomeScreen greeting', () {
    Widget subject(_FakeUserPreferencesRepository repository) {
      return ProviderScope(
        overrides: [
          userPreferencesRepositoryProvider.overrideWithValue(repository),
          // The screen's other four providers all hang off these two; empty
          // data keeps the test about the app bar text.
          currentEnvelopesProvider.overrideWith((ref) async => <Envelope>[]),
          needsReviewCountProvider.overrideWith((ref) async => 0),
        ],
        child: const MaterialApp(home: HomeScreen()),
      );
    }

    testWidgets('greets by name once preferences load', (tester) async {
      await tester.pumpWidget(
        subject(_FakeUserPreferencesRepository(displayName: 'Ahmed')),
      );
      await tester.pumpAndSettle();

      // The time-of-day half is whatever the clock says; only the name half is
      // under test here, and the pure tests above pin the exact strings.
      expect(
        find.textContaining(', Ahmed'),
        findsOneWidget,
        reason: 'the stored display name should reach the app bar greeting',
      );
    });

    testWidgets('greets without a name when none is stored', (tester) async {
      await tester.pumpWidget(subject(_FakeUserPreferencesRepository()));
      await tester.pumpAndSettle();

      // `findsNothing` on a `textContaining` finder is a real assertion: it
      // fails if any Text widget contains the substring.
      expect(find.textContaining(','), findsNothing);
      expect(
        find.text(homeGreeting(now: DateTime.now())),
        findsOneWidget,
      );
    });
  });
}
