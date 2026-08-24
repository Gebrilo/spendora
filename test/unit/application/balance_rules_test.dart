import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/application/services/budget/net_position.dart';
import 'package:spendora/application/services/budget/unallocated_money.dart';
import 'package:spendora/application/services/insights/insights_service.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/card.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/card_kind.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// The ledger rules: for each kind of event the app records, which of the five
/// figures move, by how much, and - the part that keeps being got wrong - which
/// ones stay exactly where they were.
///
/// The five columns are the ones a user can see: the account's own balance, the
/// outstanding debt and available credit projected off a liability's balance,
/// and the income and expense totals on Insights. One test per event, asserting
/// all five, so that a change which moves the right figure by the right amount
/// and *also* nudges a figure that should not have moved fails here rather than
/// on somebody's dashboard.
///
/// **What these tests prove:** that a withdrawal moves money without spending
/// it; that a card payment reduces debt without becoming an expense; that a
/// refund on credit lands on the card rather than on the cash pool; that an
/// overpaid card owes nothing rather than owing a negative; that several cards
/// on one account share one balance while several accounts at one bank do not;
/// and that deleting or editing a transaction re-derives the balance instead of
/// applying the change twice.
///
/// **What they also prove, and are mostly here for:** that the plausible wrong
/// implementation fails. Five substitutions pass a naive reading of the rules
/// and are pinned against by name below:
///
/// * filtering on `type == creditCard` instead of `accountClass == liability`,
///   which an *overdraft* - a `bank`-typed account classed `liability` -
///   discriminates;
/// * filtering on the sign of a balance instead of its class, which an overpaid
///   card discriminates;
/// * counting a card payment as spending;
/// * applying an edited transaction's new amount on top of a balance that
///   already includes its old one;
/// * anchoring a card's balance on a figure a bank message called a "balance",
///   which is asset-signed and erases the whole debt - the rules table had no
///   row for "the bank quotes a balance on a card" at all, and neither did any
///   test.
///
/// The fixtures below are built so that each of those discriminating cases is
/// *constructible*: [_account] takes type and class as independent knobs and
/// derives neither from the other, and balances are reached by running
/// transactions through the real derivation rather than being set by hand.
///
/// **What they do not prove:** that the SQL behind `getAffectingAccount`
/// returns these rows (`transaction_repository_sql_test.dart` pins its text),
/// nor anything about how a message becomes a transaction.
const _cibCurrent = AccountId('cib-current');
const _cibSavings = AccountId('cib-savings');
const _cibCard = AccountId('cib-card');
const _cibOverdraft = AccountId('cib-overdraft');
const _qnbCurrent = AccountId('qnb-current');
const _qnbCard = AccountId('qnb-card');
const _qnbTravelCard = AccountId('qnb-travel-card');
const _cashId = AccountId('cash');

final _openedAt = DateTime(2026, 7, 1);

DateTime _day(int n) => DateTime(2026, 8, 1).add(Duration(days: n));

/// An account with every axis left independently settable.
///
/// [type] and [accountClass] in particular: neither is derived from the other,
/// and that is deliberate. A helper that inferred the class from the type - or
/// the type from the class - would make the overdraft below unconstructible,
/// and an implementation that filtered on `type == creditCard` would then sail
/// through every test in this file.
///
/// [openingMinor] is where the account started, not where it ends up. Every
/// balance asserted below is derived from transactions by [_balance]; nothing
/// here hands one over ready-made.
Account _account(
  AccountId id, {
  AccountType type = AccountType.bank,
  AccountClass accountClass = AccountClass.asset,
  String? institution,
  int openingMinor = 0,
  int? limitMinor,
  Currency currency = Currency.egp,
}) {
  return Account(
    id: id,
    name: id.value,
    type: type,
    institution: institution,
    currentBalance: Money.fromMinor(openingMinor, currency),
    accountClass: accountClass,
    creditLimit:
        limitMinor == null ? null : Money.fromMinor(limitMinor, currency),
    openingBalance: Money.fromMinor(openingMinor, currency),
    currency: currency,
    createdAt: _openedAt,
    updatedAt: _openedAt,
  );
}

/// A credit card: a liability account with a limit, at a named bank.
Account _creditCard(
  AccountId id, {
  required String institution,
  int? limitMinor,
  int openingMinor = 0,
}) {
  return _account(
    id,
    type: AccountType.creditCard,
    accountClass: AccountClass.liability,
    institution: institution,
    openingMinor: openingMinor,
    limitMinor: limitMinor,
  );
}

var _sequence = 0;

Transaction _tx({
  required TransactionType type,
  required int amountMinor,
  required AccountId on,
  AccountId? to,
  DateTime? date,
  TransactionStatus status = TransactionStatus.confirmed,
  Currency currency = Currency.egp,
  int? reportedBalanceMinor,
}) {
  final when = date ?? _day(_sequence);
  return Transaction(
    id: TransactionId('tx-${_sequence++}'),
    accountId: on,
    transactionType: type,
    amount: Money.fromMinor(amountMinor, currency),
    transactionDate: when,
    source: TransactionSource.manual,
    status: status,
    transferToAccountId: to,
    // The figure the bank stated in the message this row came from, when it
    // stated one. Settable independently of everything else, because the row
    // that discriminates the anchor rule is an ordinary purchase that happens
    // to carry a quote.
    reportedBalance: reportedBalanceMinor == null
        ? null
        : Money.fromMinor(reportedBalanceMinor, currency),
    createdAt: when,
    updatedAt: when,
  );
}

/// The balance [account] holds once [ledger] has been applied.
///
/// Filters the ledger the way `TransactionRepository.getAffectingAccount` does -
/// rows on the account, plus rows naming it as a transfer destination - so a
/// test writes one ledger and reads every account off it.
Money _balance(Account account, List<Transaction> ledger) {
  return deriveAccountBalance(
    account: account,
    transactions: ledger
        .where((tx) =>
            tx.accountId == account.id || tx.transferToAccountId == account.id)
        .toList(),
  );
}

/// [account] as it stands after [ledger], so `outstandingBalance` and
/// `availableCredit` are read off the real projections rather than restated.
Account _settled(Account account, List<Transaction> ledger) {
  return account.copyWith(currentBalance: _balance(account, ledger));
}

/// Insights' income and expense totals over [ledger].
Future<SpendingSummary> _summary(List<Transaction> ledger) {
  return InsightsService(
    transactionRepository: _LedgerTransactions(ledger),
    envelopeRepository: _UnusedEnvelopes(),
    // No account states an opening date, so every row in the ledger counts -
    // which is what these totals were written against.
    accountRepository: _FakeAccounts(const []),
  ).getSpendingSummary(
    startDate: DateTime(2026, 1, 1),
    endDate: DateTime(2027, 1, 1),
  );
}

/// Asserts that nothing was earned and nothing was spent - the row of the rules
/// table that reads "-  |  -", and the one a wrong implementation is likeliest
/// to break, because moving money between two places looks like spending it
/// from one of them.
Future<void> _expectNoIncomeOrSpending(List<Transaction> ledger) async {
  final summary = await _summary(ledger);
  expect(summary.totalIncome, Money.zeroEgp,
      reason: 'money that only moved between accounts is not income');
  expect(summary.totalExpenses, Money.zeroEgp,
      reason: 'money that only moved between accounts is not spending');
}

void main() {
  group('the rules table', () {
    test('a cash withdrawal moves money without spending it', () async {
      final bank = _account(_cibCurrent,
          institution: 'CIB', openingMinor: 1000000); // E£10,000
      final cash = _account(_cashId, type: AccountType.cash);
      final ledger = [
        _tx(
          type: TransactionType.atmWithdrawal,
          amountMinor: 50000, // E£500
          on: _cibCurrent,
          to: _cashId,
        ),
      ];

      expect(_balance(bank, ledger), Money.egp(950000));
      expect(_balance(cash, ledger), Money.egp(50000));
      // The pair is the point: the user has exactly as much as before, in a
      // different pocket.
      expect(
        _balance(bank, ledger) + _balance(cash, ledger),
        Money.egp(1000000),
        reason: 'a withdrawal is a move, so the two sides must still total the '
            'opening balance',
      );
      // Neither side is a liability, so neither projects a debt.
      expect(_settled(bank, ledger).outstandingBalance, isNull);
      expect(_settled(cash, ledger).outstandingBalance, isNull);
      await _expectNoIncomeOrSpending(ledger);
    });

    test('income raises the account and the income total, and nothing else',
        () async {
      final bank =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final ledger = [
        _tx(
          type: TransactionType.income,
          amountMinor: 200000, // E£2,000
          on: _cibCurrent,
        ),
      ];

      expect(_balance(bank, ledger), Money.egp(1200000));
      expect(_settled(bank, ledger).outstandingBalance, isNull);
      expect(_settled(bank, ledger).availableCredit, isNull);

      final summary = await _summary(ledger);
      expect(summary.totalIncome, Money.egp(200000));
      expect(summary.totalExpenses, Money.zeroEgp,
          reason: 'a salary is not negative spending');
    });

    test('a refund on a debit account raises the balance and reduces spending',
        () async {
      final bank =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final ledger = [
        _tx(type: TransactionType.refund, amountMinor: 30000, on: _cibCurrent),
      ];

      expect(_balance(bank, ledger), Money.egp(1030000));
      // An asset account projects neither figure, whatever its balance does.
      expect(_settled(bank, ledger).outstandingBalance, isNull);
      expect(_settled(bank, ledger).availableCredit, isNull);

      final summary = await _summary(ledger);
      expect(summary.totalIncome, Money.zeroEgp,
          reason: 'getting your own money back is not earning it');
      expect(summary.totalExpenses, Money.egp(-30000),
          reason: 'a refund reduces what was spent');
    });

    test('a refund on a credit card pays down the card, not the cash pool',
        () async {
      final card = _creditCard(_qnbCard,
          institution: 'QNB', limitMinor: 5000000); // E£50,000 limit
      final purchase = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000, // E£1,000 on credit
        on: _qnbCard,
      );
      final refund =
          _tx(type: TransactionType.refund, amountMinor: 40000, on: _qnbCard);

      final beforeRefund = _settled(card, [purchase]);
      expect(beforeRefund.currentBalance, Money.egp(-100000));
      expect(beforeRefund.outstandingBalance, Money.egp(100000));
      expect(beforeRefund.availableCredit, Money.egp(4900000));

      final afterRefund = _settled(card, [purchase, refund]);
      expect(afterRefund.currentBalance, Money.egp(-60000),
          reason: 'balance rises by the refund');
      expect(afterRefund.outstandingBalance, Money.egp(60000),
          reason: 'outstanding falls by the refund');
      expect(afterRefund.availableCredit, Money.egp(4940000),
          reason: 'available credit rises by the refund');

      final summary = await _summary([purchase, refund]);
      expect(summary.totalIncome, Money.zeroEgp);
      expect(summary.totalExpenses, Money.egp(60000),
          reason: 'E£1,000 spent less E£400 refunded');
    });

    test('a same-bank transfer moves money between two accounts at one bank',
        () async {
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final savings = _account(_cibSavings,
          type: AccountType.savings, institution: 'CIB', openingMinor: 500000);
      expect(current.institution, savings.institution,
          reason: 'the fixture is only interesting if it is one bank');

      final ledger = [
        _tx(
          type: TransactionType.transfer,
          amountMinor: 200000,
          on: _cibCurrent,
          to: _cibSavings,
        ),
      ];

      expect(_balance(current, ledger), Money.egp(800000));
      expect(_balance(savings, ledger), Money.egp(700000));
      await _expectNoIncomeOrSpending(ledger);
    });

    test('a cross-bank transfer does the same, the bank names notwithstanding',
        () async {
      final cib =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final qnb =
          _account(_qnbCurrent, institution: 'QNB', openingMinor: 500000);
      expect(cib.institution, isNot(qnb.institution));

      final ledger = [
        _tx(
          type: TransactionType.transfer,
          amountMinor: 200000,
          on: _cibCurrent,
          to: _qnbCurrent,
        ),
      ];

      // Deliberately the same figures as the same-bank case above: which bank
      // an account belongs to changes nothing about where the money goes.
      expect(_balance(cib, ledger), Money.egp(800000));
      expect(_balance(qnb, ledger), Money.egp(700000));
      await _expectNoIncomeOrSpending(ledger);
    });

    test('paying a card at another bank clears debt and is not spending',
        () async {
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final card =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);

      final purchase = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000,
        on: _qnbCard,
      );
      final payment = _tx(
        type: TransactionType.transfer,
        amountMinor: 100000,
        on: _cibCurrent,
        to: _qnbCard,
      );
      final ledger = [purchase, payment];

      expect(_balance(current, ledger), Money.egp(900000),
          reason: 'the money really does leave the current account');

      final paidOff = _settled(card, ledger);
      expect(paidOff.currentBalance, Money.zeroEgp);
      expect(paidOff.outstandingBalance, Money.zeroEgp);
      expect(paidOff.availableCredit, Money.egp(5000000),
          reason: 'the whole limit is available again');

      // The load-bearing assertion. The E£1,000 was spent once, when it went on
      // the card; settling the bill is not a second E£1,000 of spending.
      final withPayment = await _summary(ledger);
      final withoutPayment = await _summary([purchase]);
      expect(withPayment.totalExpenses, Money.egp(100000));
      expect(withPayment.totalExpenses, withoutPayment.totalExpenses,
          reason: 'a card payment must not move the spending total at all');
      expect(withPayment.totalIncome, Money.zeroEgp);
    });

    test('a partial card payment leaves the rest outstanding', () async {
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final card =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);

      final purchase = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000,
        on: _qnbCard,
      );
      final payment = _tx(
        type: TransactionType.transfer,
        amountMinor: 40000, // E£400 of the E£1,000
        on: _cibCurrent,
        to: _qnbCard,
      );
      final ledger = [purchase, payment];

      expect(_balance(current, ledger), Money.egp(960000));

      final partly = _settled(card, ledger);
      expect(partly.currentBalance, Money.egp(-60000));
      expect(partly.outstandingBalance, Money.egp(60000),
          reason: 'E£600 still owed');
      expect(partly.availableCredit, Money.egp(4940000),
          reason: 'headroom returns only by what was actually paid');

      final summary = await _summary(ledger);
      expect(summary.totalExpenses, Money.egp(100000),
          reason: 'still the one purchase');
      expect(summary.totalIncome, Money.zeroEgp);
    });

    test(
        'overpaying a card owes zero, not a negative, and cannot exceed the '
        'limit', () async {
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final card =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);

      final purchase = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000,
        on: _qnbCard,
      );
      final payment = _tx(
        type: TransactionType.transfer,
        amountMinor: 150000, // E£500 more than was owed
        on: _cibCurrent,
        to: _qnbCard,
      );
      final ledger = [purchase, payment];

      expect(_balance(current, ledger), Money.egp(850000),
          reason: 'the whole payment leaves the bank, overpayment included');

      final overpaid = _settled(card, ledger);
      expect(overpaid.currentBalance, Money.egp(50000),
          reason: 'a card in credit holds a positive balance');
      expect(overpaid.currentBalance.isPositive, isTrue);
      // The clamp. Without it this reads -50000 and subtracts from another
      // card's real debt in `deriveNetPosition`.
      expect(overpaid.outstandingBalance, Money.zeroEgp,
          reason: 'an overpaid card owes nothing; it does not owe a negative');
      expect(overpaid.availableCredit, Money.egp(5000000),
          reason: 'available credit is capped at the limit - the bank does not '
              'lend more because you paid it early');
      expect(overpaid.availableCredit, overpaid.creditLimit);

      await _expectNoIncomeOrSpending([payment]);
    });

    test('a manual adjustment moves the balance either way, and neither total',
        () async {
      final card =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);
      final purchase = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000,
        on: _qnbCard,
      );

      // An adjustment is neutral: its signed amount is its amount, so the sign
      // the user typed is the direction the balance moves.
      final downwards = _tx(
        type: TransactionType.adjustment,
        amountMinor: -30000,
        on: _qnbCard,
      );
      final worse = _settled(card, [purchase, downwards]);
      expect(worse.currentBalance, Money.egp(-130000));
      expect(worse.outstandingBalance, Money.egp(130000),
          reason: 'a downward adjustment raises the debt');
      expect(worse.availableCredit, Money.egp(4870000),
          reason: 'and lowers the headroom by the same');

      final upwards = _tx(
        type: TransactionType.adjustment,
        amountMinor: 30000,
        on: _qnbCard,
      );
      final better = _settled(card, [purchase, upwards]);
      expect(better.currentBalance, Money.egp(-70000));
      expect(better.outstandingBalance, Money.egp(70000));
      expect(better.availableCredit, Money.egp(4930000));

      await _expectNoIncomeOrSpending([downwards]);
      await _expectNoIncomeOrSpending([upwards]);
    });

    test('the bank quotes a balance on a card, and no figure moves at all',
        () async {
      // The row this table was missing, and C1 with it. `deriveAccountBalance`
      // starts from an *anchor* - the newest row on the account whose message
      // quoted a balance - and the anchor overrides everything before it. The
      // anchor test never asked what class the account was, so a quote on a
      // card was adopted under the asset sign convention: a card owing
      // E£25,000 (stored -2,500,000) took +450,000 as its balance,
      // `outstandingBalance` clamped the debt to zero, `availableCredit`
      // offered the whole limit back, and `totalCreditDebt` lost the lot.
      //
      // A quoted figure on a card cannot be reinterpreted instead of refused.
      // `CibPatterns.balancePattern` matches "balance" / "bal" / "available
      // balance", and on a card that phrase is at least three different
      // quantities - the outstanding statement balance, the remaining
      // headroom, or a card-shaped wallet's own money - which disagree by the
      // whole size of the debt and are separated by nothing in the text. The
      // card figure that *is* interpretable already arrives by another route:
      // `availableLimitPattern` is deliberately kept apart from
      // `balancePattern` and reaches ingestion as metadata, which
      // `_impliedAccountClass` reads as evidence of a liability - the same
      // method that reads a quoted balance as evidence of an *asset*.
      final card =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);

      final owed = _tx(
        type: TransactionType.purchase,
        amountMinor: 2500000, // E£25,000 already on the card
        on: _qnbCard,
      );
      final quoted = _tx(
        type: TransactionType.purchase,
        amountMinor: 50000, // E£500 more, in a message quoting a "balance"
        on: _qnbCard,
        reportedBalanceMinor: 450000,
      );
      final ledger = [owed, quoted];

      final settled = _settled(card, ledger);
      expect(settled.currentBalance, Money.egp(-2550000),
          reason: 'the quote anchors nothing; the two charges do');
      expect(settled.currentBalance, isNot(Money.egp(450000)));
      expect(settled.outstandingBalance, Money.egp(2550000),
          reason: 'anchoring on the quote clamps the debt to zero');
      expect(settled.availableCredit, Money.egp(2450000),
          reason: 'anchoring on the quote hands back the whole limit');

      // And the totals the dashboard reports off those projections.
      final position = deriveNetPosition(
        activeAccounts: [_settled(current, ledger), settled],
      );
      expect(position!.totalCreditDebt, Money.egp(2550000));
      expect(position.totalAvailableCredit, Money.egp(2450000));
      expect(position.totalCash, Money.egp(1000000),
          reason: 'a quoted balance on a card is not cash under any reading');

      // Insights is untouched either way: a quote is not a movement. The two
      // charges are, and they are the only spending here.
      final summary = await _summary(ledger);
      expect(summary.totalIncome, Money.zeroEgp);
      expect(summary.totalExpenses, Money.egp(2550000));
    });

    test('the same quote on an asset account still anchors, as it always did',
        () async {
      // The control that keeps the rule above a *class* rule rather than a
      // quiet retreat from anchoring. Same figure, same shape of ledger, an
      // asset account: the bank still wins for everything up to the moment it
      // spoke, and the balance is the quote and not the sum.
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final ledger = [
        _tx(
          type: TransactionType.purchase,
          amountMinor: 2500000,
          on: _cibCurrent,
        ),
        _tx(
          type: TransactionType.purchase,
          amountMinor: 50000,
          on: _cibCurrent,
          reportedBalanceMinor: 450000,
        ),
      ];

      expect(_balance(current, ledger), Money.egp(450000));
      expect(_settled(current, ledger).outstandingBalance, isNull,
          reason: 'an asset projects no debt whatever its balance says');
    });
  });

  group('several accounts, several banks, several cards', () {
    test('two banks and their cards coexist without touching each other', () {
      final cibCurrent =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1500000);
      final qnbCurrent =
          _account(_qnbCurrent, institution: 'QNB', openingMinor: 2000000);
      final cibCard =
          _creditCard(_cibCard, institution: 'CIB', limitMinor: 3000000);
      final qnbCard =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);

      final ledger = [
        _tx(type: TransactionType.purchase, amountMinor: 1200000, on: _cibCard),
        _tx(type: TransactionType.purchase, amountMinor: 600000, on: _qnbCard),
      ];

      // Spending on either card leaves both current accounts exactly where
      // they were: nothing left a bank.
      expect(_balance(cibCurrent, ledger), Money.egp(1500000));
      expect(_balance(qnbCurrent, ledger), Money.egp(2000000));

      final settled = [
        _settled(cibCurrent, ledger),
        _settled(qnbCurrent, ledger),
        _settled(cibCard, ledger),
        _settled(qnbCard, ledger),
      ];

      final position = deriveNetPosition(activeAccounts: settled);
      expect(position, isNotNull);
      expect(position!.totalCash, Money.egp(3500000));
      expect(position.totalCreditDebt, Money.egp(1800000));
      expect(position.netPosition, Money.egp(1700000));
      // 1,800,000 left on the CIB card and 4,400,000 on the QNB one.
      expect(position.totalAvailableCredit, Money.egp(6200000));
    });

    test('several debit cards on one account share that one balance', () {
      final current =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      // Two physical cards, one pool of money. `Card` has no balance field at
      // all, which is the model's way of saying so; both name the same account.
      final everyday = Card(
        id: const CardId('card-everyday'),
        accountId: _cibCurrent,
        nickname: 'Everyday',
        last4: '1234',
        kind: CardKind.debit,
        createdAt: _openedAt,
      );
      final backup = Card(
        id: const CardId('card-backup'),
        accountId: _cibCurrent,
        nickname: 'Backup',
        last4: '5678',
        kind: CardKind.debit,
        createdAt: _openedAt,
      );
      expect(everyday.accountId, backup.accountId);
      expect(everyday.id, isNot(backup.id));

      // A purchase on each card. Both are rows against the shared account.
      final ledger = [
        _tx(
          type: TransactionType.purchase,
          amountMinor: 30000,
          on: everyday.accountId,
        ),
        _tx(
          type: TransactionType.purchase,
          amountMinor: 20000,
          on: backup.accountId,
        ),
      ];

      expect(_balance(current, ledger), Money.egp(950000),
          reason: 'both cards spend the same E£10,000');

      // And there is no second pool anywhere: the whole ledger is accounted
      // for by the one account.
      final position = deriveNetPosition(
        activeAccounts: [_settled(current, ledger)],
      );
      expect(position!.totalCash, Money.egp(950000));
      expect(position.totalCreditDebt, Money.zeroEgp);
    });

    test('several credit cards at one bank each carry their own limit', () {
      final main = _creditCard(_qnbCard,
          institution: 'QNB', limitMinor: 5000000); // E£50,000
      final travel = _creditCard(_qnbTravelCard,
          institution: 'QNB', limitMinor: 1000000); // E£10,000
      expect(main.institution, travel.institution);

      final ledger = [
        _tx(type: TransactionType.purchase, amountMinor: 600000, on: _qnbCard),
        _tx(
          type: TransactionType.purchase,
          amountMinor: 900000,
          on: _qnbTravelCard,
        ),
      ];

      final settledMain = _settled(main, ledger);
      final settledTravel = _settled(travel, ledger);

      expect(settledMain.outstandingBalance, Money.egp(600000));
      expect(settledTravel.outstandingBalance, Money.egp(900000),
          reason: 'spending on one card is not debt on the other');
      // Each against its own limit, not a pooled one: the smaller card is
      // nearly full while the larger one is barely touched.
      expect(settledMain.availableCredit, Money.egp(4400000));
      expect(settledTravel.availableCredit, Money.egp(100000));

      final position =
          deriveNetPosition(activeAccounts: [settledMain, settledTravel]);
      expect(position!.totalCreditDebt, Money.egp(1500000));
      expect(position.totalAvailableCredit, Money.egp(4500000));
      expect(position.totalCash, Money.zeroEgp,
          reason: 'cards at a bank are not cash at that bank');
    });
  });

  group('recalculation after the ledger changes', () {
    test('deleting a transaction restores the balance it had before it',
        () async {
      final account =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final first = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000,
        on: _cibCurrent,
        date: _day(1),
      );
      final second = _tx(
        type: TransactionType.purchase,
        amountMinor: 40000,
        on: _cibCurrent,
        date: _day(2),
      );

      final accounts = _FakeAccounts([account]);
      final ledger = _FakeLedger([first]);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: ledger,
      );

      await sync.sync(_cibCurrent);
      expect(accounts.balanceOf(_cibCurrent), Money.egp(900000));

      ledger.rows.add(second);
      await sync.sync(_cibCurrent);
      expect(accounts.balanceOf(_cibCurrent), Money.egp(860000));

      ledger.rows.remove(second);
      await sync.sync(_cibCurrent);
      // Back to where it was before `second` existed. Subtracting the deleted
      // amount a second time would read 820,000; leaving the stored figure
      // alone would read 860,000.
      expect(accounts.balanceOf(_cibCurrent), Money.egp(900000),
          reason: 'a deletion must be undone by re-deriving, not by another '
              'subtraction');
      expect(accounts.writes, [
        (_cibCurrent.value, 900000),
        (_cibCurrent.value, 860000),
        (_cibCurrent.value, 900000),
      ]);
    });

    test(
        'editing an amount moves the balance by the delta, not by the new '
        'amount', () async {
      final account =
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000);
      final original = _tx(
        type: TransactionType.purchase,
        amountMinor: 100000, // E£1,000
        on: _cibCurrent,
        date: _day(1),
      );

      final accounts = _FakeAccounts([account]);
      final ledger = _FakeLedger([original]);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: ledger,
      );

      await sync.sync(_cibCurrent);
      expect(accounts.balanceOf(_cibCurrent), Money.egp(900000));

      // The user corrects E£1,000 to E£1,500. The stored balance already has
      // the E£1,000 in it, so the balance must move by E£500 - not by E£1,500.
      ledger.rows[0] = original.copyWith(amount: Money.egp(150000));
      await sync.sync(_cibCurrent);

      expect(accounts.balanceOf(_cibCurrent), Money.egp(850000),
          reason: 'applying the new amount on top of the stored balance would '
              'read 750,000 - the old amount charged twice');
    });
  });

  group('the class decides, not the type and not the sign', () {
    // An overdraft: a `bank`-typed account the user has filed as a liability
    // because they are tracking what they owe on it. It is a supported state -
    // `Account.copyWith` goes out of its way to preserve a class somebody set
    // deliberately - and it is the fixture that tells `accountClass ==
    // liability` apart from `type == creditCard`.
    final overdraftLedger = [
      _tx(
        type: TransactionType.purchase,
        amountMinor: 500000,
        on: _cibOverdraft,
      ),
    ];

    Account overdrawn() => _settled(
          _account(
            _cibOverdraft,
            type: AccountType.bank,
            accountClass: AccountClass.liability,
            institution: 'CIB',
          ),
          overdraftLedger,
        );

    Account healthyCurrent() => _settled(
          _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000),
          overdraftLedger,
        );

    test('an overdrawn bank account is debt, not negative cash', () {
      final overdraft = overdrawn();
      expect(overdraft.type, AccountType.bank,
          reason: 'the fixture only discriminates if it is not a credit card');
      expect(overdraft.accountClass, AccountClass.liability);
      expect(overdraft.currentBalance, Money.egp(-500000));
      expect(overdraft.outstandingBalance, Money.egp(500000));

      final position =
          deriveNetPosition(activeAccounts: [healthyCurrent(), overdraft]);

      expect(position!.totalCash, Money.egp(1000000),
          reason: 'a filter on type would fold the overdraft into cash and '
              'report 500,000');
      expect(position.totalCreditDebt, Money.egp(500000));
      expect(position.netPosition, Money.egp(500000));
      expect(position.totalAvailableCredit, Money.zeroEgp,
          reason: 'no limit is on record for an overdraft, so it contributes '
              'no headroom');
    });

    test('an overdraft is not money to budget with', () {
      final pool = deriveUnallocatedMoney(
        activeAccounts: [healthyCurrent(), overdrawn()],
        periodEnvelopes: const <Envelope>[],
      );

      expect(pool, Money.egp(1000000),
          reason: 'a filter written as `type != creditCard` admits the '
              'overdraft and reports 500,000 to budget');
    });

    test('an overpaid card is credit with the bank, not cash in hand', () {
      // The mirror substitution: filtering on the sign of the balance instead
      // of the class. This card holds a *positive* balance and would sum as
      // neatly as a current account.
      final card =
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000);
      final ledger = [
        _tx(type: TransactionType.purchase, amountMinor: 100000, on: _qnbCard),
        _tx(
          type: TransactionType.transfer,
          amountMinor: 150000,
          on: _cibCurrent,
          to: _qnbCard,
        ),
      ];
      final current = _settled(
        _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000),
        ledger,
      );
      final overpaid = _settled(card, ledger);
      expect(overpaid.currentBalance.isPositive, isTrue,
          reason: 'the fixture only discriminates if the balance is positive');

      final position = deriveNetPosition(activeAccounts: [current, overpaid]);
      expect(position!.totalCash, Money.egp(850000),
          reason: 'the 50,000 sitting on the card is not cash; a sign-based '
              'filter would report 900,000');
      expect(position.totalCreditDebt, Money.zeroEgp);
      expect(position.netPosition, Money.egp(850000));

      // And the same rule on the pool the cycle sweep pays out of.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [current, overpaid],
          periodEnvelopes: const <Envelope>[],
        ),
        Money.egp(850000),
      );
    });
  });

  group('the over-limit card', () {
    // F1, closed: `availableCredit` now floors at zero, per account.
    //
    // It used to be `limit - outstanding` with no floor, so a card carrying
    // more than its limit reported a *negative* amount available, and
    // `deriveNetPosition` summed that straight into `totalAvailableCredit`. A
    // user cannot act on "available credit: -E£10,000", and one over-limit card
    // could eat a different card's genuine room or drag the total below zero
    // outright - the same shape of bug `outstandingBalance` was already clamped
    // to prevent, left standing on the other projection.
    //
    // The clamp is on the account and not on the sum, which is what makes the
    // second test below possible: a per-card floor is the only version that
    // stops one card's overage reaching another card's figure.
    //
    // The cost is real and is pinned by the last test: how far over the limit
    // the card is appears in no figure `deriveNetPosition` returns. It is
    // recovered as `outstandingBalance > creditLimit`, which is what
    // `home_screen.dart` renders as its own labelled figure next to the limit.
    final overLimitLedger = [
      _tx(type: TransactionType.purchase, amountMinor: 6000000, on: _qnbCard),
    ];

    Account overLimit() => _settled(
          _creditCard(_qnbCard, institution: 'QNB', limitMinor: 5000000),
          overLimitLedger,
        );

    test('a card carrying more than its limit reports no headroom, not '
        'negative headroom', () {
      final card = overLimit();
      expect(card.outstandingBalance, Money.egp(6000000));
      expect(card.availableCredit, Money.zeroEgp,
          reason: 'limit - outstanding, floored at zero');
      expect(card.availableCredit!.isNegative, isFalse);
    });

    test('an over-limit card cannot reduce another card\'s headroom', () {
      final roomy =
          _creditCard(_cibCard, institution: 'CIB', limitMinor: 3000000);
      final position = deriveNetPosition(activeAccounts: [
        _settled(roomy, overLimitLedger),
        overLimit(),
      ]);

      // The bug this whole change exists to fix. The CIB card has 3,000,000
      // genuinely available and nothing the QNB card does can spend it: the
      // 1,000,000 QNB is over by stays on QNB. Unclamped this read 2,000,000,
      // which is wrong about a card that is perfectly fine.
      expect(position!.totalAvailableCredit, Money.egp(3000000),
          reason: 'the over-limit card contributes zero, never a negative');
      // The debt total never had this problem: `outstandingBalance` was already
      // clamped, and the whole 60,000 is owed.
      expect(position.totalCreditDebt, Money.egp(6000000));
    });

    test('one over-limit card cannot drag the headroom total below zero', () {
      final position = deriveNetPosition(activeAccounts: [
        _account(_cibCurrent, institution: 'CIB', openingMinor: 1000000),
        overLimit(),
      ]);

      expect(position!.totalAvailableCredit, Money.zeroEgp,
          reason: 'nothing left to borrow is zero, not minus ten thousand');
      // Cash, debt and net are untouched by the clamp: the overage is still
      // fully counted where it belongs, as debt.
      expect(position.totalCash, Money.egp(1000000));
      expect(position.totalCreditDebt, Money.egp(6000000));
      expect(position.netPosition, Money.egp(-5000000));
    });

    test('the overage survives only as outstanding against the limit', () {
      // What the clamp discards, and where a caller gets it back. Both cards
      // report zero headroom; only this comparison tells "exactly at the
      // limit" apart from "10,000 past it", and it is what the credit panel
      // renders as "Over limit by".
      final over = overLimit();
      // Same card, same 60,000 spent, a limit that exactly covers it.
      final exactly = _settled(
        _creditCard(_qnbCard, institution: 'QNB', limitMinor: 6000000),
        overLimitLedger,
      );

      expect(over.availableCredit, Money.zeroEgp);
      expect(exactly.availableCredit, Money.zeroEgp);

      expect(over.outstandingBalance! > over.creditLimit!, isTrue);
      expect(over.outstandingBalance! - over.creditLimit!, Money.egp(1000000));
      expect(exactly.outstandingBalance! > exactly.creditLimit!, isFalse);
    });
  });

  group('one rule for what counts as cash', () {
    // I1, and finding R3 before it. Three places decide which accounts make up
    // the money the user is told they have, and they disagreed in wording:
    // `unallocated_money.dart` asked `== AccountClass.asset`, while
    // `net_position.dart` and the cash pager in `home_screen.dart` asked
    // `!isLiability`.
    //
    // The two agree on every value `AccountClass` has today and part company
    // on the next one. `!isLiability` *admits* an unclassified third class into
    // a cash total that the cycle sweep pays real money out of; `== asset`
    // excludes it until somebody decides where it belongs. R3 adjudicated that
    // once already, and `net_position.dart`'s own doc block has said
    // `totalCash = sum of currentBalance where class = asset` throughout - so
    // the file producing the user-facing "money you have" figure carried the
    // exact doc/code disagreement R3 was written about.
    //
    // Pinned at the source level, and it has to be. `AccountClass` is a Dart
    // enum with exactly two constants, so the discriminating account - one of
    // a third class - is *unconstructible*, and no behavioural test can tell
    // the two spellings apart. Reading the rule out of the files is the only
    // assertion available; a behavioural one here would be theatre.
    const sites = <String, String>{
      'lib/application/services/budget/unallocated_money.dart':
          'account.accountClass == AccountClass.asset',
      'lib/application/services/budget/net_position.dart':
          'account.accountClass == AccountClass.asset',
      'lib/presentation/screens/home/home_screen.dart':
          'account.accountClass == AccountClass.asset',
    };

    for (final entry in sites.entries) {
      test('${entry.key.split('/').last} states it positively', () {
        final source =
            File(entry.key).readAsStringSync().replaceAll('\r\n', '\n');

        expect(source, contains(entry.value),
            reason: '${entry.key} decides what counts as cash and must say so '
                'as `== AccountClass.asset`.');
        expect(
          source,
          isNot(contains('!account.accountClass.isLiability')),
          reason: '`!isLiability` admits a future third class into a cash '
              'total by default. State the rule positively - see R3, and the '
              'doc block in net_position.dart.',
        );
      });
    }

    test('and the enum still has exactly the two classes this assumes', () {
      // What makes the source-level tests above necessary rather than lazy. If
      // this ever fails, a third class exists, the discriminating account is
      // constructible, and these should become real behavioural tests
      // asserting that an account of that class joins no cash total.
      expect(AccountClass.values, [AccountClass.asset, AccountClass.liability]);
    });
  });
}

/// Stand-in for the accounts table.
class _FakeAccounts implements AccountRepository {
  _FakeAccounts(this.accounts);

  List<Account> accounts;

  /// Every (id, balance) pair written, in order - so a test can assert that a
  /// recalculation wrote what it should and nothing else.
  final List<(String, int)> writes = <(String, int)>[];

  Money balanceOf(AccountId id) =>
      accounts.firstWhere((account) => account.id == id).currentBalance;

  @override
  Future<List<Account>> getAll() async => List<Account>.of(accounts);

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    writes.add((id.value, newBalance.minorUnits));
    accounts = [
      for (final account in accounts)
        if (account.id == id)
          account.copyWith(currentBalance: newBalance)
        else
          account,
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

/// Stand-in for the transactions table, applying the same filter the real SQL
/// does: rows on the account, plus rows naming it as a transfer destination.
class _FakeLedger implements TransactionRepository {
  _FakeLedger(this.rows);

  final List<Transaction> rows;

  @override
  Future<List<Transaction>> getAffectingAccount(AccountId accountId) async {
    return rows
        .where((tx) =>
            tx.accountId == accountId || tx.transferToAccountId == accountId)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

/// Feeds a fixed ledger to `InsightsService`, honouring the range it asks for
/// rather than handing back everything regardless.
class _LedgerTransactions implements TransactionRepository {
  _LedgerTransactions(this.rows);

  final List<Transaction> rows;

  @override
  Future<List<Transaction>> getByDateRange(
    DateTime startDate,
    DateTime endDate,
  ) async {
    return rows
        .where((tx) =>
            !tx.transactionDate.isBefore(startDate) &&
            !tx.transactionDate.isAfter(endDate))
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _UnusedEnvelopes implements EnvelopeRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
