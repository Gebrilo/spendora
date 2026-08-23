import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/background/scan_job.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/application/services/message_ingestion/sms_inbox_reader.dart';
import 'package:spendora/application/services/notifications/app_notification.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

class _MockSmsInboxReader extends Mock implements SmsInboxReader {}

class _MockMessageIngestionService extends Mock
    implements MessageIngestionService {}

/// A scan outcome carrying [needsReview] new review items.
///
/// Every other field is filler: `runScanJob` reads the review delta and
/// nothing else off the result.
SmsScanResult _scanResult({int needsReview = 0}) => SmsScanResult(
      totalScanned: needsReview,
      matched: needsReview,
      processed: needsReview,
      skipped: 0,
      duplicates: 0,
      failed: 0,
      needsReview: needsReview,
      errors: const <String>[],
      duration: Duration.zero,
    );

void main() {
  // scanSmsInbox takes a non-nullable SmsInboxReader positionally and a
  // non-nullable SmsScanConfig by name, so any() needs a fallback instance of
  // each to build its matcher from.
  setUpAll(() {
    registerFallbackValue(_MockSmsInboxReader());
    registerFallbackValue(const SmsScanConfig());
  });

  late _MockSmsInboxReader reader;
  late _MockMessageIngestionService ingestion;

  setUp(() {
    reader = _MockSmsInboxReader();
    ingestion = _MockMessageIngestionService();
    // Unstubbed members of a mock throw rather than returning a zero value, so
    // the happy path is stubbed here and overridden per test.
    when(() => reader.isEnabled).thenAnswer((_) async => true);
    when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
        .thenAnswer((_) async => _scanResult());
  });

  group('runScanJob', () {
    test('the sweep reads the window the user chose, not a hardcoded 90 days',
        () async {
      // The background sweep was the one call site taking SmsScanConfig's const
      // default, so it was the one a changed setting would silently not reach.
      await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: SmsScanConfig.fromPreferences(
          UserPreferences(
            scanLookbackDays: 30,
            updatedAt: DateTime(2026, 8, 23),
          ),
        ),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 0,
      );

      final SmsScanConfig used = verify(
        () => ingestion.scanSmsInbox(
          any(),
          config: captureAny(named: 'config'),
        ),
      ).captured.single as SmsScanConfig;

      expect(used.lookbackPeriod, const Duration(days: 30));
    });

    test('returns null when the sweep found nothing needing review', () async {
      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 0,
      );

      expect(alert, isNull);
      verify(() => ingestion.scanSmsInbox(any(), config: any(named: 'config'))).called(1);
    });

    test('a sweep that found nothing stays silent even with a backlog',
        () async {
      // The delta is the trigger: a standing queue must not be re-announced
      // every hour when the sweep added nothing to it.
      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 13,
      );

      expect(alert, isNull);
    });

    test('three new review items produce exactly one review-channel alert',
        () async {
      when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
          .thenAnswer((_) async => _scanResult(needsReview: 3));

      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 3,
      );

      expect(alert, isNotNull);
      expect(alert!.channel, NotificationChannelId.review);
      expect(alert.id, needsReviewNotificationId);
      expect(alert.body, contains('3'));
      expect(alert.body, contains('transactions'));
      expect(alert.deepLink, '/transactions/review');
    });

    test('thirty new review items still produce one alert, not thirty',
        () async {
      // The return type enforces this - there is nowhere to put a second
      // alert - but the count belongs in the body, so assert it lands there.
      when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
          .thenAnswer((_) async => _scanResult(needsReview: 30));

      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 30,
      );

      expect(alert, isNotNull);
      expect(alert!.id, needsReviewNotificationId);
      expect(alert.body, contains('30'));
    });

    test('one new review item reads in the singular', () async {
      when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
          .thenAnswer((_) async => _scanResult(needsReview: 1));

      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 1,
      );

      expect(alert!.body, contains('1 transaction'));
      expect(alert.body, isNot(contains('1 transactions')));
    });

    test('three new review items read in the plural', () async {
      when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
          .thenAnswer((_) async => _scanResult(needsReview: 3));

      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 3,
      );

      expect(alert!.body, contains('3 transactions'));
    });

    test('notifyNeedsReview: false stays silent but still sweeps the inbox',
        () async {
      when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
          .thenAnswer((_) async => _scanResult(needsReview: 4));

      final alert = await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: const SmsScanConfig(),
        notifyNeedsReview: false,
        genericContent: false,
        backlogCount: 4,
      );

      expect(alert, isNull);
      // The point of the test: ingesting the transactions is valuable whether
      // or not the user wants to be told about them.
      verify(() => ingestion.scanSmsInbox(any(), config: any(named: 'config'))).called(1);
    });

    group('backlog versus delta', () {
      test('a delta of 1 against a backlog of 13 conveys both numbers',
          () async {
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenAnswer((_) async => _scanResult(needsReview: 1));

        final alert = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: false,
          backlogCount: 13,
        );

        expect(alert, isNotNull);
        expect(alert!.body, contains('1'));
        expect(alert.body, contains('13'));
      });

      test('the same delta and backlog is stated once, not as "3 of 3"',
          () async {
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenAnswer((_) async => _scanResult(needsReview: 3));

        final alert = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: false,
          backlogCount: 3,
        );

        final numbers = RegExp(r'\d+')
            .allMatches(alert!.body)
            .map((Match m) => m.group(0))
            .toList();
        expect(numbers, <String>['3']);
      });

      test('a backlog below the delta cannot claim fewer than just arrived',
          () async {
        // A stale backlog read must never produce "5 new, 2 waiting in total".
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenAnswer((_) async => _scanResult(needsReview: 5));

        final alert = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: false,
          backlogCount: 2,
        );

        expect(alert!.body, isNot(contains('2')));
        expect(alert.body, contains('5'));
      });
    });

    group('genericContent', () {
      test('names no amount, no currency and no merchant', () async {
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenAnswer((_) async => _scanResult(needsReview: 1));

        final alert = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: true,
          backlogCount: 13,
        );

        expect(alert, isNotNull);
        final text = '${alert!.title} ${alert.body}';

        // Absence, not presence, is the contract here: this body can appear on
        // a lock screen.
        expect(text, isNot(contains('EGP')));
        expect(text, isNot(contains('E£')));
        expect(text.toLowerCase(), isNot(contains('carrefour')));
        expect(text.toLowerCase(), isNot(contains('at ')));
        // No decimal figure anywhere - an amount always carries one.
        expect(text, isNot(matches(RegExp(r'\d[.,]\d'))));
        // The only digits present are the two counts.
        final numbers = RegExp(r'\d+')
            .allMatches(text)
            .map((Match m) => m.group(0))
            .toList();
        expect(numbers, <String>['1', '13']);

        // Still useful: it says how many and where to go.
        expect(alert.body, contains('13'));
        expect(alert.deepLink, '/transactions/review');
      });

      test('a generic body still distinguishes singular from plural', () async {
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenAnswer((_) async => _scanResult(needsReview: 1));

        final alert = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: true,
          backlogCount: 1,
        );

        expect(alert!.body, contains('1 transaction'));
        expect(alert.body, isNot(contains('1 transactions')));
      });

      test('generic and detailed differ, and share id, channel and deep link',
          () async {
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenAnswer((_) async => _scanResult(needsReview: 2));

        final generic = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: true,
          backlogCount: 7,
        );
        final detailed = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: false,
          backlogCount: 7,
        );

        expect(generic!.body, isNot(detailed!.body));
        expect(generic.id, detailed.id);
        expect(generic.channel, detailed.channel);
        expect(generic.deepLink, detailed.deepLink);
      });
    });

    group('failure and permission paths', () {
      test('an SmsReadException from the sweep returns null without throwing',
          () async {
        when(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')))
            .thenThrow(const SmsReadException('permission revoked'));

        await expectLater(
          runScanJob(
            reader: reader,
            ingestion: ingestion,
            config: const SmsScanConfig(),
            notifyNeedsReview: true,
            genericContent: false,
            backlogCount: 13,
          ),
          completion(isNull),
        );
      });

      test('an SmsReadException from the permission check returns null',
          () async {
        when(() => reader.isEnabled)
            .thenThrow(const SmsReadException('channel failed'));

        await expectLater(
          runScanJob(
            reader: reader,
            ingestion: ingestion,
            config: const SmsScanConfig(),
            notifyNeedsReview: true,
            genericContent: false,
            backlogCount: 13,
          ),
          completion(isNull),
        );
        verifyNever(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')));
      });

      test('reading not enabled returns null and attempts no sweep', () async {
        when(() => reader.isEnabled).thenAnswer((_) async => false);

        final alert = await runScanJob(
          reader: reader,
          ingestion: ingestion,
          config: const SmsScanConfig(),
          notifyNeedsReview: true,
          genericContent: false,
          backlogCount: 13,
        );

        expect(alert, isNull);
        verifyNever(() => ingestion.scanSmsInbox(any(), config: any(named: 'config')));
      });
    });
  });
}
