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
}
