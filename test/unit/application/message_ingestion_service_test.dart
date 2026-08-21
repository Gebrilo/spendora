import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/application/services/message_ingestion/sms_inbox_reader.dart';
import 'package:spendora/application/services/parsing/message_parser_registry.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/parsed_transaction.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/value_objects.dart';

class _MockTransactionRepository extends Mock implements TransactionRepository {}

class _MockAccountRepository extends Mock implements AccountRepository {}

class _MockBudgetPeriodRepository extends Mock
    implements BudgetPeriodRepository {}

class _MockCategorizationEngine extends Mock implements CategorizationEngine {}

class _MockEnvelopeSpendSync extends Mock implements EnvelopeSpendSync {}

class _MockSmsInboxReader extends Mock implements SmsInboxReader {}

/// Batch statistics and the salary hook of [MessageIngestionService].
///
/// The parser is deliberately *not* mocked: a real [MessageParserRegistry]
/// classifies real CIB SMS bodies, so "is this a salary message?" is answered
/// by the code that will answer it in production rather than by a stub that
/// would keep passing if classification regressed (salary sat behind the
/// generic `credited` pattern until recently, and a stubbed parse result would
/// have hidden that). Only the pieces the pipeline *writes* through - the
/// repositories - and the confidence-producing [CategorizationEngine] are
/// mocked, because confidence is what decides `needsReview`.
///
/// The transaction repository mock is a tiny stand-in for the table: what
/// `create` writes is what the next `findByHash` returns. That makes duplicate
/// detection real, so "the same salary SMS re-scanned" is exercised end to end
/// instead of being asserted against a hand-fed stub.
void main() {
  const envelopeId = EnvelopeId('env-groceries');
  final receivedAt = DateTime(2026, 3, 15, 9);

  late _MockTransactionRepository transactionRepo;
  late _MockAccountRepository accountRepo;
  late _MockBudgetPeriodRepository periodRepo;
  late _MockCategorizationEngine categorizationEngine;
  late _MockEnvelopeSpendSync spendSync;

  /// Rows the repository "holds", keyed by source reference hash.
  late Map<String, Transaction> stored;

  /// Confidence the categorization engine reports, by raw merchant name.
  late Map<String, double> confidenceByMerchant;

  /// Confidence for any merchant without an entry above.
  late double defaultConfidence;

  final bankAccount = Account(
    id: const AccountId('acc-1'),
    name: 'CIB Current',
    type: AccountType.bank,
    currentBalance: Money.egp(4000000),
    currency: Currency.egp,
    maskedCardDigits: '1234',
    createdAt: receivedAt,
    updatedAt: receivedAt,
  );

  RawFinancialMessage cibSms(String body) => RawFinancialMessage.fromSms(
        body: body,
        sender: 'CIB',
        receivedAt: receivedAt,
      );

  // Real CIB shapes, verified against CibMessageParser: the first classifies
  // as salary, the next two as purchases, the last as a security code (which
  // the pipeline skips as non-financial).
  final salarySms = cibSms(
    'CIB: Salary of EGP 35,000.00 has been credited to your account. '
    'Balance: EGP 40,000.00',
  );
  final carrefourSms = cibSms(
    'Your card ending 1234 was charged EGP 250.50 at CARREFOUR MAADI '
    'on 15/03/2025.',
  );
  final spinneysSms = cibSms(
    'Your card ending 1234 was charged EGP 99.75 at SPINNEYS ZAMALEK '
    'on 16/03/2025.',
  );
  // States a balance the bank calls a balance, which is what makes it the
  // sample for the reported-balance field. It carries no date of its own on
  // purpose, so transactionDate falls back to receivedAt and the tests below
  // control message ordering by timestamp alone - independent of how the
  // parser reads dates out of a body.
  final accountDebitSms = cibSms(
    'CIB: Your account ending with#1234 was debited with EGP 250.00 '
    'at TALABAT. Your available balance is EGP 4500.00',
  );
  // A credit-card charge reports the remaining *limit* - headroom to borrow,
  // not money held - so this one must state no balance at all.
  final cardLimitSms = cibSms(
    'CIB: Your credit card ending with#7956 was charged for EGP 1338.00 '
    'at Instashop. Your available limit is EGP 48662.00',
  );
  final otpSms = cibSms('Your OTP is 123456. Do not share it with anyone.');
  // Classifies as incomingTransfer. The interesting negative for the salary
  // callback: a bare "credited" message is what `classify()` checks
  // *immediately after* salary, so this is the neighbour salary must not be
  // confused with - unlike a purchase, which classify() resolves first and so
  // never reaches the salary check at all.
  final plainCreditSms = cibSms(
    'CIB: EGP 5,000.00 has been credited to your account. '
    'Balance: EGP 12,000.00',
  );

  setUpAll(() {
    registerFallbackValue(const BudgetPeriodId('fallback-period'));
    registerFallbackValue(<String>[]);
    registerFallbackValue(const Duration(days: 90));
    registerFallbackValue(envelopeId);
    registerFallbackValue(
      Transaction.expense(
        accountId: const AccountId('acc-1'),
        envelopeId: envelopeId,
        amount: Money.egp(1),
        transactionDate: DateTime(2026),
      ),
    );
  });

  setUp(() {
    transactionRepo = _MockTransactionRepository();
    accountRepo = _MockAccountRepository();
    periodRepo = _MockBudgetPeriodRepository();
    categorizationEngine = _MockCategorizationEngine();
    spendSync = _MockEnvelopeSpendSync();

    stored = {};
    confidenceByMerchant = {};
    defaultConfidence = 0.20;

    when(() => transactionRepo.findByHash(any()))
        .thenAnswer((invocation) async {
      return stored[invocation.positionalArguments[0] as String];
    });
    when(() => transactionRepo.create(any())).thenAnswer((invocation) async {
      final transaction = invocation.positionalArguments[0] as Transaction;
      final hash = transaction.sourceReferenceHash;
      if (hash != null) stored[hash] = transaction;
      return transaction;
    });

    when(() => accountRepo.getActive()).thenAnswer((_) async => [bankAccount]);
    when(() => periodRepo.getCurrent())
        .thenAnswer((_) async => BudgetPeriod.forMonth(year: 2026, month: 3));

    when(() => categorizationEngine.categorize(any(), any()))
        .thenAnswer((invocation) async {
      final merchant = invocation.positionalArguments[0] as String;
      return CategorizationResult(
        envelopeId: envelopeId,
        confidence: confidenceByMerchant[merchant] ?? defaultConfidence,
        source: CategorizationSource.builtinRule,
      );
    });

    when(() => spendSync.sync(any())).thenAnswer((_) async {});
  });

  MessageIngestionService buildService({
    Future<void> Function(ParsedTransaction parsed)? onSalaryDetected,
  }) {
    return MessageIngestionService(
      parserRegistry: MessageParserRegistry(),
      categorizationEngine: categorizationEngine,
      transactionRepository: transactionRepo,
      accountRepository: accountRepo,
      budgetPeriodRepository: periodRepo,
      envelopeSpendSync: spendSync,
      onSalaryDetected: onSalaryDetected,
    );
  }

  group('MessageIngestionService batch needs-review count', () {
    test('counts every success that landed in review', () async {
      final result = await buildService().processBatch(
        [carrefourSms, spinneysSms],
      );

      expect(result.successful, 2);
      expect(result.needsReview, 2);
    });

    test('reports zero when every success was auto-confirmed', () async {
      defaultConfidence = 0.95;

      final result = await buildService().processBatch(
        [carrefourSms, spinneysSms],
      );

      expect(result.successful, 2);
      expect(result.needsReview, 0);
    });

    test('counts only review-needing successes, not duplicates or skips',
        () async {
      // Confident enough to auto-confirm; Carrefour keeps the default and
      // lands in review.
      confidenceByMerchant['SPINNEYS ZAMALEK'] = 0.95;

      final result = await buildService().processBatch([
        carrefourSms,
        spinneysSms,
        carrefourSms, // same body, same hash -> duplicate
        otpSms, // security code -> skipped as non-financial
      ]);

      expect(result.totalProcessed, 4);
      expect(result.successful, 2);
      expect(result.duplicates, 1);
      expect(result.skipped, 1);
      expect(result.failed, 0);
      expect(result.needsReview, 1);
    });

    // The salary path lands in review like any other low-confidence message -
    // 'Salary' matches no envelope rule - and the callback fires from inside a
    // batch, not just from a direct processMessage call.
    test('counts a salary that needs review and still announces it', () async {
      final detected = <ParsedTransaction>[];

      final result = await buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      ).processBatch([salarySms, carrefourSms]);

      expect(result.successful, 2);
      expect(result.needsReview, 2);
      expect(detected, hasLength(1));
      expect(detected.single.merchantRaw, 'Salary');
    });

    test('defaults to zero so existing callers are unaffected', () {
      const result = BatchIngestionResult(
        totalProcessed: 0,
        successful: 0,
        skipped: 0,
        duplicates: 0,
        failed: 0,
        errors: [],
        duration: Duration.zero,
      );

      expect(result.needsReview, 0);
    });
  });

  group('MessageIngestionService scanSmsInbox', () {
    // scanSmsInbox is the only production caller of processBatch, and
    // SmsScanNotifier is the only caller of scanSmsInbox, so this is the path
    // the aggregate "N transactions need review" notification has to read the
    // count from. Guards against it being dropped on the way out again.
    test('carries the batch review count into the scan result', () async {
      final reader = _MockSmsInboxReader();
      when(() => reader.readBankMessages(
            senders: any(named: 'senders'),
            lookback: any(named: 'lookback'),
            limit: any(named: 'limit'),
          )).thenAnswer((_) async => [
            SmsMessage(
              id: 1,
              address: 'CIB',
              body: carrefourSms.body,
              dateReceived: receivedAt.millisecondsSinceEpoch,
            ),
            SmsMessage(
              id: 2,
              address: 'CIB',
              body: spinneysSms.body,
              dateReceived: receivedAt.millisecondsSinceEpoch,
            ),
            SmsMessage(
              id: 3,
              address: 'CIB',
              body: otpSms.body,
              dateReceived: receivedAt.millisecondsSinceEpoch,
            ),
          ]);

      confidenceByMerchant['SPINNEYS ZAMALEK'] = 0.95;

      final result = await buildService().scanSmsInbox(reader);

      expect(result.processed, 2);
      expect(result.skipped, 1);
      expect(result.needsReview, 1);
    });

    test('defaults to zero so existing callers are unaffected', () {
      const result = SmsScanResult(
        totalScanned: 0,
        matched: 0,
        processed: 0,
        skipped: 0,
        duplicates: 0,
        failed: 0,
        errors: [],
        duration: Duration.zero,
      );

      expect(result.needsReview, 0);
    });
  });

  group('MessageIngestionService onSalaryDetected', () {
    test('fires once with the parsed salary transaction', () async {
      final detected = <ParsedTransaction>[];

      final result = await buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      ).processMessage(salarySms);

      expect(result, isA<IngestionSuccess>());
      // 'Salary' matches no envelope rule, so the transaction it creates is
      // itself a review item. Asserted because it is easy to assume the salary
      // path is auto-confirmed by virtue of the parser's own 0.95 confidence;
      // the status comes from categorization confidence, not from the parse.
      expect((result as IngestionSuccess).needsReview, isTrue);
      expect(detected, hasLength(1));
      expect(detected.single.merchantRaw, 'Salary');
      expect(detected.single.amount, Money.egp(3500000));
      expect(detected.single.metadata['income_type'], 'salary');
    });

    test('does not fire for a purchase', () async {
      final detected = <ParsedTransaction>[];

      await buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      ).processMessage(carrefourSms);

      expect(detected, isEmpty);
    });

    test('does not fire for a message that was skipped', () async {
      final detected = <ParsedTransaction>[];

      final result = await buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      ).processMessage(otpSms);

      expect(result, isA<IngestionSkipped>());
      expect(detected, isEmpty);
    });

    // The source hash covers bank, sender, amount, date and the normalized
    // message body, so a re-scanned salary SMS hashes identically and is
    // caught by the duplicate check *before* the callback is reached. This is
    // the whole deduplication story for salary notifications: no separate
    // "already announced this month" bookkeeping is needed.
    test('does not fire again when the same salary SMS is re-ingested',
        () async {
      final detected = <ParsedTransaction>[];
      final service = buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      );

      final first = await service.processMessage(salarySms);
      final second = await service.processMessage(salarySms);

      expect(first, isA<IngestionSuccess>());
      expect(second, isA<IngestionDuplicate>());
      expect(detected, hasLength(1));
    });

    test('does not fire for a plain credited message', () async {
      final detected = <ParsedTransaction>[];

      final result = await buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      ).processMessage(plainCreditSms);

      expect(result, isA<IngestionSuccess>());
      expect(detected, isEmpty);
    });

    // The envelope sync runs uncaught repository writes, so it can throw and
    // take processMessage down with it. The announcement must already have
    // happened by then: the transaction is stored either way, and a salary
    // saved but never announced is a silently missing notification.
    test('announces the salary even when the envelope sync throws', () async {
      final detected = <ParsedTransaction>[];
      when(() => spendSync.sync(any()))
          .thenThrow(StateError('envelope row vanished'));

      final service = buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      );

      await expectLater(
        service.processMessage(salarySms),
        throwsA(isA<StateError>()),
      );

      expect(stored, hasLength(1));
      expect(detected, hasLength(1));
    });

    test('a throwing callback still persists the transaction', () async {
      var called = 0;

      final result = await buildService(
        onSalaryDetected: (parsed) async {
          called++;
          throw StateError('notification channel unavailable');
        },
      ).processMessage(salarySms);

      expect(called, 1);
      expect(result, isA<IngestionSuccess>());
      expect(stored, hasLength(1));
      expect(stored.values.single.merchantRaw, 'Salary');
      verify(() => transactionRepo.create(any())).called(1);
    });

    test('omitting the callback leaves salary ingestion working', () async {
      final result = await buildService().processMessage(salarySms);

      expect(result, isA<IngestionSuccess>());
      expect(stored, hasLength(1));
    });
  });

  // Every parse method extracts ParsedTransaction.balanceAfter and
  // _createTransaction then dropped it: the entity had no field for it, the
  // table had no column, and nothing outside the parser read it. So the
  // balance-extraction work was invisible - correct in the parser and absent
  // from the database.
  group('MessageIngestionService reported balance', () {
    test('stores the balance the message reported', () async {
      final result = await buildService().processMessage(accountDebitSms);

      expect(result, isA<IngestionSuccess>());
      final created = stored.values.single;
      expect(created.reportedBalance?.majorUnits, closeTo(4500.00, 0.01));
    });

    test('stores no balance when the message stated only a limit', () async {
      final result = await buildService().processMessage(cardLimitSms);

      expect(result, isA<IngestionSuccess>());
      // Null rather than zero: an available limit is headroom to borrow, and
      // recording it as a balance would claim the card holds EGP 48,662.
      expect(stored.values.single.reportedBalance, isNull);
    });
  });
}
