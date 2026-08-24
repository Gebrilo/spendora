import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/message_ingestion/message_source_hash.dart';
import 'package:spendora/application/services/message_ingestion/misparsed_amount_repair.dart';
import 'package:spendora/application/services/parsing/cib/cib_message_parser.dart';
import 'package:spendora/application/services/parsing/message_parser_registry.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/parsed_transaction.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import '../../test_utils/fake_budget_periods.dart';

/// Correcting amounts that were already stored wrong.
///
/// The parser fix stops a USD charge being read as the card's EGP credit limit,
/// but it cannot reach into rows imported before it: no message body is kept, so
/// there is nothing in the database to re-read. This pass reads the inbox again
/// and ties each message back to its stored row through
/// [MessageSourceHash] - which covers the amount, so trying the figures the body
/// prints and looking up each resulting hash identifies the row exactly rather
/// than guessing from merchant and date.
///
/// **What these prove:** that the misparsed row is corrected, that its hash is
/// rewritten so the next scan does not import the message a second time, and
/// that the three kinds of row which must be left alone are left alone.
void main() {
  const accountId = AccountId('acc-cib');
  const envelopeId = EnvelopeId('env-subs');

  final parser = CibMessageParser();

  /// The user's real credit-card wording, with the charge in USD. The limit -
  /// EGP 148,300.00 - is the figure the old parser took as the amount.
  const usdCharge =
      'Your credit card ending with#7956 was charged for USD 60.00 at '
      'CLAUDE.AI on 20/08/26  at 20:40. Card available limit is EGP  148300.00. '
      'For more details, please visit https://cib.eg/mb';

  const egpCharge =
      'Your credit card ending with#7956 was charged for EGP 1338.00 at '
      'Instashop on 20/08/26  at 20:40. Card available limit is EGP  77276.86.';

  RawFinancialMessage message(String body) => RawFinancialMessage(
        body: body,
        sender: 'CIB',
        receivedAt: DateTime(2026, 8, 20, 20, 40),
        source: TransactionSource.androidSms,
      );

  /// What the fixed parser makes of [body] - the answer the repair should reach.
  ParsedTransaction correctReading(String body) {
    final result = parser.parse(message(body));
    return (result as ParseSuccess).transaction;
  }

  /// The row the *old* parser would have written for [body], reading
  /// [importedAs] as the amount.
  ///
  /// Built through [MessageSourceHash] rather than with a hardcoded digest, so
  /// this stands in for a real historical row however the hash is composed - and
  /// so a change to the hash rule breaks this loudly instead of quietly making
  /// the repair find nothing.
  Transaction staleRow(
    String body, {
    required Money importedAs,
    Money? nowHolding,
    EnvelopeId? envelope,
    AccountId? transferTo,
  }) {
    final date = correctReading(body).transactionDate;
    return Transaction(
      id: const TransactionId('tx-stale'),
      accountId: accountId,
      envelopeId: envelope,
      transferToAccountId: transferTo,
      transactionType: TransactionType.purchase,
      amount: nowHolding ?? importedAs,
      merchantRaw: 'CLAUDE',
      transactionDate: date,
      source: TransactionSource.androidSms,
      status: TransactionStatus.confirmed,
      sourceReferenceHash: MessageSourceHash.of(
        bankId: parser.bankId,
        message: message(body),
        amount: importedAs,
        transactionDate: date,
      ),
      createdAt: date,
      updatedAt: date,
    );
  }

  ({
    MisparsedAmountRepair repair,
    _FakeTransactions rows,
    _FakeAccounts accounts,
  }) subject(
    List<Transaction> stored,
  ) {
    final rows = _FakeTransactions(stored);
    final accounts = _FakeAccounts([
      Account(
        id: accountId,
        name: 'CIB Credit',
        type: AccountType.creditCard,
        accountClass: AccountClass.liability,
        currentBalance: Money.egpMajor(-148300),
        openingBalance: Money.zeroEgp,
        currency: Currency.egp,
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      ),
    ]);

    return (
      repair: MisparsedAmountRepair(
        parserRegistry: MessageParserRegistry(),
        transactionRepository: rows,
        accountRepository: accounts,
        envelopeSpendSync: EnvelopeSpendSync(
          periodRepository: FakeBudgetPeriods.openEnded(),
          envelopeRepository: _UnusedEnvelopes(),
          transactionRepository: rows,
          accountRepository: accounts,
        ),
      ),
      rows: rows,
      accounts: accounts,
    );
  }

  test('corrects a USD charge stored as the card limit in EGP', () async {
    final stale = staleRow(usdCharge, importedAs: Money.egpMajor(148300));
    final s = subject([stale]);

    final result = await s.repair.repairMessages([message(usdCharge)]);

    expect(result.repaired, 1);

    final fixed = s.rows.byId(stale.id);
    expect(fixed.amount, Money.fromMajor(60, Currency.usd));
    expect(fixed.amount.format(), r'$ 60.00');
  });

  test('rewrites the hash, so a later scan does not import it again', () async {
    final stale = staleRow(usdCharge, importedAs: Money.egpMajor(148300));
    final s = subject([stale]);

    await s.repair.repairMessages([message(usdCharge)]);

    // The duplicate check is `findByHash(parsed.sourceHash)`, so this is exactly
    // the question the next scan asks. Before the rewrite it answered null and
    // the correct row was added beside the wrong one.
    final hash = correctReading(usdCharge).sourceHash;
    expect(await s.rows.findByHash(hash), isNotNull);
  });

  test('brings the account balance back in line afterwards', () async {
    final stale = staleRow(usdCharge, importedAs: Money.egpMajor(148300));
    final s = subject([stale]);

    await s.repair.repairMessages([message(usdCharge)]);

    // The USD charge is excluded from an EGP account's balance - there is no
    // exchange rate to convert it with - so the balance falls back to the
    // opening figure. What matters is that it no longer carries a phantom
    // E£ 148,300.00 of spending.
    expect(s.accounts.written[accountId], Money.zeroEgp);
  });

  test('leaves a row the user has already corrected by hand', () async {
    // Imported as the limit, since edited to the EGP the statement charged.
    final stale = staleRow(
      usdCharge,
      importedAs: Money.egpMajor(148300),
      nowHolding: Money.egpMajor(2910),
    );
    final s = subject([stale]);

    final result = await s.repair.repairMessages([message(usdCharge)]);

    expect(result.repaired, 0);
    expect(result.editedByHand, 1);
    expect(s.rows.byId(stale.id).amount, Money.egpMajor(2910));
  });

  test('leaves an EGP charge that was always read correctly', () async {
    final correct = correctReading(egpCharge);
    final row = staleRow(egpCharge, importedAs: correct.amount);
    final s = subject([row]);

    final result = await s.repair.repairMessages([message(egpCharge)]);

    expect(result.repaired, 0);
    expect(result.alreadyCorrect, 1);
    expect(s.rows.byId(row.id).amount, Money.egpMajor(1338));
  });

  test('reports a message that was never imported, and changes nothing',
      () async {
    final s = subject(const []);

    final result = await s.repair.repairMessages([message(usdCharge)]);

    expect(result.repaired, 0);
    expect(result.unimported, 1);
    expect(s.rows.updates, isEmpty);
  });

  test('syncs both accounts when the repaired row moved money between two',
      () async {
    const otherId = AccountId('acc-cash');
    final stale = staleRow(
      usdCharge,
      importedAs: Money.egpMajor(148300),
      transferTo: otherId,
    );
    final rows = _FakeTransactions([stale]);
    final accounts = _FakeAccounts([
      _egpAccount(accountId, opening: 0),
      _egpAccount(otherId, opening: 0, current: 148300),
    ]);
    final repair = MisparsedAmountRepair(
      parserRegistry: MessageParserRegistry(),
      transactionRepository: rows,
      accountRepository: accounts,
      envelopeSpendSync: EnvelopeSpendSync(
        periodRepository: FakeBudgetPeriods.openEnded(),
        envelopeRepository: _UnusedEnvelopes(),
        transactionRepository: rows,
        accountRepository: accounts,
      ),
    );

    await repair.repairMessages([message(usdCharge)]);

    // A single row moves two balances, so syncing only the account it belongs
    // to would leave the receiving one still holding the phantom figure.
    expect(accounts.written[otherId], Money.zeroEgp);
  });

  test('syncs the envelope of a row it repaired', () async {
    final stale = staleRow(
      usdCharge,
      importedAs: Money.egpMajor(148300),
      envelope: envelopeId,
    );
    final envelopes = _RecordingEnvelopes(Envelope(
      id: envelopeId,
      name: 'Subscriptions',
      icon: 'shopping_cart',
      kind: EnvelopeKind.spending,
      budgetPeriodId: const BudgetPeriodId('period-1'),
      allocatedAmount: Money.egpMajor(500),
      spentAmount: Money.egpMajor(148300),
      rolloverMode: RolloverMode.positiveOnly,
      rolloverAmount: Money.zeroEgp,
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 1),
    ));
    final rows = _FakeTransactions([stale]);
    final repair = MisparsedAmountRepair(
      parserRegistry: MessageParserRegistry(),
      transactionRepository: rows,
      accountRepository: _FakeAccounts(const []),
      envelopeSpendSync: EnvelopeSpendSync(
        periodRepository: FakeBudgetPeriods.openEnded(),
        envelopeRepository: envelopes,
        transactionRepository: rows,
        // No account on record states an opening date, so the repaired row
        // still reaches the envelope's spend.
        accountRepository: _FakeAccounts(const []),
      ),
    );

    await repair.repairMessages([message(usdCharge)]);

    // Not just "was called": the spend it recomputes must no longer include the
    // phantom E£ 148,300.00, which is the figure that was blowing the budget.
    // Zero, because the repaired charge is USD and an EGP envelope counts only
    // what is already in its own currency.
    expect(envelopes.writes.single.id, envelopeId);
    expect(envelopes.writes.single.spent, Money.zeroEgp);
  });
}

Account _egpAccount(AccountId id, {required double opening, double? current}) {
  return Account(
    id: id,
    name: id.value,
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.egpMajor(current ?? opening),
    openingBalance: Money.egpMajor(opening),
    currency: Currency.egp,
    createdAt: DateTime(2026, 8, 1),
    updatedAt: DateTime(2026, 8, 1),
  );
}

class _FakeTransactions implements TransactionRepository {
  _FakeTransactions(List<Transaction> rows) : _rows = [...rows];

  final List<Transaction> _rows;

  /// Every row handed to [update], in order.
  final List<Transaction> updates = [];

  Transaction byId(TransactionId id) => _rows.firstWhere((r) => r.id == id);

  @override
  Future<Transaction?> findByHash(String hash) async {
    for (final row in _rows) {
      if (row.sourceReferenceHash == hash) return row;
    }
    return null;
  }

  @override
  Future<Transaction> update(Transaction transaction) async {
    updates.add(transaction);
    final index = _rows.indexWhere((r) => r.id == transaction.id);
    _rows[index] = transaction;
    return transaction;
  }

  @override
  Future<List<Transaction>> getAffectingAccount(AccountId id) async =>
      _rows.where((r) => r.accountId == id).toList();

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId id) async =>
      _rows.where((r) => r.envelopeId == id).toList();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _FakeAccounts implements AccountRepository {
  _FakeAccounts(List<Account> accounts) : _accounts = [...accounts];

  final List<Account> _accounts;

  @override
  Future<List<Account>> getAll() async => List<Account>.of(_accounts);

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in _accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<void> updateBalance(AccountId id, Money balance) async {
    final index = _accounts.indexWhere((a) => a.id == id);
    if (index < 0) return;
    _accounts[index] = _accounts[index].copyWith(currentBalance: balance);
    _written[id] = balance;
  }

  final Map<AccountId, Money> _written = {};

  Map<AccountId, Money> get written => _written;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _RecordingEnvelopes implements EnvelopeRepository {
  _RecordingEnvelopes(this._envelope);

  Envelope _envelope;

  /// The spend written for each envelope, in order.
  final List<({EnvelopeId id, Money spent})> writes = [];

  @override
  Future<void> updateSpentAmount(EnvelopeId id, Money amount) async {
    writes.add((id: id, spent: amount));
    _envelope = _envelope.copyWith(spentAmount: amount);
  }

  @override
  Future<Envelope?> getById(EnvelopeId id) async => _envelope;

  @override
  Future<int> getAlertLevel(EnvelopeId id) async => 0;

  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _UnusedEnvelopes implements EnvelopeRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
