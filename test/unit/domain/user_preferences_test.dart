import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/currency.dart';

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

    // Every field is set away from its default and the whole instance is
    // compared via Equatable, rather than one assertion per field: a field left
    // at its default would pass vacuously, and normalized() is a hand-rolled
    // constructor call, which is exactly where an assignment goes missing in a
    // future edit. Normalising repairs the value being written and is not a
    // user edit, so updatedAt must not move the way copyWith moves it.
    test('copies every field through unchanged while clamping the percent', () {
      final stamp = DateTime(2026, 3, 14, 15, 9, 26);

      final preferences = UserPreferences(
        preferredCurrency: Currency.usd, // default egp
        locale: 'ar_EG', // default en_EG
        firstDayOfBudgetMonth: 15, // default 1
        scanLookbackDays: 180, // default 90
        biometricLockEnabled: true, // default false
        requireAuthOnOpen: false, // default true
        hideAmountsInAppSwitcher: false, // default true
        genericNotifications: true, // default false
        onboardingCompleted: true, // default false
        themeMode: ThemeMode.dark, // default system
        displayName: 'Ahmed', // default null
        notifyEnvelopeThreshold: false, // default true
        notifySalary: false, // default true
        notifySummary: false, // default true
        notifyNeedsReview: false, // default true
        envelopeWarnPercent: 200, // out of range, must come back as 95
        updatedAt: stamp,
      );

      expect(
        preferences.normalized(),
        UserPreferences(
          preferredCurrency: Currency.usd,
          locale: 'ar_EG',
          firstDayOfBudgetMonth: 15,
          scanLookbackDays: 180,
          biometricLockEnabled: true,
          requireAuthOnOpen: false,
          hideAmountsInAppSwitcher: false,
          genericNotifications: true,
          onboardingCompleted: true,
          themeMode: ThemeMode.dark,
          displayName: 'Ahmed',
          notifyEnvelopeThreshold: false,
          notifySalary: false,
          notifySummary: false,
          notifyNeedsReview: false,
          envelopeWarnPercent: 95,
          updatedAt: stamp,
        ),
      );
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

  // What these tests prove: a scan window set on the entity survives every path
  // through it — the default, copyWith, and equality — and the range constants
  // advertise the documented bounds.
  //
  // What they do NOT prove: that anything enforces those bounds. The entity
  // deliberately does not, for the same reason copyWith does not clamp
  // envelopeWarnPercent — a window written by an older build or edited by hand
  // has to stay visible to be diagnosable. The clamp belongs at the point of
  // use and lands in `SmsScanConfig.fromPreferences` in Task 4, which is where
  // a clamping test will live. Its absence here is the design, not a gap.
  group('UserPreferences scan lookback', () {
    test('defaults to 90 days, which is what the app scanned before it was '
        'configurable', () {
      expect(UserPreferences.defaults().scanLookbackDays, 90);
    });

    test('range constants are the documented 1 to 730', () {
      expect(UserPreferences.minScanLookbackDays, 1);
      expect(UserPreferences.maxScanLookbackDays, 730);
    });

    test('copyWith replaces the window and leaves its neighbours alone', () {
      final updated = UserPreferences.defaults().copyWith(scanLookbackDays: 30);

      expect(updated.scanLookbackDays, 30);
      expect(updated.firstDayOfBudgetMonth, 1);
      expect(updated.envelopeWarnPercent, 80);
    });

    test('copyWith does not clamp, so a bad stored value stays diagnosable', () {
      // Same rule envelopeWarnPercent follows: the entity reports what it was
      // given, and the clamp happens where the value is used. Both bounds are
      // exercised because each fails differently at the point of use: too wide
      // reaches further back than the widest repair pass needs, too narrow is a
      // window no message can fall inside. Written against the constants so
      // moving a bound moves the test with it.
      final tooWide = UserPreferences.defaults()
          .copyWith(scanLookbackDays: UserPreferences.maxScanLookbackDays + 1);
      final tooNarrow = UserPreferences.defaults()
          .copyWith(scanLookbackDays: UserPreferences.minScanLookbackDays - 1);

      expect(tooWide.scanLookbackDays, UserPreferences.maxScanLookbackDays + 1);
      expect(tooNarrow.scanLookbackDays, UserPreferences.minScanLookbackDays - 1);
    });

    test('the window takes part in equality', () {
      final at = DateTime(2026, 8, 23);

      expect(
        UserPreferences(updatedAt: at, scanLookbackDays: 30),
        isNot(UserPreferences(updatedAt: at, scanLookbackDays: 60)),
      );
    });
  });
}
