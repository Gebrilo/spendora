import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

void main() {
  group('UserPreferences', () {
    test('defaults enable every alert and warn at 80 percent', () {
      final preferences = UserPreferences.defaults();

      expect(preferences.displayName, isNull);
      expect(preferences.notifyEnvelopeThreshold, isTrue);
      expect(preferences.notifySalary, isTrue);
      expect(preferences.notifySummary, isTrue);
      expect(preferences.notifyNeedsReview, isTrue);
      expect(preferences.envelopeWarnPercent, 80);
    });

    test('copyWith sets the display name', () {
      final named = UserPreferences.defaults().copyWith(displayName: 'Ahmed');
      expect(named.displayName, 'Ahmed');
    });

    test('copyWith can disable a single alert without touching others', () {
      final updated = UserPreferences.defaults().copyWith(notifySalary: false);
      expect(updated.notifySalary, isFalse);
      expect(updated.notifyEnvelopeThreshold, isTrue);
    });
  });

  group('UserPreferences display name clearing', () {
    test('clearDisplayName erases a name that was set', () {
      final named = UserPreferences.defaults().copyWith(displayName: 'Ahmed');

      final cleared = named.copyWith(clearDisplayName: true);

      expect(cleared.displayName, isNull);
    });

    // This is the trap clearDisplayName exists to work around: null is
    // indistinguishable from "argument omitted", so copyWith cannot treat it as
    // "erase". If a refactor ever makes this expectation fail, setDisplayName()
    // has silently stopped being able to clear a name.
    test('copyWith(displayName: null) preserves the existing name', () {
      final named = UserPreferences.defaults().copyWith(displayName: 'Ahmed');

      final untouched = named.copyWith(displayName: null);

      expect(untouched.displayName, 'Ahmed');
    });

    test('clearDisplayName on an already-null name is a no-op', () {
      final cleared =
          UserPreferences.defaults().copyWith(clearDisplayName: true);

      expect(cleared.displayName, isNull);
    });

    test('passing both clearDisplayName and displayName is rejected', () {
      final named = UserPreferences.defaults().copyWith(displayName: 'Ahmed');

      expect(
        () => named.copyWith(clearDisplayName: true, displayName: 'Mona'),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('UserPreferences.normalized', () {
    UserPreferences withPercent(int percent) =>
        UserPreferences.defaults().copyWith(envelopeWarnPercent: percent);

    test('range constants are the documented 50 to 95', () {
      expect(UserPreferences.minEnvelopeWarnPercent, 50);
      expect(UserPreferences.maxEnvelopeWarnPercent, 95);
    });

    test('defaults are already in range and normalize to themselves', () {
      final defaults = UserPreferences.defaults();

      expect(defaults.hasValidEnvelopeWarnPercent, isTrue);
      expect(defaults.normalized(), same(defaults));
    });

    test('clamps a percent above the maximum down to 95', () {
      expect(withPercent(200).normalized().envelopeWarnPercent, 95);
      expect(withPercent(100).normalized().envelopeWarnPercent, 95);
      expect(withPercent(96).normalized().envelopeWarnPercent, 95);
    });

    test('clamps a percent below the minimum up to 50', () {
      expect(withPercent(0).normalized().envelopeWarnPercent, 50);
      expect(withPercent(-10).normalized().envelopeWarnPercent, 50);
      expect(withPercent(49).normalized().envelopeWarnPercent, 50);
    });

    test('leaves the boundary values untouched', () {
      expect(withPercent(50).normalized().envelopeWarnPercent, 50);
      expect(withPercent(95).normalized().envelopeWarnPercent, 95);
    });

    test('hasValidEnvelopeWarnPercent reports an out-of-range value', () {
      expect(withPercent(100).hasValidEnvelopeWarnPercent, isFalse);
      expect(withPercent(0).hasValidEnvelopeWarnPercent, isFalse);
      expect(withPercent(80).hasValidEnvelopeWarnPercent, isTrue);
    });

    // Normalising repairs the value being written; it is not a user edit, so it
    // must not bump updatedAt the way copyWith does.
    test('preserves updatedAt and every other field', () {
      final stamp = DateTime(2026, 3, 14, 15, 9, 26);
      final preferences = UserPreferences(
        updatedAt: stamp,
        displayName: 'Ahmed',
        notifySalary: false,
        onboardingCompleted: true,
        themeMode: ThemeMode.dark,
        envelopeWarnPercent: 200,
      );

      final normalized = preferences.normalized();

      expect(normalized.envelopeWarnPercent, 95);
      expect(normalized.updatedAt, stamp);
      expect(normalized.displayName, 'Ahmed');
      expect(normalized.notifySalary, isFalse);
      expect(normalized.notifyEnvelopeThreshold, isTrue);
      expect(normalized.onboardingCompleted, isTrue);
      expect(normalized.themeMode, ThemeMode.dark);
    });

    // UserPreferencesRepositoryImpl.update() stores normalized() and returns
    // the same instance, so "the entity returned matches the stored row" rests
    // on normalising being idempotent and always producing a valid result.
    // Verifying the write itself would need a real database, which this suite
    // has no seam for.
    test('is idempotent and always yields a valid percent', () {
      for (final percent in [-10, 0, 49, 50, 80, 95, 96, 100, 200]) {
        final once = withPercent(percent).normalized();

        expect(once.hasValidEnvelopeWarnPercent, isTrue,
            reason: 'normalizing $percent left it out of range');
        expect(once.normalized(), same(once),
            reason: 'normalizing $percent twice changed it again');
      }
    });

    // Characterising the deliberate split: copyWith replaces fields verbatim so
    // an out-of-range row read from an older build stays visible, and
    // normalized() is the one place the invariant is enforced.
    test('copyWith itself does not clamp', () {
      expect(withPercent(200).envelopeWarnPercent, 200);
    });
  });
}
