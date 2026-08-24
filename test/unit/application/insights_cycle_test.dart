import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/insights/insights_service.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

void main() {
  late _RecordingTransactions transactions;
  late InsightsService service;

  setUp(() {
    transactions = _RecordingTransactions();
    service = InsightsService(
      transactionRepository: transactions,
      envelopeRepository: _UnusedEnvelopes(),
      accountRepository: _UnusedAccounts(),
    );
  });

  group('getMonthlyTrend', () {
    test('a calendar cycle asks for calendar months', () async {
      await service.getMonthlyTrend(monthsBack: 3);

      final windows = transactions.ranges;
      expect(windows.length, 3);
      // Oldest first, and each starts on the 1st.
      for (final window in windows) {
        expect(window.start.day, 1);
      }
    });

    test('a salary cycle asks for salary months', () async {
      await service.getMonthlyTrend(monthsBack: 3, firstDayOfMonth: 26);

      final windows = transactions.ranges;
      expect(windows.length, 3);
      for (final window in windows) {
        expect(window.start.day, 26,
            reason: 'a month here must be the span the envelopes budget over');
      }
    });

    test('the windows are contiguous, with no day counted twice or missed',
        () async {
      await service.getMonthlyTrend(monthsBack: 6, firstDayOfMonth: 26);

      final windows = transactions.ranges;
      for (var i = 1; i < windows.length; i++) {
        final previousEnd = windows[i - 1].end;
        final nextStart = windows[i].start;
        // The previous window ends at 23:59:59 on its last day, so the next
        // begins the following midnight.
        expect(
          DateTime(nextStart.year, nextStart.month, nextStart.day),
          DateTime(previousEnd.year, previousEnd.month, previousEnd.day)
              .add(const Duration(days: 1)),
          reason: 'gap or overlap between window ${i - 1} and $i: '
              '$previousEnd then $nextStart',
        );
      }
    });

    test('the last window contains today', () async {
      await service.getMonthlyTrend(monthsBack: 3, firstDayOfMonth: 26);

      final now = DateTime.now();
      final latest = transactions.ranges.last;
      expect(latest.start.isAfter(now), isFalse);
      expect(latest.end.isBefore(now), isFalse);
    });

    test('a window ends late enough to include its last day', () async {
      await service.getMonthlyTrend(monthsBack: 1, firstDayOfMonth: 26);

      // A charge at 20:40 on the 25th belongs to the cycle ending that day; an
      // end stamped at midnight would drop the whole final day.
      final window = transactions.ranges.single;
      expect(window.end.hour, 23);
      expect(window.end.minute, 59);
    });
  });

  /// What the `transfer` branch of `getSpendingSummary` must keep doing:
  /// nothing.
  ///
  /// `balance_rules_test.dart` and the acceptance scenario pin the same figure
  /// from further away, through account balances and a whole month of events.
  /// These sit against the switch itself, because the switch is where someone
  /// acting on the old "count outgoing transfers as potential savings" comment
  /// would type, and the answer that comment invites is wrong for a reason that
  /// is invisible from inside this service: a card payment and a savings
  /// deposit are the same shape of row, and only the destination account's
  /// class - which this service never loads - tells them apart.
  group('getSpendingSummary and transfers', () {
    const current = AccountId('acc-current');
    const card = AccountId('acc-card'); // AccountClass.liability
    final date = DateTime(2026, 8, 10);

    Transaction tx({
      required TransactionType type,
      required int minor,
      required AccountId on,
      AccountId? to,
    }) =>
        Transaction(
          id: TransactionId.generate(),
          accountId: on,
          transactionType: type,
          amount: Money.egp(minor),
          transactionDate: date,
          source: TransactionSource.manual,
          status: TransactionStatus.confirmed,
          transferToAccountId: to,
          createdAt: date,
          updatedAt: date,
        );

    Future<SpendingSummary> summarise(List<Transaction> ledger) {
      return InsightsService(
        transactionRepository: _LedgerTransactions(ledger),
        envelopeRepository: _UnusedEnvelopes(),
        accountRepository: _UnusedAccounts(),
      ).getSpendingSummary(
        startDate: DateTime(2026, 8, 1),
        endDate: DateTime(2026, 9, 1),
      );
    }

    test('a card payment on its own is neither spending nor income', () async {
      // The row a real card payment produces: a transfer off the current
      // account naming the card - a liability account - as its destination.
      // Nothing on the row says "liability"; that is the whole problem.
      final payment =
          tx(type: TransactionType.transfer, minor: 100000, on: current, to: card);

      final summary = await summarise([payment]);

      expect(summary.totalExpenses, Money.zeroEgp,
          reason: 'settling a card bill spends nothing: the money was spent '
              'when the purchase was charged');
      expect(summary.totalIncome, Money.zeroEgp,
          reason: 'money arriving at a card account pays down debt; it is not '
              'earnings');
    });

    test('a card payment does not move a total the purchase already set',
        () async {
      final purchase =
          tx(type: TransactionType.purchase, minor: 5600000, on: card);
      final payment =
          tx(type: TransactionType.transfer, minor: 100000, on: current, to: card);

      final withPayment = await summarise([purchase, payment]);
      final withoutPayment = await summarise([purchase]);

      expect(withPayment.totalExpenses, Money.egp(5600000));
      expect(withPayment.totalExpenses, withoutPayment.totalExpenses,
          reason: 'E£56,000 of charges plus a E£1,000 payment is E£56,000 '
              'spent, never E£57,000');
      expect(withPayment.totalExpenses, isNot(Money.egp(5700000)));
      expect(withPayment.totalIncome, Money.zeroEgp);
    });
  });
}

class _Range {
  final DateTime start;
  final DateTime end;
  _Range(this.start, this.end);
}

class _RecordingTransactions implements TransactionRepository {
  final List<_Range> ranges = [];

  @override
  Future<List<Transaction>> getByDateRange(DateTime start, DateTime end) async {
    ranges.add(_Range(start, end));
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _LedgerTransactions implements TransactionRepository {
  final List<Transaction> _ledger;

  _LedgerTransactions(this._ledger);

  @override
  Future<List<Transaction>> getByDateRange(DateTime start, DateTime end) async {
    return _ledger
        .where((tx) =>
            !tx.transactionDate.isBefore(start) &&
            !tx.transactionDate.isAfter(end))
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

/// No accounts, so no account states an opening date and every row in the
/// ledger reaches the totals - the behaviour these cycle tests were written
/// against.
class _UnusedAccounts implements AccountRepository {
  @override
  Future<List<Account>> getAll() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
