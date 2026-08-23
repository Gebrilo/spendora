import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/application/services/message_ingestion/sms_inbox_reader.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

class _MockSmsInboxReader extends Mock implements SmsInboxReader {}

class _MockMessageIngestionService extends Mock
    implements MessageIngestionService {}

/// The manual-import half of "the scan window is the user's to choose".
///
/// `SmsScanConfig.fromPreferences` is unit-tested in `sms_scan_config_test.dart`
/// and the background half in `background_scan_task_test.dart` - the sweep is
/// where preferences are read, whereas `scan_job_test.dart` is handed a config
/// and can only prove pass-through. Neither proves that the
/// button on the import screen reads the preference — `startScan` is reached
/// from `import_messages_screen.dart` and Home with no argument at all, so its
/// *default* is the manual scan's window, and a const default there would
/// ignore the setting for every user who never passes one.
///
/// Lives in its own file rather than in `message_ingestion_service_test.dart`:
/// `SmsScanNotifier` is a provider-layer notifier and needs a
/// `ProviderContainer`, which nothing in that service-level file sets up.
SmsScanResult _emptyScan() => const SmsScanResult(
      totalScanned: 0,
      matched: 0,
      processed: 0,
      skipped: 0,
      duplicates: 0,
      failed: 0,
      errors: <String>[],
      duration: Duration.zero,
    );

void main() {
  setUpAll(() {
    // scanSmsInbox takes a non-nullable reader positionally and a
    // non-nullable config by name, so both need a fallback to match on.
    registerFallbackValue(_MockSmsInboxReader());
    registerFallbackValue(const SmsScanConfig());
  });

  late _MockSmsInboxReader reader;
  late _MockMessageIngestionService ingestion;

  /// A container whose only real collaborators are the two mocks and whatever
  /// [preferences] does when the notifier reads it.
  ProviderContainer containerReading(
    UserPreferences Function() preferences,
  ) {
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[
        smsInboxReaderProvider.overrideWithValue(reader),
        messageIngestionServiceProvider.overrideWithValue(ingestion),
        userPreferencesProvider.overrideWith((Ref ref) => preferences()),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  /// A container holding a stored preference of [scanLookbackDays] days.
  ProviderContainer containerWith({required int scanLookbackDays}) =>
      containerReading(() => UserPreferences(
            scanLookbackDays: scanLookbackDays,
            updatedAt: DateTime(2026, 8, 23),
          ));

  /// Matches any call to the one method `startScan` reaches the pipeline by.
  Future<SmsScanResult> anyScan() => ingestion.scanSmsInbox(
        any(),
        config: any(named: 'config'),
        onProgress: any(named: 'onProgress'),
      );

  /// The config `startScan` actually handed the ingestion pipeline.
  SmsScanConfig configUsed() => verify(
        () => ingestion.scanSmsInbox(
          any(),
          config: captureAny(named: 'config'),
          onProgress: any(named: 'onProgress'),
        ),
      ).captured.single as SmsScanConfig;

  setUp(() {
    reader = _MockSmsInboxReader();
    ingestion = _MockMessageIngestionService();
    when(() => ingestion.scanSmsInbox(
          any(),
          config: any(named: 'config'),
          onProgress: any(named: 'onProgress'),
        )).thenAnswer((_) async => _emptyScan());
  });

  group('SmsScanNotifier.startScan', () {
    test('with no argument, reads the window the user chose', () async {
      final ProviderContainer container = containerWith(scanLookbackDays: 30);

      await container.read(smsScanNotifierProvider.notifier).startScan();

      expect(configUsed().lookbackPeriod, const Duration(days: 30));
    });

    test('an explicit config still wins over the preference', () async {
      // The repair pass and any future caller with a window of its own must
      // keep being able to say so; reading preferences is the default, not a
      // rule.
      final ProviderContainer container = containerWith(scanLookbackDays: 30);

      await container.read(smsScanNotifierProvider.notifier).startScan(
            config: const SmsScanConfig(lookbackPeriod: Duration(days: 730)),
          );

      expect(configUsed().lookbackPeriod, const Duration(days: 730));
    });

    test('a second scan cannot start while the first is still claiming one',
        () async {
      // The guard used to be `state.isScanning`, which was set in the same
      // synchronous run as the check. Reading preferences put an await between
      // them, and `_checkDuplicate` is a `findByHash` followed by an insert
      // with no UNIQUE constraint behind it - so two scans racing over one
      // inbox both miss every hash and both write.
      final ProviderContainer container = containerWith(scanLookbackDays: 30);
      final SmsScanNotifier notifier =
          container.read(smsScanNotifierProvider.notifier);

      await Future.wait(<Future<void>>[
        notifier.startScan(),
        notifier.startScan(),
      ]);

      verify(anyScan).called(1);
    });

    test('a preferences failure is not dressed up as a failed scan', () async {
      // The read sits outside the try that maps failures onto SmsScanState on
      // purpose: a storage fault has not scanned anything, and an error state
      // would offer the user a retry that cannot help. Without this test the
      // paragraph saying so is prose a tidy-up can delete with a green suite.
      final ProviderContainer container = containerReading(
        () => throw StateError('preferences unreadable'),
      );
      final SmsScanNotifier notifier =
          container.read(smsScanNotifierProvider.notifier);

      await expectLater(notifier.startScan(), throwsStateError);

      expect(container.read(smsScanNotifierProvider), isA<SmsScanIdle>());
      verifyNever(anyScan);
    });

    test('a failed scan claim is released, so the next attempt can run',
        () async {
      // The other half of the in-flight flag: taken synchronously, released in
      // a finally. A flag left set by the throw above would wedge the import
      // button for the rest of the session.
      bool fail = true;
      final ProviderContainer container = containerReading(() {
        if (fail) throw StateError('preferences unreadable');
        return UserPreferences(
          scanLookbackDays: 30,
          updatedAt: DateTime(2026, 8, 23),
        );
      });
      final SmsScanNotifier notifier =
          container.read(smsScanNotifierProvider.notifier);

      await expectLater(notifier.startScan(), throwsStateError);
      fail = false;
      container.invalidate(userPreferencesProvider);

      await notifier.startScan();

      expect(configUsed().lookbackPeriod, const Duration(days: 30));
    });

    test('the stored default still produces the old 90-day scan', () async {
      // An install that never opens the picker must scan exactly what it
      // always did.
      final ProviderContainer container = containerWith(
        scanLookbackDays: UserPreferences.defaults().scanLookbackDays,
      );

      await container.read(smsScanNotifierProvider.notifier).startScan();

      expect(configUsed().lookbackPeriod, const Duration(days: 90));
    });
  });
}
