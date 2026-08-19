import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';

/// In-memory stand-in for the SQLite repository.
///
/// It stores whatever it is handed, verbatim and without normalising, so these
/// tests observe what [PreferencesActions] actually wrote rather than what the
/// real repository would have corrected afterwards.
class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored;
  int updateCount = 0;

  _FakeUserPreferencesRepository(this.stored);

  @override
  Future<UserPreferences> get() async => stored;

  @override
  Future<UserPreferences> update(UserPreferences preferences) async {
    updateCount++;
    stored = preferences;
    return preferences;
  }

  @override
  Future<void> completeOnboarding() async {
    stored = stored.copyWith(onboardingCompleted: true);
  }

  @override
  Future<UserPreferences> reset() async => stored = UserPreferences.defaults();

  @override
  Stream<UserPreferences> watch() => Stream.value(stored);
}

void main() {
  late _FakeUserPreferencesRepository repository;
  late ProviderContainer container;

  setUp(() {
    repository = _FakeUserPreferencesRepository(UserPreferences.defaults());
    container = ProviderContainer(
      overrides: [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
      ],
    );
  });

  tearDown(() => container.dispose());

  PreferencesActions actions() => container.read(preferencesActionsProvider);

  group('PreferencesActions.setDisplayName', () {
    test('stores a trimmed name', () async {
      await actions().setDisplayName('  Ahmed  ');

      expect(repository.stored.displayName, 'Ahmed');
    });

    test('clears the name when given only whitespace', () async {
      repository.stored = repository.stored.copyWith(displayName: 'Ahmed');

      await actions().setDisplayName('   ');

      expect(repository.stored.displayName, isNull);
    });

    test('clears the name when given an empty string', () async {
      repository.stored = repository.stored.copyWith(displayName: 'Ahmed');

      await actions().setDisplayName('');

      expect(repository.stored.displayName, isNull);
    });

    test('clears the name when given null', () async {
      repository.stored = repository.stored.copyWith(displayName: 'Ahmed');

      await actions().setDisplayName(null);

      expect(repository.stored.displayName, isNull);
    });
  });

  group('PreferencesActions.setEnvelopeWarnPercent', () {
    test('clamps a value above the maximum', () async {
      await actions().setEnvelopeWarnPercent(200);

      expect(repository.stored.envelopeWarnPercent, 95);
    });

    test('clamps a value below the minimum', () async {
      await actions().setEnvelopeWarnPercent(0);

      expect(repository.stored.envelopeWarnPercent, 50);
    });

    test('stores an in-range value unchanged', () async {
      await actions().setEnvelopeWarnPercent(65);

      expect(repository.stored.envelopeWarnPercent, 65);
      expect(repository.stored.hasValidEnvelopeWarnPercent, isTrue);
    });
  });

  group('PreferencesActions notification toggles', () {
    test('disabling one alert leaves the others enabled', () async {
      await actions().setNotifySalary(enabled: false);

      expect(repository.stored.notifySalary, isFalse);
      expect(repository.stored.notifyEnvelopeThreshold, isTrue);
      expect(repository.stored.notifySummary, isTrue);
      expect(repository.stored.notifyNeedsReview, isTrue);
    });

    test('each toggle persists exactly one write', () async {
      await actions().setNotifyEnvelopeThreshold(enabled: false);
      await actions().setNotifySummary(enabled: false);
      await actions().setNotifyNeedsReview(enabled: false);

      expect(repository.updateCount, 3);
      expect(repository.stored.notifyEnvelopeThreshold, isFalse);
      expect(repository.stored.notifySummary, isFalse);
      expect(repository.stored.notifyNeedsReview, isFalse);
      expect(repository.stored.notifySalary, isTrue);
    });
  });
}
