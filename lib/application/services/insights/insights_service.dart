import '../../../core/constants/transaction_labels.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/budget_period.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/value_objects/money.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/enums/currency.dart';
import '../budget/opening_balance_window.dart';

/// Service for calculating financial insights and summaries.
class InsightsService {
  final TransactionRepository _transactionRepository;
  final EnvelopeRepository _envelopeRepository;

  /// Read for [Account.openingBalanceDate] and nothing else - see
  /// [_reportableRows].
  ///
  /// An initializing formal rather than a private field assigned in the
  /// initializer list like the two above, because a named parameter cannot be
  /// private and the private form therefore trips
  /// `prefer_initializing_formals` on every constructor that uses it.
  final AccountRepository accountRepository;

  InsightsService({
    required TransactionRepository transactionRepository,
    required EnvelopeRepository envelopeRepository,
    required this.accountRepository,
  })  : _transactionRepository = transactionRepository,
        _envelopeRepository = envelopeRepository;

  /// The rows every figure on this screen is derived from: those already in the
  /// currency being reported.
  ///
  /// This app holds no exchange rate - `deriveUnallocatedMoney` documents
  /// why, and skips foreign-currency accounts for the same reason - so a charge
  /// in another currency can be neither converted nor added.
  ///
  /// Every method here needs it, and for two different failures.
  /// [getSpendingSummary] adds with `Money.operator+`, which *throws* on a
  /// currency mismatch: one USD row in the range and the whole Insights screen
  /// reported an error. The rest sum `minorUnits` directly and so failed
  /// quietly instead, counting USD 60.00 as EGP 60.00.
  ///
  /// Filtering here rather than in each loop keeps the two failure modes from
  /// drifting apart, and keeps the currency out of the arithmetic below.
  static List<Transaction> _inCurrency(
    List<Transaction> transactions,
    Currency currency,
  ) {
    return transactions
        .where((tx) => tx.amount.currency == currency)
        .toList();
  }

  /// The rows in [startDate]..[endDate] this screen may report on.
  ///
  /// [_inCurrency], and then the opening-balance drop: a transaction dated
  /// before its own account's [Account.openingBalanceDate] describes money that
  /// is already inside the figure the user typed when they opened the account.
  /// `deriveAccountBalance` refuses to apply it twice, and so must this - a
  /// user who types today's balance and then lets a backfill scan read ninety
  /// days of SMS would otherwise open Insights to a month of "spending" they had
  /// already accounted for, and to a savings rate computed against it.
  ///
  /// Applied to *every* method here rather than only to [getSpendingSummary],
  /// because they are read side by side on one screen: a breakdown or a
  /// merchant table still counting the dropped rows would total to more than
  /// the summary above it, with nothing on screen to explain the difference.
  ///
  /// [accountsById] is passed in rather than read here so a caller asking for
  /// several ranges pays for one `getAll` and not one per range - see
  /// [getMonthlyTrend], which asks for six. The rule needs an account per row,
  /// and looking one up per row would be an N+1 query.
  Future<List<Transaction>> _reportableRows({
    required DateTime startDate,
    required DateTime endDate,
    required Currency currency,
    required Map<AccountId, Account> accountsById,
  }) async {
    final inRange = _inCurrency(
      await _transactionRepository.getByDateRange(startDate, endDate),
      currency,
    );
    return afterOpeningBalances(inRange, accountsById);
  }

  /// The accounts, keyed by id, for the opening-date rule in [_reportableRows].
  Future<Map<AccountId, Account>> _openingDates() async {
    return indexAccountsById(await accountRepository.getAll());
  }

  /// Gets spending summary for a date range.
  Future<SpendingSummary> getSpendingSummary({
    required DateTime startDate,
    required DateTime endDate,
    Currency currency = Currency.egp,
  }) async {
    return _spendingSummary(
      startDate: startDate,
      endDate: endDate,
      currency: currency,
      accountsById: await _openingDates(),
    );
  }

  Future<SpendingSummary> _spendingSummary({
    required DateTime startDate,
    required DateTime endDate,
    required Currency currency,
    required Map<AccountId, Account> accountsById,
  }) async {
    final transactions = await _reportableRows(
      startDate: startDate,
      endDate: endDate,
      currency: currency,
      accountsById: accountsById,
    );

    var totalIncome = Money.zero(currency);
    var totalExpenses = Money.zero(currency);

    for (final tx in transactions) {
      switch (tx.transactionType) {
        case TransactionType.income:
          totalIncome = totalIncome + tx.amount;
          break;
        case TransactionType.purchase:
        case TransactionType.bankFee:
        case TransactionType.cashExpense:
          totalExpenses = totalExpenses + tx.amount.abs;
          break;
        case TransactionType.atmWithdrawal:
          // ATM is a transfer, not an expense
          break;
        case TransactionType.transfer:
          // Deliberately nothing, and this branch must stay empty until the
          // precondition below is met.
          //
          // A transfer is money that changed places. It is never spending and
          // never income, whichever end of it this row describes: the user has
          // exactly as much after it as before.
          //
          // The case that makes this load-bearing rather than merely tidy is
          // the credit-card payment. Paying E£1,000 off a card is stored as a
          // `transfer` whose destination happens to be a liability account, and
          // that E£1,000 was already counted as spending on the day the
          // purchase was charged to the card. Adding it here counts one
          // purchase twice: a month of E£56,000 in charges plus a E£1,000
          // settlement is reported as E£57,000 spent, so the more diligently
          // someone pays their card down the worse their spending looks, and
          // the Insights total stops agreeing with the envelope totals on the
          // budget screen. `test/unit/application/balance_rules_test.dart` and
          // `test/integration/acceptance_scenario_test.dart` both pin that
          // figure at 56,000; `insights_cycle_test.dart` pins it against this
          // switch.
          //
          // Precondition for ever classifying transfers as savings: **nothing
          // on a transaction row distinguishes a savings deposit from a card
          // payment.** Both are a `transfer` carrying a `transferToAccountId`
          // and no envelope. The only signal is the destination account's
          // `accountClass`. So the work is to resolve `transferToAccountId`
          // against [accountRepository] and exclude every
          // `AccountClass.liability` destination - overdrafts included, which
          // are `bank`-typed and so are missed by testing for
          // `AccountType.creditCard`. Inferring it from the transaction row is
          // not possible, and guessing sweeps every card payment into savings.
          //
          // What changed since this was written: the service now *does* hold an
          // `AccountRepository`, for the opening-balance rule in
          // [_reportableRows], so the missing dependency is no longer the
          // obstacle. Everything else above still stands, and this branch stays
          // empty until somebody decides the destination rule deliberately -
          // filling it in on the strength of the repository being to hand is
          // exactly how a card payment becomes a second helping of spending.
          break;
        case TransactionType.refund:
          // Refunds reduce expenses
          totalExpenses = totalExpenses - tx.amount.abs;
          break;
        case TransactionType.adjustment:
        case TransactionType.unknown:
          // Neutral transactions don't affect income or expenses
          break;
      }
    }

    final netCashFlow = totalIncome - totalExpenses;
    final savingsRate = totalIncome.minorUnits > 0
        ? (netCashFlow.minorUnits / totalIncome.minorUnits * 100)
            .clamp(0, 100)
            .toDouble()
        : 0.0;

    return SpendingSummary(
      totalIncome: totalIncome,
      totalExpenses: totalExpenses,
      netCashFlow: netCashFlow,
      savingsRate: savingsRate,
      transactionCount: transactions.length,
      periodStart: startDate,
      periodEnd: endDate,
    );
  }

  /// Gets spending breakdown by envelope.
  Future<List<EnvelopeSpending>> getEnvelopeBreakdown({
    required DateTime startDate,
    required DateTime endDate,
    required BudgetPeriodId periodId,
    Currency currency = Currency.egp,
  }) async {
    final envelopes = await _envelopeRepository.getByBudgetPeriod(periodId);
    final transactions = await _reportableRows(
      startDate: startDate,
      endDate: endDate,
      currency: currency,
      accountsById: await _openingDates(),
    );

    // Group spending by envelope
    final spendingByEnvelope = <EnvelopeId, int>{};
    var uncategorizedAmount = 0;

    for (final tx in transactions) {
      if (tx.transactionType == TransactionType.purchase ||
          tx.transactionType == TransactionType.cashExpense ||
          tx.transactionType == TransactionType.bankFee) {
        if (tx.envelopeId != null) {
          spendingByEnvelope[tx.envelopeId!] =
              (spendingByEnvelope[tx.envelopeId!] ?? 0) + tx.amount.minorUnits.abs();
        } else {
          uncategorizedAmount += tx.amount.minorUnits.abs();
        }
      }
    }

    // Calculate total for percentages
    final totalSpending = spendingByEnvelope.values.fold<int>(0, (a, b) => a + b) +
        uncategorizedAmount;

    // Build result list
    final result = <EnvelopeSpending>[];

    for (final envelope in envelopes) {
      final spent = spendingByEnvelope[envelope.id] ?? 0;
      final percentage = totalSpending > 0 ? (spent / totalSpending * 100) : 0.0;

      result.add(EnvelopeSpending(
        envelopeId: envelope.id,
        envelopeName: envelope.name,
        amountSpent: Money.fromMinorUnits(spent, currency),
        budgetAmount: envelope.allocatedAmount,
        percentage: percentage,
        color: _getEnvelopeColor(envelope.name),
      ));
    }

    // Add uncategorized if any
    if (uncategorizedAmount > 0) {
      result.add(EnvelopeSpending(
        envelopeId: null,
        envelopeName: TransactionLabels.uncategorizedEnvelope,
        amountSpent: Money.fromMinorUnits(uncategorizedAmount, currency),
        budgetAmount: Money.zero(currency),
        percentage: totalSpending > 0 ? (uncategorizedAmount / totalSpending * 100) : 0.0,
        color: 0xFF9E9E9E, // Grey
      ));
    }

    // Sort by amount descending
    result.sort((a, b) => b.amountSpent.compareTo(a.amountSpent));

    return result;
  }

  /// Gets top merchants by spending.
  Future<List<MerchantSpending>> getTopMerchants({
    required DateTime startDate,
    required DateTime endDate,
    int limit = 10,
    Currency currency = Currency.egp,
  }) async {
    final transactions = await _reportableRows(
      startDate: startDate,
      endDate: endDate,
      currency: currency,
      accountsById: await _openingDates(),
    );

    // Group by merchant
    final merchantSpending = <String, MerchantData>{};

    for (final tx in transactions) {
      if (tx.transactionType == TransactionType.purchase ||
          tx.transactionType == TransactionType.cashExpense) {
        final merchantName = tx.merchantNormalized ??
            tx.merchantRaw ??
            TransactionLabels.unknownMerchant;

        if (merchantSpending.containsKey(merchantName)) {
          final existing = merchantSpending[merchantName]!;
          merchantSpending[merchantName] = MerchantData(
            totalAmount: existing.totalAmount + tx.amount.minorUnits.abs(),
            transactionCount: existing.transactionCount + 1,
          );
        } else {
          merchantSpending[merchantName] = MerchantData(
            totalAmount: tx.amount.minorUnits.abs(),
            transactionCount: 1,
          );
        }
      }
    }

    // Convert to list and sort
    final result = merchantSpending.entries
        .map((e) => MerchantSpending(
              merchantName: e.key,
              totalAmount: Money.fromMinorUnits(e.value.totalAmount, currency),
              transactionCount: e.value.transactionCount,
            ))
        .toList()
      ..sort((a, b) => b.totalAmount.compareTo(a.totalAmount));

    return result.take(limit).toList();
  }

  /// Gets the spending trend, one entry per budget cycle.
  ///
  /// [firstDayOfMonth] is the user's cycle day, so a month here means the same
  /// span the envelopes are budgeted over. With a calendar cycle nothing changes;
  /// with a salary cycle it matters twice over. Calendar months would report
  /// income and spending for a window the budget never used - a salary arriving
  /// on the 26th would land in one bucket while the envelopes it funds sat in the
  /// next - and the totals on this screen would disagree with the envelope totals
  /// on the budget screen for reasons no user could be expected to work out.
  ///
  /// Each entry is labelled by the calendar month its cycle *starts* in, which is
  /// how someone paid on the 26th of July describes that money: "July's pay".
  Future<List<MonthlyTrend>> getMonthlyTrend({
    int monthsBack = 6,
    Currency currency = Currency.egp,
    int firstDayOfMonth = 1,
  }) async {
    final result = <MonthlyTrend>[];
    var period = BudgetPeriod.containing(
      DateTime.now(),
      firstDayOfMonth: firstDayOfMonth,
    );

    // Walk back from the current cycle so the boundaries are the real ones,
    // rather than subtracting months from today and hoping the arithmetic lands
    // on a cycle day that exists in every month.
    final periods = <BudgetPeriod>[period];
    for (var i = 1; i < monthsBack; i++) {
      period = BudgetPeriod.containing(
        period.startDate.subtract(const Duration(days: 1)),
        firstDayOfMonth: firstDayOfMonth,
      );
      periods.add(period);
    }

    // One read of the accounts for all six cycles, rather than one per call to
    // [getSpendingSummary]. Nothing here can move an opening balance.
    final accountsById = await _openingDates();

    for (final cycle in periods.reversed) {
      final summary = await _spendingSummary(
        startDate: cycle.startDate,
        // Inclusive of the last day: endDate is a date, and a transaction at
        // 20:40 on it belongs to this cycle.
        endDate: DateTime(
          cycle.endDate.year,
          cycle.endDate.month,
          cycle.endDate.day,
          23,
          59,
          59,
        ),
        currency: currency,
        accountsById: accountsById,
      );

      result.add(MonthlyTrend(
        month: cycle.startDate,
        income: summary.totalIncome,
        expenses: summary.totalExpenses,
        netCashFlow: summary.netCashFlow,
      ));
    }

    return result;
  }

  /// Gets a color for an envelope based on its name.
  int _getEnvelopeColor(String name) {
    // Predefined colors for common categories
    final colorMap = {
      'groceries': 0xFF4CAF50,
      'food': 0xFF4CAF50,
      'fuel': 0xFFFF9800,
      'gas': 0xFFFF9800,
      'transportation': 0xFFFF9800,
      'dining': 0xFFF44336,
      'restaurants': 0xFFF44336,
      'bills': 0xFF2196F3,
      'utilities': 0xFF2196F3,
      'home': 0xFF9C27B0,
      'rent': 0xFF9C27B0,
      'car': 0xFF607D8B,
      'family': 0xFFE91E63,
      'medical': 0xFF00BCD4,
      'health': 0xFF00BCD4,
      'shopping': 0xFF673AB7,
      'entertainment': 0xFFFF5722,
      'emergency': 0xFFf44336,
      'savings': 0xFF8BC34A,
    };

    final lowerName = name.toLowerCase();
    for (final entry in colorMap.entries) {
      if (lowerName.contains(entry.key)) {
        return entry.value;
      }
    }

    // Generate consistent color from name hash
    const fallbackColors = <int>[
      0xFF4CAF50, 0xFF2196F3, 0xFFFF9800, 0xFFF44336, 0xFF9C27B0,
      0xFF00BCD4, 0xFFE91E63, 0xFF8BC34A, 0xFFFF5722, 0xFF607D8B,
    ];
    return fallbackColors[name.hashCode.abs() % fallbackColors.length];
  }
}

/// Helper class for merchant aggregation.
class MerchantData {
  final int totalAmount;
  final int transactionCount;

  const MerchantData({
    required this.totalAmount,
    required this.transactionCount,
  });
}

/// Summary of spending for a period.
class SpendingSummary {
  final Money totalIncome;
  final Money totalExpenses;
  final Money netCashFlow;
  final double savingsRate;
  final int transactionCount;
  final DateTime periodStart;
  final DateTime periodEnd;

  const SpendingSummary({
    required this.totalIncome,
    required this.totalExpenses,
    required this.netCashFlow,
    required this.savingsRate,
    required this.transactionCount,
    required this.periodStart,
    required this.periodEnd,
  });

  /// Whether user spent more than they earned.
  bool get isOverspending => netCashFlow.isNegative;

  /// Formatted savings rate as percentage string.
  String get formattedSavingsRate => '${savingsRate.toStringAsFixed(0)}%';
}

/// Spending breakdown for a single envelope.
class EnvelopeSpending {
  final EnvelopeId? envelopeId;
  final String envelopeName;
  final Money amountSpent;
  final Money budgetAmount;
  final double percentage;
  final int color;

  const EnvelopeSpending({
    required this.envelopeId,
    required this.envelopeName,
    required this.amountSpent,
    required this.budgetAmount,
    required this.percentage,
    required this.color,
  });

  /// Budget utilization as percentage (0-100+).
  double get utilizationPercent {
    if (budgetAmount.minorUnits == 0) return 0;
    return (amountSpent.minorUnits / budgetAmount.minorUnits * 100);
  }

  /// Whether spending exceeds budget.
  bool get isOverBudget => amountSpent > budgetAmount && budgetAmount.minorUnits > 0;
}

/// Spending at a specific merchant.
class MerchantSpending {
  final String merchantName;
  final Money totalAmount;
  final int transactionCount;

  const MerchantSpending({
    required this.merchantName,
    required this.totalAmount,
    required this.transactionCount,
  });
}

/// Monthly income/expense trend data point.
class MonthlyTrend {
  final DateTime month;
  final Money income;
  final Money expenses;
  final Money netCashFlow;

  const MonthlyTrend({
    required this.month,
    required this.income,
    required this.expenses,
    required this.netCashFlow,
  });

  /// Month name (e.g., "Jan", "Feb").
  String get monthName {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
                    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return months[month.month - 1];
  }

  /// Full month name with year.
  String get fullMonthName {
    const months = ['January', 'February', 'March', 'April', 'May', 'June',
                    'July', 'August', 'September', 'October', 'November', 'December'];
    return '${months[month.month - 1]} ${month.year}';
  }
}
