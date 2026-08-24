import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/budget/transfer_linker.dart';
import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/parsing/bank_message_parser.dart';
import 'package:spendora/application/services/parsing/cib/cib_message_parser.dart';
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

/// The second bank, which the app does not have a parser for yet.
///
/// Necessary rather than convenient, and the reason is itself a finding worth
/// recording: `CibMessageParser` is the only parser shipped, it scores a
/// message with no mention of CIB at 0.0, and `_parseIncomingTransfer` and
/// `_parseOutgoingTransfer` extract no card suffix - so today a real
/// two-sided transfer cannot even be *constructed* from two SMS. The receiving
/// bank's message is skipped for want of a parser, and if both messages were
/// CIB's they would resolve to one account and the linker would refuse them as
/// a departure and an arrival on the same account.
///
/// So this stands in for the second bank parser, which is what makes the
/// linking this file tests reachable. It is deliberately minimal: an arrival,
/// with the amount read out of the body, because everything else about parsing
/// is `cib_parser_test.dart`'s subject and nothing here should depend on it.
class _SecondBankParser implements BankMessageParser {
  @override
  String get bankId => 'QNB';

  @override
  String get bankName => 'Qatar National Bank';

  @override
  List<String> get knownSenders => ['QNB'];

  @override
  double supports(RawFinancialMessage message) {
    final sender = message.sender?.toUpperCase() ?? '';
    return sender.contains('QNB') ? 0.95 : 0.0;
  }

  @override
  MessageClassification? classify(RawFinancialMessage message) =>
      MessageClassification.incomingTransfer;

  @override
  ParseResult parse(RawFinancialMessage message) {
    final match =
        RegExp(r'EGP\s+([\d.]+)').firstMatch(message.body.replaceAll(',', ''));
    if (match == null) {
      return ParseSkipped(const ParseFailure(
        reason: ParseFailureReason.missingData,
        message: 'no amount',
      ));
    }

    return ParseSuccess(
      ParsedTransaction(
        type: TransactionType.income,
        amount: Money.egpMajor(double.parse(match.group(1)!)),
        merchantRaw: 'Transfer Received',
        transactionDate: message.receivedAt,
        // Quoted, so resolution reads the message as asset-shaped and files it
        // against the QNB current account rather than flagging it.
        balanceAfter: Money.egp(3000000),
        confidence: 0.90,
        source: message.source,
        sourceHash: 'qnb-${message.body.hashCode}',
        bankId: bankId,
      ),
      MessageClassification.incomingTransfer,
    );
  }
}

/// Joining the two halves of an inter-bank transfer during ingestion.
///
/// **What this file is about, and what it is not.** `transfer_linker_test.dart`
/// owns the judgement - which pairs are one movement and which are two things
/// that happened in the same week. This owns the *wiring*: that a batch runs
/// that judgement once, over every account's rows and not one message's, that
/// what it decides is written to the repository, and that nothing else about
/// the rows is touched.
///
/// **Why the batch and not the message.** [deriveTransferLinks]'s central
/// safeguard is that a row with more than one possible partner is left alone,
/// and a safeguard can only refuse over candidates it can see. Run per message,
/// every pair looks unique because the row that would have contested it has not
/// been imported yet - which is precisely how a wrong link gets made, and a
/// wrong link silently destroys a real transaction. The two tests under 'the
/// view the linker is given' are the ones that fail if this is moved.
void main() {
  const envelopeId = EnvelopeId('env-transfers');
  final sentAt = DateTime(2026, 8, 20, 10);

  late _MockTransactionRepository transactionRepo;
  late _MockAccountRepository accountRepo;
  late _MockBudgetPeriodRepository periodRepo;
  late _MockCategorizationEngine categorizationEngine;
  late _MockEnvelopeSpendSync spendSync;

  late List<Account> accounts;

  /// The ledger, keyed by transaction id, as the repository would hold it.
  late Map<TransactionId, Transaction> ledger;

  Account account({
    required String id,
    required String name,
    required String institution,
  }) {
    return Account(
      id: AccountId(id),
      name: name,
      type: AccountType.bank,
      institution: institution,
      accountClass: AccountClass.asset,
      currentBalance: Money.egp(10000000),
      openingBalance: Money.egp(10000000),
      currency: Currency.egp,
      isActive: true,
      createdAt: sentAt,
      updatedAt: sentAt,
    );
  }

  /// CIB's word for the money leaving: real wording, verified against
  /// `CibMessageParser`, which reads it as [TransactionType.transfer].
  RawFinancialMessage cibSent({
    required String amount,
    DateTime? at,
    String recipient = 'MOHAMED',
  }) =>
      RawFinancialMessage.fromSms(
        body: 'CIB: An amount of EGP $amount has been transferred from your '
            'account ending 1234 to $recipient. '
            'Your available balance is EGP 20000.00',
        sender: 'CIB',
        receivedAt: at ?? sentAt,
      );

  /// The other bank's word for the same money arriving.
  RawFinancialMessage qnbReceived({
    required String amount,
    DateTime? at,
    String from = 'AHMED',
  }) =>
      RawFinancialMessage.fromSms(
        body: 'QNB: EGP $amount was transferred from $from to your account.',
        sender: 'QNB',
        receivedAt: at ?? sentAt,
      );

  setUpAll(() {
    registerFallbackValue(const BudgetPeriodId('fallback-period'));
    registerFallbackValue(const AccountId('fallback-account'));
    registerFallbackValue(Money.egp(0));
    registerFallbackValue(envelopeId);
    registerFallbackValue(DateTime(2026));
    registerFallbackValue(
      Transaction.expense(
        accountId: const AccountId('fallback-account'),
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

    ledger = {};
    accounts = [
      account(id: 'acc-cib', name: 'CIB Current', institution: 'CIB'),
      account(id: 'acc-qnb', name: 'QNB Current', institution: 'QNB'),
    ];

    when(() => transactionRepo.findByHash(any())).thenAnswer((i) async {
      final hash = i.positionalArguments[0] as String;
      for (final transaction in ledger.values) {
        if (transaction.sourceReferenceHash == hash) return transaction;
      }
      return null;
    });
    when(() => transactionRepo.create(any())).thenAnswer((i) async {
      final transaction = i.positionalArguments[0] as Transaction;
      ledger[transaction.id] = transaction;
      return transaction;
    });
    when(() => transactionRepo.update(any())).thenAnswer((i) async {
      final transaction = i.positionalArguments[0] as Transaction;
      ledger[transaction.id] = transaction;
      return transaction;
    });
    // Filters on transaction_date the way the SQL does, so a test can tell a
    // linker that was handed the wrong window from one that was handed none.
    when(() => transactionRepo.getByDateRange(any(), any()))
        .thenAnswer((i) async {
      final start = i.positionalArguments[0] as DateTime;
      final end = i.positionalArguments[1] as DateTime;
      return ledger.values
          .where((t) =>
              !t.transactionDate.isBefore(start) &&
              !t.transactionDate.isAfter(end))
          .toList();
    });
    when(() => transactionRepo.latestWithReportedBalance(any()))
        .thenAnswer((_) async => null);
    when(() => transactionRepo.getAffectingAccount(any()))
        .thenAnswer((i) async {
      final id = i.positionalArguments[0] as AccountId;
      return ledger.values.where((t) => t.accountId == id).toList();
    });

    // Filters on `isActive`, as the query does. Handing the same list back for
    // both would make `getActive` and `getAll` indistinguishable here, and the
    // difference between them is a decision this file defends.
    when(() => accountRepo.getActive())
        .thenAnswer((_) async => accounts.where((a) => a.isActive).toList());
    when(() => accountRepo.getAll())
        .thenAnswer((_) async => List<Account>.of(accounts));
    when(() => accountRepo.getById(any())).thenAnswer((i) async {
      final id = i.positionalArguments[0] as AccountId;
      for (final a in accounts) {
        if (a.id == id) return a;
      }
      return null;
    });
    when(() => accountRepo.updateBalance(any(), any())).thenAnswer((_) async {});
    when(() => accountRepo.getCashAccount()).thenAnswer(
      (_) async => account(id: 'acc-cash', name: 'Cash', institution: 'Cash'),
    );

    when(() => periodRepo.getCurrent())
        .thenAnswer((_) async => BudgetPeriod.forMonth(year: 2026, month: 8));
    when(() => categorizationEngine.categorize(any(), any()))
        .thenAnswer((_) async => const CategorizationResult(
              envelopeId: envelopeId,
              confidence: 0.99,
              source: CategorizationSource.builtinRule,
            ));
    when(() => spendSync.sync(any())).thenAnswer((_) async {});
  });

  MessageIngestionService buildService() {
    return MessageIngestionService(
      parserRegistry: MessageParserRegistry(
        parsers: [CibMessageParser(), _SecondBankParser()],
      ),
      categorizationEngine: categorizationEngine,
      transactionRepository: transactionRepo,
      accountRepository: accountRepo,
      budgetPeriodRepository: periodRepo,
      envelopeSpendSync: spendSync,
    );
  }

  Transaction rowOn(String accountId) => ledger.values
      .firstWhere((t) => t.accountId == AccountId(accountId));

  Iterable<String?> groupIds() =>
      ledger.values.map((t) => t.transferGroupId);

  group('two banks describing one movement', () {
    test('a batch gives both rows one group id', () async {
      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(amount: '5000.00'),
      ]);

      final sent = rowOn('acc-cib');
      final received = rowOn('acc-qnb');

      expect(sent.transferGroupId, isNotNull);
      expect(received.transferGroupId, sent.transferGroupId);
    });

    test('both rows stay in the ledger', () async {
      // Linking says the two rows are one movement; it does not say one of
      // them did not happen. Both messages really arrived, and a user looking
      // for one of them will look for it where their bank put it. Collapsing
      // is for totals and is somebody else's call.
      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(amount: '5000.00'),
      ]);

      expect(ledger, hasLength(2));
      expect(rowOn('acc-cib').transactionType, TransactionType.transfer);
      expect(rowOn('acc-qnb').transactionType, TransactionType.income);
    });

    test('a linked row is stamped as changed', () async {
      // `applyTransferLinks` moves `updatedAt` through `copyWith`, and that is
      // right: the row in the database is no longer the row that was written.
      // Pinned so a future caller does not "fix" it by carrying the old
      // timestamp over onto a row whose contents changed.
      //
      // Asserted against a row that was already in the ledger, with a
      // timestamp from the past, rather than against one written moments
      // earlier in the same batch: `DateTime.now()` has millisecond resolution
      // here, so two writes inside one millisecond would make an
      // is-it-newer assertion pass or fail on the machine's mood.
      final arrival = Transaction(
        id: const TransactionId('tx-arrival'),
        accountId: const AccountId('acc-qnb'),
        transactionType: TransactionType.income,
        amount: Money.egpMajor(5000),
        transactionDate: sentAt,
        source: TransactionSource.androidSms,
        confidenceScore: 0.9,
        status: TransactionStatus.confirmed,
        createdAt: sentAt,
        updatedAt: sentAt,
      );
      ledger[arrival.id] = arrival;

      await buildService().processBatch([cibSent(amount: '5000.00')]);

      expect(ledger[arrival.id]!.transferGroupId, isNotNull);
      expect(ledger[arrival.id]!.updatedAt, isNot(sentAt));
      expect(ledger[arrival.id]!.createdAt, sentAt,
          reason: 'the row was not re-created, only annotated');
    });

    test('rows that are not one movement are left alone', () async {
      // Different amounts, so nothing about them says they are the same money.
      // The whole file would pass against an implementation that grouped
      // everything it was given, without this.
      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(amount: '7500.00'),
      ]);

      expect(ledger, hasLength(2));
      expect(groupIds(), everyElement(isNull));
    });

    test('a row that already has a partner is not re-linked', () async {
      // Pre-existing arrival, already grouped by an earlier pass. Re-linking
      // it would put one row in two groups, and every count that collapses on
      // the group would then disagree with every other.
      final existing = Transaction(
        id: const TransactionId('tx-already-grouped'),
        accountId: const AccountId('acc-qnb'),
        transactionType: TransactionType.income,
        amount: Money.egpMajor(5000),
        transactionDate: sentAt,
        source: TransactionSource.androidSms,
        confidenceScore: 0.9,
        status: TransactionStatus.confirmed,
        transferGroupId: 'group-from-an-earlier-pass',
        createdAt: sentAt,
        updatedAt: sentAt,
      );
      ledger[existing.id] = existing;

      await buildService().processBatch([cibSent(amount: '5000.00')]);

      expect(
        ledger[existing.id]!.transferGroupId,
        'group-from-an-earlier-pass',
      );
      expect(rowOn('acc-cib').transferGroupId, isNull);
    });

    test('a pair with no freshly imported half is left as it was', () async {
      // Both halves were imported by some earlier scan and left unlinked. An
      // unrelated import today does not go back and rewrite them: the user has
      // already looked at those rows, and a scan of new messages silently
      // changing old ones is a surprise nobody asked for. They remain
      // mergeable by hand, which is the whole reason a missed link is the
      // survivable failure.
      final oldSent = Transaction(
        id: const TransactionId('tx-old-sent'),
        accountId: const AccountId('acc-cib'),
        transactionType: TransactionType.transfer,
        amount: Money.egpMajor(1234),
        transactionDate: sentAt,
        source: TransactionSource.androidSms,
        confidenceScore: 0.9,
        status: TransactionStatus.confirmed,
        createdAt: sentAt,
        updatedAt: sentAt,
      );
      final oldReceived = Transaction(
        id: const TransactionId('tx-old-received'),
        accountId: const AccountId('acc-qnb'),
        transactionType: TransactionType.income,
        amount: Money.egpMajor(1234),
        transactionDate: sentAt,
        source: TransactionSource.androidSms,
        confidenceScore: 0.9,
        status: TransactionStatus.confirmed,
        createdAt: sentAt,
        updatedAt: sentAt,
      );
      ledger[oldSent.id] = oldSent;
      ledger[oldReceived.id] = oldReceived;

      await buildService().processBatch([cibSent(amount: '9999.00')]);

      expect(ledger[oldSent.id]!.transferGroupId, isNull);
      expect(ledger[oldReceived.id]!.transferGroupId, isNull);
    });
  });

  group('the view the linker is given', () {
    test('importing one message links nothing', () async {
      // The single-message path does not link at all. It cannot: the row it
      // just wrote is the only thing it knows about, and the row that would
      // contest a pairing may be the very next message in the inbox.
      final service = buildService();

      await service.processMessage(cibSent(amount: '5000.00'));
      await service.processMessage(qnbReceived(amount: '5000.00'));

      expect(ledger, hasLength(2));
      expect(groupIds(), everyElement(isNull));
    });

    test('a contested arrival stops the link that a message-at-a-time view '
        'would have made', () async {
      // The mutation this is written against: move linking from the batch into
      // `processMessage`. Ingested in this order, a per-message linker sees the
      // departure and the first arrival, finds exactly one candidate, and
      // links them - and by the time the second, equally good arrival lands,
      // the departure already has a group and is skipped. The link stands, and
      // it is a coin toss.
      //
      // Run once over the whole batch, all three rows are visible at the same
      // time, the departure has two possible partners, and every pair touching
      // it is dropped.
      accounts = [
        ...accounts,
        account(id: 'acc-boa', name: 'BoA Current', institution: 'BOA'),
      ];

      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(amount: '5000.00', from: 'AHMED'),
        // Same amount, same day, a different account: a second reading of the
        // same departure that nothing here can choose between.
        RawFinancialMessage.fromSms(
          body: 'QNB: EGP 5000.00 was transferred from SARA to your account.',
          sender: 'QNB',
          receivedAt: sentAt.add(const Duration(minutes: 5)),
        ),
      ]);

      expect(ledger, hasLength(3));
      expect(groupIds(), everyElement(isNull));
    });

    test('an unambiguous pair still links beside an unrelated row', () async {
      // The refusal above is scoped to the rows in contention, not to the
      // batch. A linker that gave up on everything the moment anything was
      // contested would be useless on a real inbox - and a test that only
      // proved refusals would pass against one.
      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(amount: '5000.00'),
        cibSent(amount: '80.00', recipient: 'VODAFONE'),
      ]);

      expect(ledger, hasLength(3));
      final grouped =
          ledger.values.where((t) => t.transferGroupId != null).toList();
      expect(grouped, hasLength(2));
      expect(grouped.first.transferGroupId, grouped.last.transferGroupId);
    });

    test('the arrival may be dated days after the departure', () async {
      // An inter-bank transfer in Egypt clears over a weekend, so the two
      // messages are regularly days apart - which is why the batch's query
      // window is widened by the linker's own [transferMatchWindow] rather
      // than being the batch's span. Without the widening the arrival's own
      // row would still be found (it is in this batch), but the ledger rows
      // around it would not, and a contested pair could go unnoticed.
      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(
          amount: '5000.00',
          at: sentAt.add(transferMatchWindow - const Duration(hours: 1)),
        ),
      ]);

      expect(rowOn('acc-cib').transferGroupId, isNotNull);
      expect(rowOn('acc-qnb').transferGroupId, rowOn('acc-cib').transferGroupId);
    });

    test('an account the user has since closed still owns its arrival',
        () async {
      // The accounts handed to the linker come from `getAll`, not `getActive`,
      // and this is why. An account switched off after the money arrived in it
      // is still the user's; passing only the active ones would make the
      // arrival look like a payment to a stranger and leave the pair unlinked
      // - the safe direction, and still wrong.
      accounts = [
        accounts.first,
        account(id: 'acc-closed', name: 'Old QNB', institution: 'QNB')
            .copyWith(isActive: false),
      ];
      final arrival = Transaction(
        id: const TransactionId('tx-on-closed-account'),
        accountId: const AccountId('acc-closed'),
        transactionType: TransactionType.income,
        amount: Money.egpMajor(5000),
        transactionDate: sentAt,
        source: TransactionSource.androidSms,
        confidenceScore: 0.9,
        status: TransactionStatus.confirmed,
        createdAt: sentAt,
        updatedAt: sentAt,
      );
      ledger[arrival.id] = arrival;

      await buildService().processBatch([cibSent(amount: '5000.00')]);

      expect(ledger[arrival.id]!.transferGroupId, isNotNull);
      expect(
        rowOn('acc-cib').transferGroupId,
        ledger[arrival.id]!.transferGroupId,
      );
    });

    test('a row already in the ledger contests a pair inside the batch',
        () async {
      // The other half of the whole-ledger requirement: the view has to reach
      // past the batch. An arrival imported yesterday, equally good, must be
      // able to refuse a pairing between two rows imported today - otherwise
      // the batch is just a bigger version of the per-message mistake, and a
      // window that only covered the rows in hand would link the two fresh
      // ones with nothing to say the older row was not the real other half.
      final yesterday = Transaction(
        id: const TransactionId('tx-yesterday'),
        accountId: const AccountId('acc-qnb'),
        transactionType: TransactionType.income,
        amount: Money.egpMajor(5000),
        transactionDate: sentAt.subtract(const Duration(hours: 20)),
        source: TransactionSource.androidSms,
        confidenceScore: 0.9,
        status: TransactionStatus.confirmed,
        createdAt: sentAt,
        updatedAt: sentAt,
      );
      ledger[yesterday.id] = yesterday;

      await buildService().processBatch([
        cibSent(amount: '5000.00'),
        qnbReceived(amount: '5000.00'),
      ]);

      expect(ledger, hasLength(3));
      expect(groupIds(), everyElement(isNull));
    });
  });
}
