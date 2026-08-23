import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/background/scan_task.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/application/services/message_ingestion/sms_inbox_reader.dart';
import 'package:spendora/application/services/notifications/app_notification.dart';
import 'package:spendora/application/services/notifications/budget_alert_evaluator.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/value_objects/value_objects.dart';

class _MockSmsInboxReader extends Mock implements SmsInboxReader {}

class _MockMessageIngestionService extends Mock
    implements MessageIngestionService {}

/// The parts of the background sweep that do not need an isolate.
///
/// The two-connection database hazard and the plugin registration cannot be
/// reached from a unit test — that is what the on-device pass is for — but the
/// three decisions the sweep makes can be: when to stay quiet about envelope
/// crossings, in what order the alerts go out, and whether the counters that
/// would explain a field failure are actually printed.
void main() {
  setUpAll(() {
    // scanSmsInbox takes a non-nullable reader positionally and a non-nullable
    // config by name.
    registerFallbackValue(_MockSmsInboxReader());
    registerFallbackValue(const SmsScanConfig());
  });

  final DateTime fixedDate = DateTime(2026, 8, 19);

  UserPreferences preferences({
    bool notifyNeedsReview = true,
    bool genericNotifications = false,
    int scanLookbackDays = 90,
  }) =>
      UserPreferences(
        notifyNeedsReview: notifyNeedsReview,
        genericNotifications: genericNotifications,
        scanLookbackDays: scanLookbackDays,
        updatedAt: fixedDate,
      );

  SmsScanResult scanResult({int processed = 0, int needsReview = 0}) =>
      SmsScanResult(
        totalScanned: 400,
        matched: 400,
        processed: processed,
        skipped: 0,
        duplicates: 400 - processed,
        failed: 0,
        needsReview: needsReview,
        errors: const <String>[],
        duration: const Duration(seconds: 2),
      );

  Envelope envelope(String id) => Envelope(
        id: EnvelopeId(id),
        name: 'Groceries',
        icon: 'shopping_cart',
        budgetPeriodId: const BudgetPeriodId('period-1'),
        allocatedAmount: Money.egp(100000),
        spentAmount: Money.egp(95000),
        rolloverMode: RolloverMode.positiveOnly,
        rolloverAmount: Money.zero(Currency.egp),
        createdAt: fixedDate,
        updatedAt: fixedDate,
      );

  group('isBackfillSweep', () {
    test('a sweep that ingested nothing is not a backfill', () {
      expect(isBackfillSweep(scanResult()), isFalse);
    });

    test('an hour of ordinary spending is not a backfill', () {
      expect(
        isBackfillSweep(scanResult(processed: backfillProcessedLimit)),
        isFalse,
      );
    });

    test('one transaction past the limit is a backfill', () {
      expect(
        isBackfillSweep(scanResult(processed: backfillProcessedLimit + 1)),
        isTrue,
      );
    });

    test('a first sweep over three months of history is a backfill', () {
      expect(isBackfillSweep(scanResult(processed: 137)), isTrue);
    });

    test('a scan that never ran is not a backfill', () {
      // SMS unavailable or the permission revoked: nothing was ingested, so
      // there is nothing to suppress either.
      expect(isBackfillSweep(null), isFalse);
    });
  });

  group('EnvelopeAlertQueue', () {
    test('records crossings without announcing them', () async {
      final EnvelopeAlertQueue queue = EnvelopeAlertQueue();

      await queue.add(envelope('env-1'), BudgetAlertLevel.nearingBudget);
      await queue.add(envelope('env-2'), BudgetAlertLevel.overspent);

      expect(queue.length, 2);
    });

    test('flush delivers in the order the crossings were raised', () async {
      // One envelope crossing 80% and then 100% in the same sweep posts twice
      // under the same notification id, so the last one delivered is the one
      // the user is left looking at.
      final EnvelopeAlertQueue queue = EnvelopeAlertQueue();
      await queue.add(envelope('env-1'), BudgetAlertLevel.nearingBudget);
      await queue.add(envelope('env-1'), BudgetAlertLevel.overspent);

      final List<BudgetAlertLevel> delivered = <BudgetAlertLevel>[];
      final int count = await queue.flush((Envelope _, BudgetAlertLevel level) async {
        delivered.add(level);
      });

      expect(count, 2);
      expect(delivered, <BudgetAlertLevel>[
        BudgetAlertLevel.nearingBudget,
        BudgetAlertLevel.overspent,
      ]);
      expect(queue.length, 0, reason: 'a flushed queue must not replay');
    });

    test('one failed delivery does not cost the others', () async {
      final EnvelopeAlertQueue queue = EnvelopeAlertQueue();
      await queue.add(envelope('env-1'), BudgetAlertLevel.overspent);
      await queue.add(envelope('env-2'), BudgetAlertLevel.overspent);

      final List<String> delivered = <String>[];
      final int count = await queue.flush((
        Envelope envelope,
        BudgetAlertLevel _,
      ) async {
        if (envelope.id.value == 'env-1') throw StateError('post failed');
        delivered.add(envelope.id.value);
      });

      expect(count, 2);
      expect(delivered, <String>['env-2']);
    });

    test('discard empties the queue and reports how many were dropped', () async {
      final EnvelopeAlertQueue queue = EnvelopeAlertQueue();
      await queue.add(envelope('env-1'), BudgetAlertLevel.overspent);
      await queue.add(envelope('env-2'), BudgetAlertLevel.nearingBudget);

      expect(queue.discard(), 2);
      expect(queue.length, 0);
      expect(queue.discard(), 0);
    });
  });

  group('runBackgroundSweep', () {
    late _MockSmsInboxReader reader;
    late _MockMessageIngestionService ingestion;
    late EnvelopeAlertQueue alerts;
    late List<AppNotification> shown;
    late List<({Envelope envelope, BudgetAlertLevel level})> envelopeAlerts;
    late List<String> log;
    late DebugPrintCallback originalPrint;

    /// The one call the sweep makes on the pipeline.
    ///
    /// Named once so the stubs below do not each restate the matcher:
    /// mocktail matches on named arguments, so `config` has to appear in it
    /// even though only one test here is about which config was used.
    Future<SmsScanResult> scanCall() =>
        ingestion.scanSmsInbox(any(), config: any(named: 'config'));

    /// Runs the sweep with [result] as the observed scan outcome.
    Future<bool> sweep({
      SmsScanResult? result,
      int backlog = 0,
      UserPreferences? prefs,
    }) {
      return runBackgroundSweep(
        reader: reader,
        ingestion: ingestion,
        scanResult: () => result,
        alerts: alerts,
        preferences: prefs ?? preferences(),
        readBacklogCount: () async => backlog,
        show: (AppNotification notification) async => shown.add(notification),
        deliverEnvelopeAlert: (Envelope envelope, BudgetAlertLevel level) async {
          envelopeAlerts.add((envelope: envelope, level: level));
        },
      );
    }

    setUp(() {
      reader = _MockSmsInboxReader();
      ingestion = _MockMessageIngestionService();
      alerts = EnvelopeAlertQueue();
      shown = <AppNotification>[];
      envelopeAlerts = <({Envelope envelope, BudgetAlertLevel level})>[];
      log = <String>[];

      when(() => reader.isEnabled).thenAnswer((_) async => true);
      when(scanCall)
          .thenAnswer((_) async => scanResult());

      // debugPrint is a mutable global, which is what makes the sweep's only
      // diagnostic channel assertable.
      originalPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => log.add(message ?? '');
    });

    tearDown(() => debugPrint = originalPrint);

    test('a sweep that found nothing reports success and says nothing', () async {
      expect(await sweep(result: scanResult()), isTrue);

      expect(shown, isEmpty);
      expect(envelopeAlerts, isEmpty);
      verify(scanCall).called(1);
    });

    test('new review items produce one aggregate alert', () async {
      when(scanCall)
          .thenAnswer((_) async => scanResult(processed: 1, needsReview: 1));

      await sweep(result: scanResult(processed: 1, needsReview: 1), backlog: 13);

      expect(shown, hasLength(1));
      expect(shown.single.id, needsReviewNotificationId);
      expect(shown.single.channel, NotificationChannelId.review);
      // The backlog is read before the sweep and shown alongside the delta.
      expect(shown.single.body, contains('13'));
    });

    test('an ordinary sweep announces its envelope crossings', () async {
      await alerts.add(envelope('env-1'), BudgetAlertLevel.overspent);

      await sweep(result: scanResult(processed: 2, needsReview: 1), backlog: 2);

      expect(envelopeAlerts, hasLength(1));
      expect(envelopeAlerts.single.level, BudgetAlertLevel.overspent);
      expect(alerts.length, 0);
    });

    test('a backfill sweep suppresses its envelope crossings', () async {
      // Six envelopes crossing 80% and then 100% while catching up on ninety
      // days of history is twelve notifications about spending the user cannot
      // act on any more.
      for (int i = 0; i < 6; i++) {
        await alerts.add(envelope('env-$i'), BudgetAlertLevel.nearingBudget);
        await alerts.add(envelope('env-$i'), BudgetAlertLevel.overspent);
      }

      await sweep(result: scanResult(processed: 137, needsReview: 40), backlog: 40);

      expect(envelopeAlerts, isEmpty);
      expect(alerts.length, 0, reason: 'suppressed alerts must not linger');
      expect(
        log.join('\n'),
        contains('suppressed 12 envelope threshold alert(s)'),
      );
    });

    test('a backfill sweep still announces the review queue', () async {
      when(scanCall)
          .thenAnswer((_) async => scanResult(processed: 137, needsReview: 40));

      await sweep(
        result: scanResult(processed: 137, needsReview: 40),
        backlog: 40,
      );

      expect(shown, hasLength(1));
      expect(shown.single.id, needsReviewNotificationId);
    });

    test('envelope crossings survive the needs-review preference being off',
        () async {
      // The two preferences are independent: `notifyNeedsReview` silences the
      // aggregate alert only, and the sweep still ingests either way.
      await alerts.add(envelope('env-1'), BudgetAlertLevel.overspent);
      when(scanCall)
          .thenAnswer((_) async => scanResult(processed: 1, needsReview: 1));

      await sweep(
        result: scanResult(processed: 1, needsReview: 1),
        backlog: 1,
        prefs: preferences(notifyNeedsReview: false),
      );

      expect(shown, isEmpty);
      expect(envelopeAlerts, hasLength(1));
      verify(scanCall).called(1);
    });

    test('the sweep scans the window the user chose, not a built-in one',
        () async {
      // `runScanJob` takes its config as a required parameter, so it cannot
      // invent a window; this function is the only place that knows the
      // preferences, which makes it the only place the setting can be dropped
      // on the way to the inbox read.
      await sweep(
        result: scanResult(),
        prefs: preferences(scanLookbackDays: 14),
      );

      final SmsScanConfig used = verify(
        () => ingestion.scanSmsInbox(
          any(),
          config: captureAny(named: 'config'),
        ),
      ).captured.single as SmsScanConfig;

      expect(used.lookbackPeriod, const Duration(days: 14));
    });

    test('the scan counters are logged on every sweep', () async {
      await sweep(result: scanResult(processed: 2));

      expect(log.join('\n'), contains('Spendora bg-scan:'));
      expect(log.join('\n'), contains('SmsScanResult('));
    });

    test('failed messages and their errors are logged', () async {
      // processBatch collects per-message exceptions instead of throwing, so
      // without this line a sweep where every message failed looks exactly
      // like a sweep of an empty inbox.
      final SmsScanResult failing = SmsScanResult(
        totalScanned: 3,
        matched: 3,
        processed: 0,
        skipped: 0,
        duplicates: 0,
        failed: 2,
        needsReview: 0,
        errors: const <String>['FOREIGN KEY constraint failed', 'no such table'],
        duration: Duration.zero,
      );

      await sweep(result: failing);

      final String printed = log.join('\n');
      expect(printed, contains('2 message(s) failed'));
      expect(printed, contains('FOREIGN KEY constraint failed'));
      expect(printed, contains('no such table'));
    });

    test('a scan that never ran is logged as such', () async {
      when(() => reader.isEnabled).thenAnswer((_) async => false);

      expect(await sweep(result: null), isTrue);

      expect(log.join('\n'), contains('no scan ran'));
      expect(shown, isEmpty);
    });
  });
}
