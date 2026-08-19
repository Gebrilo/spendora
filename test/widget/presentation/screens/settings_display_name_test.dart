import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/screens/settings/settings_screen.dart';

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
  Widget subject(_FakeUserPreferencesRepository repository) {
    return ProviderScope(
      overrides: [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
      ],
      child: const MaterialApp(home: SettingsScreen()),
    );
  }

  /// Opens the name dialog from the Account section.
  Future<void> openNameDialog(WidgetTester tester) async {
    await tester.tap(find.text('Your Name'));
    await tester.pumpAndSettle();
  }

  group('Settings — Your Name', () {
    testWidgets('shows the stored name, and "Not set" when there is none',
        (tester) async {
      await tester.pumpWidget(subject(_FakeUserPreferencesRepository()));
      await tester.pumpAndSettle();
      expect(find.text('Not set'), findsOneWidget);

      await tester.pumpWidget(
        subject(_FakeUserPreferencesRepository(displayName: 'Ahmed')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ahmed'), findsOneWidget);
    });

    testWidgets('persists a name entered in the dialog', (tester) async {
      final repository = _FakeUserPreferencesRepository();
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openNameDialog(tester);
      await tester.enterText(find.byType(TextField), 'Ahmed');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, 'Ahmed');
      // The row re-reads the invalidated provider, so the write is visible
      // without leaving the screen.
      expect(find.text('Ahmed'), findsOneWidget);
    });

    testWidgets('stores null when the field is submitted empty',
        (tester) async {
      final repository =
          _FakeUserPreferencesRepository(displayName: 'Ahmed');
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openNameDialog(tester);
      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, isNull);
      expect(find.text('Not set'), findsOneWidget);
    });

    testWidgets('a whitespace-only submission also clears the name',
        (tester) async {
      final repository =
          _FakeUserPreferencesRepository(displayName: 'Ahmed');
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openNameDialog(tester);
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, isNull);
    });

    testWidgets('cancelling leaves the stored name alone', (tester) async {
      // The distinction that makes this row different from the toggles: an
      // empty field means "clear", so cancel must not be read the same way.
      final repository =
          _FakeUserPreferencesRepository(displayName: 'Ahmed');
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openNameDialog(tester);
      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(repository.stored.displayName, 'Ahmed');
    });

    testWidgets('the dialog opens prefilled with the current name',
        (tester) async {
      await tester.pumpWidget(
        subject(_FakeUserPreferencesRepository(displayName: 'Ahmed')),
      );
      await tester.pumpAndSettle();

      await openNameDialog(tester);

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text, 'Ahmed');
    });
  });
}
