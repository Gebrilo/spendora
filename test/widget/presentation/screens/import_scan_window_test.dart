import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/presentation/screens/import/import_messages_screen.dart';

/// Choosing how far back a scan reads, from the screen that offers it.
///
/// **What these tests prove:** that the window in the prose and on the tile is
/// the stored one rather than a hardcoded 90, that a preset and a custom value
/// both reach the repository, that a value outside the supported range is
/// clamped before the write and reported back to the user, that re-picking the
/// value the tile is *showing* repairs an out-of-range row instead of reading
/// as no change, that the message cap quoted under the picker is the one the
/// scan will use, and that the tile stays on screen after a scan finishes.
///
/// **What they do not prove:** that the background sweep reads any of this -
/// that is `background_scan_task_test.dart`, and nothing here touches the
/// sweep. Nor the clamp arithmetic or the cap formula themselves, which are
/// `sms_scan_config_test.dart`; here the stored row is fixed so the expected
/// numbers are known and the screen is the only thing under test. The picker
/// dialog has no direct coverage either - `_ScanWindowDialog` is private and
/// is only ever reached by tapping through the screen, so its empty-field and
/// Cancel branches are exercised, if at all, from the outside. And nothing
/// here pins the *interval* in the helper text: "hourly" is prose, not
/// `scanFrequency`, and changing `scanFrequency` leaves every test below
/// green. See the note on `_ScanWindowTile`.
///
/// The fake below is an in-memory stand-in so the screen never reaches SQLite.
class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  _FakeUserPreferencesRepository({int scanLookbackDays = 90})
      : stored = UserPreferences.defaults()
            .copyWith(scanLookbackDays: scanLookbackDays);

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
  /// The screen with SMS available and granted, so the scan card renders its
  /// idle content. `isAndroidProvider` is what makes this testable off-device;
  /// the section is Android-only and the test host is not Android.
  Widget subject(_FakeUserPreferencesRepository repository) {
    return ProviderScope(
      overrides: [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
        isAndroidProvider.overrideWithValue(true),
        smsPermissionStatusProvider.overrideWith(
          (ref) async => SmsPermissionStatus.granted,
        ),
      ],
      child: const MaterialApp(home: ImportMessagesScreen()),
    );
  }

  Future<void> openPicker(WidgetTester tester) async {
    await tester.tap(find.text('Scan the last'));
    await tester.pumpAndSettle();
  }

  group('Import - scan window', () {
    testWidgets('the prose names the stored window, not a hardcoded 90',
        (tester) async {
      await tester.pumpWidget(
        subject(_FakeUserPreferencesRepository(scanLookbackDays: 30)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Scan your SMS inbox to find and import CIB bank messages from '
          'the last 30 days.',
        ),
        findsOneWidget,
      );
      expect(find.text('30 days'), findsOneWidget);
    });

    testWidgets('choosing a preset writes it through', (tester) async {
      final repository = _FakeUserPreferencesRepository(scanLookbackDays: 90);
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openPicker(tester);
      await tester.tap(find.text('180 days'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(repository.stored.scanLookbackDays, 180);
      // The row re-reads the invalidated provider, so the write is visible
      // without leaving the screen.
      expect(find.text('180 days'), findsOneWidget);
    });

    testWidgets('a custom value above the range is clamped before the write',
        (tester) async {
      final repository = _FakeUserPreferencesRepository(scanLookbackDays: 90);
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openPicker(tester);
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '5000');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(
        repository.stored.scanLookbackDays,
        UserPreferences.maxScanLookbackDays,
      );
      // Shown back, so a silly number is not silently swallowed.
      expect(find.text('730 days'), findsOneWidget);
      // The tile settling on a number nobody typed reads as the field having
      // been ignored; the snackbar is the only thing that says otherwise, so
      // it is asserted in full rather than by substring.
      expect(
        find.text(
          '5000 is outside the supported 1-730 days. '
          'The scan window is now 730.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('re-picking the displayed value repairs an out-of-range row',
        (tester) async {
      // The tile can only show the clamped window, so with 5000 stored it says
      // 730. Comparing the choice against that displayed 730 would make a
      // deliberate tap on 730 a no-op and leave the 5000 in SQLite forever;
      // the check compares against the raw row instead, so this writes.
      final repository = _FakeUserPreferencesRepository(scanLookbackDays: 5000);
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();
      expect(find.text('730 days'), findsOneWidget);

      await openPicker(tester);
      // 730 is not a preset, so the dialog opens on Custom already holding it.
      expect(find.text('730'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(
        repository.stored.scanLookbackDays,
        UserPreferences.maxScanLookbackDays,
      );
    });

    testWidgets('a custom value below the range is clamped before the write',
        (tester) async {
      final repository = _FakeUserPreferencesRepository(scanLookbackDays: 90);
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      await openPicker(tester);
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '0');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(
        repository.stored.scanLookbackDays,
        UserPreferences.minScanLookbackDays,
      );
    });

    testWidgets('the message cap quoted under the picker is the one the scan '
        'will use', (tester) async {
      // Derived, never literal: the floor of 500 holds at 30 days, and the
      // per-day scaling takes over at 365. Both figures come from
      // SmsScanConfig.fromPreferences.
      await tester.pumpWidget(
        subject(_FakeUserPreferencesRepository(scanLookbackDays: 30)),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('up to 500 messages'),
        findsOneWidget,
        reason: 'below ~62 days the cap is pinned at the floor',
      );

      await tester.pumpWidget(
        subject(_FakeUserPreferencesRepository(scanLookbackDays: 365)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('up to 2920 messages'), findsOneWidget);
    });

    testWidgets('the picker survives a completed scan', (tester) async {
      // Regression guard on placement: inside the card's idle branch the row
      // disappeared once a scan finished, which is exactly when someone
      // decides they want more history.
      final repository = _FakeUserPreferencesRepository();
      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      final element = tester.element(find.byType(ImportMessagesScreen));
      ProviderScope.containerOf(element)
          .read(smsScanNotifierProvider.notifier)
          .state = const SmsScanState.completed(
        SmsScanResult(
          totalScanned: 1,
          matched: 1,
          processed: 1,
          skipped: 0,
          duplicates: 0,
          failed: 0,
          needsReview: 0,
          errors: [],
          duration: Duration(seconds: 1),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Scan Complete'), findsOneWidget);
      expect(find.text('Scan the last'), findsOneWidget);
    });
  });
}
