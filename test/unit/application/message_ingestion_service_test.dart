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
/// The account as the repository would return it, carrying whatever balance has
/// been written to it since.
///
/// The mock stands in for a table, so a read after a write has to see the write
/// - otherwise a reconciliation test would pass against the seeded balance and
/// prove nothing.
Account _accountWithStoredBalance(Account account, Map<String, Money> balances) {
  final balance = balances[account.id.value];
  return balance == null ? account : account.copyWith(currentBalance: balance);
}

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

  /// Account balances the repository "holds", keyed by account id.
  late Map<String, Money> balances;

  /// Confidence the categorization engine reports, by raw merchant name.
  late Map<String, double> confidenceByMerchant;

  /// Confidence for any merchant without an entry above.
  late double defaultConfidence;

  final bankAccount = Account(
    id: const AccountId('acc-1'),
    name: 'CIB Current',
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.egp(4000000),
    openingBalance: Money.egp(4000000),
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

  /// The same, with a timestamp of its own.
  ///
  /// The reconciliation tests below turn on which message is newer, and none of
  /// their bodies states a date - so transactionDate falls back to this
  /// timestamp exactly, and the ordering under test is the ordering asserted.
  /// Deliberately not expressed through dates in the body: how those are read
  /// is the parser's business and changing there.
  RawFinancialMessage cibSmsAt(String body, DateTime at) =>
      RawFinancialMessage.fromSms(body: body, sender: 'CIB', receivedAt: at);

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
  //
  // Its *type*, though, is TransactionType.income, same as a salary:
  // `_parseIncomingTransfer` returns income and only outgoing transfers keep
  // TransactionType.transfer. So it is also the fixture that pins how the
  // review-status group treats money arriving from another person.
  final plainCreditSms = cibSms(
    'CIB: EGP 5,000.00 has been credited to your account. '
    'Balance: EGP 12,000.00',
  );
  // Classifies as refund, and the parser names it 'Refund' - which matches no
  // envelope rule, so it categorizes at the default low confidence exactly as
  // a salary does. The pair is what pins the narrowing below.
  final refundSms = cibSms(
    'CIB: Refund of EGP 500.00 has been credited to your card',
  );

  setUpAll(() {
    registerFallbackValue(const BudgetPeriodId('fallback-period'));
    registerFallbackValue(const AccountId('fallback-account'));
    registerFallbackValue(Money.egp(0));
    registerFallbackValue(<String>[]);
    registerFallbackValue(const Duration(days: 90));
    registerFallbackValue(DateTime(2026));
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

    balances = {bankAccount.id.value: bankAccount.currentBalance};

    when(() => accountRepo.getActive()).thenAnswer(
      (_) async => [_accountWithStoredBalance(bankAccount, balances)],
    );
    when(() => accountRepo.getById(any())).thenAnswer((invocation) async {
      final id = invocation.positionalArguments[0] as AccountId;
      if (id != bankAccount.id) return null;
      return _accountWithStoredBalance(bankAccount, balances);
    });
    when(() => accountRepo.updateBalance(any(), any()))
        .thenAnswer((invocation) async {
      final id = invocation.positionalArguments[0] as AccountId;
      balances[id.value] = invocation.positionalArguments[1] as Money;
    });

    // The repository's real query, over the rows the create stub holds: newest
    // transactionDate wins among those that reported a balance, and an ignored
    // row does not count. Modelled rather than stubbed to a fixed answer, so
    // "which message is newest" is decided by the same rule production uses.
    when(() => transactionRepo.latestWithReportedBalance(any()))
        .thenAnswer((invocation) async {
      final id = invocation.positionalArguments[0] as AccountId;
      final candidates = stored.values
          .where((t) => t.accountId == id)
          .where((t) => t.reportedBalance != null)
          .where((t) => t.status != TransactionStatus.ignored)
          .toList()
        ..sort((a, b) => b.transactionDate.compareTo(a.transactionDate));
      return candidates.isEmpty ? null : candidates.first;
    });
    // The other half of the table stand-in, and the query `AccountBalanceSync`
    // derives a balance from: every row on the account, plus any row that names
    // it as a transfer destination. Modelled over the same `stored` map as the
    // reads above, so the balance under test is derived by production's own
    // rule from rows production's own `create` put there.
    when(() => transactionRepo.getAffectingAccount(any()))
        .thenAnswer((invocation) async {
      final id = invocation.positionalArguments[0] as AccountId;
      return stored.values
          .where((t) => t.accountId == id || t.transferToAccountId == id)
          .toList()
        ..sort((a, b) => a.transactionDate.compareTo(b.transactionDate));
    });
    // The two reads `processBatch`'s transfer-linking pass makes, once the
    // message loop is done. Both are modelled over the same stand-in rather
    // than left unstubbed: an unstubbed mocktail method returns null, the link
    // pass throws a TypeError on it, and `processBatch` records that into
    // `errors` instead of rethrowing - correctly, because a linking failure
    // must never fail an import. So every batch test here ran the link pass
    // straight into an exception and stayed green, because nothing read
    // `errors`. The tests below now do.
    //
    // `getAll`, not `getActive`: the linker is given every account the user
    // owns, so a transfer into a switched-off account is not mistaken for a
    // payment to a stranger.
    when(() => accountRepo.getAll()).thenAnswer(
      (_) async => [_accountWithStoredBalance(bankAccount, balances)],
    );
    // The window query, over the rows `create` holds - inclusive at both ends,
    // as the repository's own BETWEEN is.
    when(() => transactionRepo.getByDateRange(any(), any()))
        .thenAnswer((invocation) async {
      final start = invocation.positionalArguments[0] as DateTime;
      final end = invocation.positionalArguments[1] as DateTime;
      return stored.values
          .where((t) =>
              !t.transactionDate.isBefore(start) &&
              !t.transactionDate.isAfter(end))
          .toList()
        ..sort((a, b) => a.transactionDate.compareTo(b.transactionDate));
    });
    // The write half of the link pass: it stamps a shared transferGroupId onto
    // both rows of a pair. Writes back over the row with the same id, so a read
    // after a link sees the group id.
    when(() => transactionRepo.update(any())).thenAnswer((invocation) async {
      final updated = invocation.positionalArguments[0] as Transaction;
      for (final entry in stored.entries.toList()) {
        if (entry.value.id == updated.id) stored[entry.key] = updated;
      }
      return updated;
    });
    when(() => periodRepo.getCurrent())
        .thenAnswer((_) async => BudgetPeriod.forMonth(year: 2026, month: 3));
    // A user whose budget reaches every date these fixtures use. Several are
    // dated March 2025 against a March 2026 current period, and ingestion now
    // files a row against the period containing the row's own date; without
    // this they would all take the "predates the budget" path and confirm
    // uncategorised, which is a different suite's subject.
    when(() => periodRepo.getByDate(any())).thenAnswer(
      (invocation) async => BudgetPeriod.containing(
        invocation.positionalArguments[0] as DateTime,
      ),
    );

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

    // 'Salary' matches no envelope rule, so the salary categorizes at the same
    // low confidence as the purchase beside it - and is still not counted,
    // because income is confirmed on type. Only the purchase is a review item.
    // The callback fires from inside a batch, not just from a direct
    // processMessage call.
    test('leaves a salary out of the count and still announces it', () async {
      final detected = <ParsedTransaction>[];

      final result = await buildService(
        onSalaryDetected: (parsed) async => detected.add(parsed),
      ).processBatch([salarySms, carrefourSms]);

      expect(result.successful, 2);
      expect(result.needsReview, 1);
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

  /// That the batch path runs clean, and that it stays honest when it does
  /// not.
  ///
  /// `processBatch` ends with a transfer-linking pass over the whole batch,
  /// and that pass is wrapped in a catch that records into
  /// [BatchIngestionResult.errors] rather than rethrowing. Nothing in this
  /// file read `errors`, so when the pass gained two repository reads the
  /// mocks did not stub, every batch test above went on passing while the
  /// pass threw a TypeError on its first line. The suite was green and the
  /// thing it exists to verify was not happening.
  ///
  /// Note what [BatchIngestionResult.isFullSuccess] does *not* cover: it is
  /// `failed == 0`, and a linking failure deliberately does not increment
  /// `failed`. Only reading `errors` catches this class of fault, which is
  /// why the first test below asserts on both.
  group('MessageIngestionService batch error reporting', () {
    test('a clean batch reports no errors at all', () async {
      final result = await buildService().processBatch(
        [carrefourSms, spinneysSms],
      );

      expect(result.successful, 2);
      // The assertion that pins the transfer-linking pass. `isFullSuccess`
      // beside it is not redundant and not sufficient: it would hold even
      // with the pass throwing on every batch.
      expect(result.errors, isEmpty);
      expect(result.isFullSuccess, isTrue);
    });

    test('a batch of mixed outcomes still reports no errors', () async {
      final result = await buildService().processBatch([
        carrefourSms,
        spinneysSms,
        carrefourSms, // duplicate
        otpSms, // non-financial, skipped
      ]);

      // A skip and a duplicate are ordinary outcomes, not faults: neither may
      // put anything in `errors`, and the link pass runs over the two rows
      // that did land.
      expect(result.errors, isEmpty);
      expect(result.isFullSuccess, isTrue);
    });

    // The loop's own catch has the same shape as the linking one - it records
    // into `errors` and moves on - and nothing read it either. Unlike the
    // linking catch this one *does* count the message as failed, so it is the
    // only way `isFullSuccess` can go false: `processBatch`'s
    // `case IngestionFailed()` branch is unreachable, because nothing in the
    // codebase constructs an `IngestionFailed`.
    test('a message that throws mid-pipeline is counted and reported',
        () async {
      when(() => categorizationEngine.categorize('CARREFOUR MAADI', any()))
          .thenThrow(StateError('categorization table locked'));

      final result = await buildService().processBatch(
        [carrefourSms, spinneysSms],
      );

      expect(result.failed, 1);
      expect(result.isFullSuccess, isFalse);
      expect(
        result.errors,
        contains(contains('categorization table locked')),
      );
      // And the batch does not abort on it: the message behind the failure is
      // still imported. A scan of a year's inbox must not be lost to one bad
      // row.
      expect(result.successful, 1);
      expect(stored, hasLength(1));
    });

    // The other half of the contract, and the reason the catch is there at
    // all. Both messages were correct and both rows are stored; linking only
    // annotates rows that are already right without it. Failing the batch
    // would offer the user a retry that would re-scan an inbox to fix
    // something no message was wrong about.
    test('a failing transfer link is reported but does not fail the import',
        () async {
      when(() => transactionRepo.getByDateRange(any(), any()))
          .thenThrow(StateError('ledger query unavailable'));

      final result = await buildService().processBatch(
        [carrefourSms, spinneysSms],
      );

      expect(result.successful, 2);
      expect(result.failed, 0);
      expect(result.isFullSuccess, isTrue);
      expect(stored, hasLength(2));
      expect(
        result.errors,
        contains(contains('Transfer linking failed')),
      );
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
      // `scanSmsInbox` hands `BatchIngestionResult.errors` straight out as
      // `SmsScanResult.errors`, so this is the same guard one layer up: the
      // batch's transfer-linking pass must not be quietly throwing on the one
      // path production actually calls.
      expect(result.errors, isEmpty);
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
      // 'Salary' matches no envelope rule, so categorization is low-confidence
      // here - and the transaction is still not a review item, because income
      // is confirmed on type. Not by virtue of the parser's own 0.95 either:
      // see the review-status group.
      expect((result as IngestionSuccess).needsReview, isFalse);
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

  /// Which imported rows land in the review queue, and which do not.
  ///
  /// **What these tests prove:** that money arriving - a salary, or a transfer
  /// from another person, both of which `CibMessageParser` types as
  /// [TransactionType.income] - is confirmed however little the categorization
  /// engine could make of it; that a refund is *not*, despite also being an
  /// inflow, because it does want an envelope; that an uncategorised purchase
  /// is not; and that [MessageIngestionService.autoConfirmThreshold] is
  /// inclusive at its boundary.
  ///
  /// **What they do not prove:** anything about ATM withdrawals or *outgoing*
  /// transfers, which keep their own transaction types and are deliberately
  /// untouched here - what review means for the cash side of a withdrawal has
  /// not been decided. Nor what the review queue then *does* with a row: the
  /// inbox's two actions live in `review_inbox_screen.dart`, and the fact that
  /// Ignoring income would drop it out of the derived account balance is
  /// `account_balance_sync_test.dart`'s to hold, not this file's.
  group('MessageIngestionService review status', () {
    test('a salary is stored confirmed, not queued for review', () async {
      // Not because the merchant is missing - the parser hardcodes 'Salary' -
      // but because `categorize('Salary')` matches nothing at any of the five
      // levels and falls through to confidence 0.0 with no envelope. There is
      // no envelope a salary *should* match, so the row was stored needsReview
      // with no honest way to clear it, and the review queue gained one
      // permanent entry per month, forever.
      await buildService().processMessage(salarySms);

      final created = stored.values.single;
      expect(created.transactionType, TransactionType.income);
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a refund with no envelope still needs review', () async {
      // Scoped to income alone. A refund *does* want an envelope -
      // EnvelopeSpendSync subtracts it to give that budget back - so an
      // uncategorised one is correctly flagged.
      await buildService().processMessage(refundSms);

      final created = stored.values.single;
      expect(created.transactionType, TransactionType.refund);
      expect(created.status, TransactionStatus.needsReview);
    });

    test('an uncategorised purchase still needs review', () async {
      await buildService().processMessage(carrefourSms);

      expect(stored.values.single.status, TransactionStatus.needsReview);
    });

    // Decided rather than inherited: money from another person raises the bank
    // balance, needs no envelope and flows to savings while unallocated,
    // exactly as a salary does, so it is confirmed by the same rule. Worth an
    // assertion of its own because it reaches that rule via a *classification*
    // this file already had a fixture for and never checked the status of -
    // `_parseIncomingTransfer` types it income, and only outgoing transfers
    // keep TransactionType.transfer.
    test('an incoming transfer is confirmed like a salary', () async {
      await buildService().processMessage(plainCreditSms);

      final created = stored.values.single;
      expect(created.transactionType, TransactionType.income);
      expect(created.status, TransactionStatus.confirmed);
    });

    // The threshold is inclusive, and nothing fed it its own value before, so
    // `>=` could have been mutated to `>` with every test still green.
    // `CategorizationEngine._defaultRuleConfidence` is 0.85 precisely because
    // it must sit *under* this line, which only means anything if the line
    // itself is pinned.
    test('confidence exactly at the threshold confirms', () async {
      defaultConfidence = MessageIngestionService.autoConfirmThreshold;

      await buildService().processMessage(carrefourSms);

      expect(stored.values.single.status, TransactionStatus.confirmed);
    });

    test('confidence a hair under the threshold does not', () async {
      defaultConfidence = MessageIngestionService.autoConfirmThreshold - 0.01;

      await buildService().processMessage(carrefourSms);

      expect(stored.values.single.status, TransactionStatus.needsReview);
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

  // AccountRepositoryImpl.updateBalance existed, was documented "called
  // internally when transactions change", was not on the AccountRepository
  // interface, and had zero callers - so current_balance_minor was written when
  // an account was created and never again, and the balance on the Home screen
  // did not move for a single imported transaction.
  //
  // The rule is derived, not accumulated: the balance reported by the account's
  // newest balance-bearing transaction, plus every movement recorded since.
  // Anchoring on the bank's latest word keeps it order-independent and
  // self-correcting, which a running total of deltas would not be; applying the
  // movements after it is what stops a message quoting no balance - or anything
  // the user typed in by hand - being invisible.
  //
  // The anchor half of that was `_reconcileAccountBalance`, which this replaced.
  // See `AccountBalanceSync`.
  group('MessageIngestionService account reconciliation', () {
    // Neither body states a date, so each transaction is dated by its own
    // message timestamp - see cibSmsAt.
    final newerDebit = cibSmsAt(
      'CIB: Your account ending with#1234 was debited with EGP 250.00 '
      'at TALABAT. Your available balance is EGP 4500.00',
      DateTime(2026, 8, 19, 10),
    );
    final olderDebit = cibSmsAt(
      'CIB: Your account ending with#1234 was debited with EGP 100.00 '
      'at SPINNEYS. Your available balance is EGP 9000.00',
      DateTime(2026, 8, 15, 10),
    );

    Future<Money> currentBalance() async {
      final account = await accountRepo.getById(bankAccount.id);
      return account!.currentBalance;
    }

    test('sets the account balance from the message', () async {
      await buildService().processMessage(newerDebit);

      expect((await currentBalance()).majorUnits, closeTo(4500.00, 0.01));
    });

    test('an older message does not overwrite a newer balance', () async {
      final service = buildService();
      await service.processMessage(newerDebit);
      await service.processMessage(olderDebit);

      // The 19/08 figure is the bank's latest word, whichever order the two
      // arrived in - a backfill scan reads an inbox oldest-first and a pasted
      // message can be months old, so arrival order carries no information.
      expect((await currentBalance()).majorUnits, closeTo(4500.00, 0.01));
    });

    test('the same pair in the other order reaches the same balance', () async {
      final service = buildService();
      await service.processMessage(olderDebit);
      await service.processMessage(newerDebit);

      expect((await currentBalance()).majorUnits, closeTo(4500.00, 0.01));
    });

    test('a message stating no balance leaves the account alone', () async {
      final service = buildService();
      await service.processMessage(newerDebit);
      await service.processMessage(cardLimitSms);

      expect((await currentBalance()).majorUnits, closeTo(4500.00, 0.01));
      // And costs no second write. The card charge leaves the same figure as
      // the newest balance-bearing message, so re-applying it would be a
      // no-op write that still wakes every account listener.
      verify(() => accountRepo.updateBalance(any(), any())).called(1);
    });

    test('a first-ever message that states no balance still spends the money',
        () async {
      await buildService().processMessage(cardLimitSms);

      // EGP 40,000 opening, less the EGP 1,338 charge. There is no balance to
      // anchor on - a credit-card message reports an available *limit* - so the
      // sum runs from the opening balance, and the charge comes off it.
      //
      // This is the behaviour that used to be missing, and it was the whole of
      // the complaint: reconciliation only ever wrote a balance a message had
      // quoted, so an account whose bank quotes none never moved at all, however
      // much was spent from it.
      expect((await currentBalance()).majorUnits, closeTo(38662.00, 0.01));
      verify(() => accountRepo.updateBalance(any(), any())).called(1);
    });

    test('the opening balance is what an unanchored sum runs from', () async {
      // The pair above and below turn on it, so it is worth pinning on its own:
      // `current_balance_minor` is overwritten by every reconciliation, and
      // deriving from it would compound each import into the next.
      expect(bankAccount.openingBalance, bankAccount.currentBalance);

      await buildService().processMessage(cardLimitSms);

      final expected =
          bankAccount.openingBalance.majorUnits - 1338.00;
      expect((await currentBalance()).majorUnits, closeTo(expected, 0.01));
    });

    test('a duplicate message does not re-reconcile', () async {
      final service = buildService();
      await service.processMessage(newerDebit);
      await service.processMessage(newerDebit); // same body, same hash

      expect((await currentBalance()).majorUnits, closeTo(4500.00, 0.01));
      // The duplicate returns before the transaction is stored, so it must not
      // reach the reconciliation step at all.
      verify(() => accountRepo.updateBalance(any(), any())).called(1);
    });
  });
}
