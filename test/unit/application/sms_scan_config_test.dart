import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

/// The window a scan reads, built from what the user chose.
///
/// **What these tests prove:** that the preference reaches the scan, that a
/// value outside the supported range is brought back inside it *here* rather
/// than being trusted, and that the message cap grows with the window so a
/// long scan cannot be silently truncated.
///
/// **What they do not prove:** that anything actually calls this. The two call
/// sites are covered where they live: `background_scan_task_test.dart` for the
/// hourly sweep and `sms_scan_notifier_test.dart` for the manual import.
UserPreferences _prefs(int days) => UserPreferences(
      scanLookbackDays: days,
      updatedAt: DateTime(2026, 8, 23),
    );

void main() {
  group('SmsScanConfig.fromPreferences', () {
    test('reads the window the user chose', () {
      expect(
        SmsScanConfig.fromPreferences(_prefs(30)).lookbackPeriod,
        const Duration(days: 30),
      );
    });

    test('the default preference reproduces the old hardcoded 90 days', () {
      final config = SmsScanConfig.fromPreferences(UserPreferences.defaults());

      expect(config.lookbackPeriod, const Duration(days: 90));
      expect(config.bankSenders, const SmsScanConfig().bankSenders);

      // The window is the old one; the cap deliberately is not. 90 days sits
      // past the ~62-day point where eight messages a day overtakes the 500
      // floor, so the default scan now reads up to 720. The old fixed 500 was
      // itself a silent truncation for anyone taking more than five or six
      // bank messages a day across three months.
      expect(config.maxMessages, 720);
    });

    test('clamps a value below the minimum up to one day', () {
      // The entity deliberately stores whatever is in the row, so a 0 written
      // by an older build or restored from a backup arrives here intact. Left
      // alone it becomes `DateTime.now().subtract(Duration.zero)` - a window of
      // no width - and a negative one reaches into the future. Either returns
      // an empty inbox read, which the user reads as "SMS scanning is broken"
      // rather than as "my setting is wrong".
      expect(
        SmsScanConfig.fromPreferences(_prefs(0)).lookbackPeriod,
        const Duration(days: 1),
      );
      expect(
        SmsScanConfig.fromPreferences(_prefs(-5)).lookbackPeriod,
        const Duration(days: 1),
      );
    });

    test('clamps a value above the maximum down to two years', () {
      // The ceiling is the widest window anything in the app asks for - the
      // one-off `MisparsedAmountRepair` pass. A routine scan reaching further
      // buys nothing and pays for it in inbox reads on every sweep.
      expect(
        SmsScanConfig.fromPreferences(_prefs(5000)).lookbackPeriod,
        const Duration(days: 730),
      );
    });

    test('the message cap holds at 500 for any window up to about two months',
        () {
      // Eight a day is a rate, not a promise: on a one-day window it would
      // cap the read at 8, and a day carrying a statement plus three charges
      // would truncate. The floor holds any window up to about two months at
      // the 500 it has always had, so a short scan keeps its old headroom.
      expect(SmsScanConfig.fromPreferences(_prefs(1)).maxMessages, 500);
      expect(SmsScanConfig.fromPreferences(_prefs(60)).maxMessages, 500);

      // The crossover itself, since two files now cite it in prose: 500 / 8
      // is 62.5, so day 62 is the last one the floor decides and day 63 the
      // first the rate does.
      expect(SmsScanConfig.fromPreferences(_prefs(62)).maxMessages, 500);
      expect(SmsScanConfig.fromPreferences(_prefs(63)).maxMessages, 504);
    });

    test('the message cap grows with a longer window', () {
      // The cap reaches the inbox reader as a SQL `LIMIT`, and truncation there
      // is silent. A year of history against a fixed 500 would simply not
      // contain January, with nothing on screen saying a message was dropped.
      expect(SmsScanConfig.fromPreferences(_prefs(365)).maxMessages, 2920);
      expect(SmsScanConfig.fromPreferences(_prefs(730)).maxMessages, 5840);
    });

    test('the cap is scaled from the clamped window, not the raw one', () {
      // Scaling before clamping would hand the reader a LIMIT of 40,000 for a
      // window that only spans two years - a cap the scan can never reach, and
      // the clamp would then be protecting one of the two derived values only.
      expect(SmsScanConfig.fromPreferences(_prefs(5000)).maxMessages, 5840);
    });
  });
}
