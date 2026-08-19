import '../../../data/datasources/database_provider.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/account_type.dart';
import '../../../domain/enums/transaction_source.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/budget_period_repository.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import '../budget/envelope_spend_sync.dart';

/// One demo envelope and its allocation, in piastres.
class _EnvelopeSpec {
  final String name;
  final String icon;
  final int allocatedMinor;

  const _EnvelopeSpec(this.name, this.icon, this.allocatedMinor);
}

/// One demo spend, assigned to the envelope named [envelope].
class _SpendSpec {
  final String merchant;
  final String envelope;
  final int amountMinor;
  final int dayOfMonth;
  final TransactionType type;

  const _SpendSpec(
    this.merchant,
    this.envelope,
    this.amountMinor,
    this.dayOfMonth, {
    this.type = TransactionType.purchase,
  });
}

/// What a seed run produced.
class DemoSeedSummary {
  final int accounts;
  final int envelopes;
  final int transactions;

  const DemoSeedSummary({
    required this.accounts,
    required this.envelopes,
    required this.transactions,
  });

  @override
  String toString() =>
      '$accounts accounts, $envelopes envelopes, $transactions transactions';
}

/// Populates the database with a realistic month of Egyptian demo data so the
/// app can be viewed with content instead of empty states.
///
/// This is a development aid. [seed] is destructive: it erases all existing
/// data first so that repeated runs stay idempotent rather than piling up
/// duplicates. Callers should confirm with the user before invoking it.
class DemoDataSeeder {
  final DatabaseProvider _databaseProvider;
  final AccountRepository _accountRepository;
  final BudgetPeriodRepository _budgetPeriodRepository;
  final EnvelopeRepository _envelopeRepository;
  final TransactionRepository _transactionRepository;
  final EnvelopeSpendSync _envelopeSpendSync;

  DemoDataSeeder({
    required DatabaseProvider databaseProvider,
    required AccountRepository accountRepository,
    required BudgetPeriodRepository budgetPeriodRepository,
    required EnvelopeRepository envelopeRepository,
    required TransactionRepository transactionRepository,
    required EnvelopeSpendSync envelopeSpendSync,
  })  : _databaseProvider = databaseProvider,
        _accountRepository = accountRepository,
        _budgetPeriodRepository = budgetPeriodRepository,
        _envelopeRepository = envelopeRepository,
        _transactionRepository = transactionRepository,
        _envelopeSpendSync = envelopeSpendSync;

  static const _envelopeSpecs = <_EnvelopeSpec>[
    _EnvelopeSpec('Groceries', 'shopping_cart', 400000),
    _EnvelopeSpec('Fuel', 'local_gas_station', 200000),
    _EnvelopeSpec('Dining', 'restaurant', 250000),
    _EnvelopeSpec('Utilities', 'bolt', 150000),
    _EnvelopeSpec('Entertainment', 'movie', 100000),
    _EnvelopeSpec('Medical', 'local_pharmacy', 80000),
  ];

  static const _spendSpecs = <_SpendSpec>[
    // Groceries — deliberately close to its allocation.
    _SpendSpec('Carrefour', 'Groceries', 45250, 2),
    _SpendSpec('Spinneys', 'Groceries', 28900, 6),
    _SpendSpec('Kazyon', 'Groceries', 12400, 11),
    _SpendSpec('Carrefour', 'Groceries', 51200, 16),
    // A refund, so the spend-sync credit path is visible in the UI.
    _SpendSpec('Carrefour', 'Groceries', 15000, 10,
        type: TransactionType.refund),

    _SpendSpec('Shell', 'Fuel', 30000, 3),
    _SpendSpec('Wataniya', 'Fuel', 35000, 13),

    _SpendSpec("McDonald's", 'Dining', 18500, 4),
    _SpendSpec('Costa Coffee', 'Dining', 9500, 8),
    _SpendSpec('Buffalo Burger', 'Dining', 24000, 14),
    _SpendSpec('Cilantro', 'Dining', 7500, 18),

    _SpendSpec('Water & Electricity', 'Utilities', 62000, 5),
    _SpendSpec('SMS Alert Fee', 'Utilities', 3500, 15,
        type: TransactionType.bankFee),

    // Entertainment is intentionally overspent to exercise that state.
    _SpendSpec('Netflix', 'Entertainment', 16500, 1),
    _SpendSpec('VOX Cinemas', 'Entertainment', 22000, 9),
    _SpendSpec('Vodafone Cash', 'Entertainment', 70000, 17),

    _SpendSpec('Seif Pharmacy', 'Medical', 14300, 12),
  ];

  /// Erases existing data and inserts the demo dataset.
  Future<DemoSeedSummary> seed() async {
    await _databaseProvider.deleteAllData();

    // getCurrent() creates the period for the current month if absent.
    final period = await _budgetPeriodRepository.getCurrent();

    final bankAccount = await _accountRepository.create(
      Account.create(
        name: 'CIB Current Account',
        type: AccountType.bank,
        institution: 'CIB',
        initialBalance: Money.egp(1250000),
        maskedCardDigits: '1234',
      ),
    );
    // Destination for the ATM withdrawal below.
    final cashAccount = await _accountRepository.getCashAccount();

    final envelopesByName = <String, Envelope>{};
    for (var i = 0; i < _envelopeSpecs.length; i++) {
      final spec = _envelopeSpecs[i];
      final envelope = await _envelopeRepository.create(
        Envelope.create(
          name: spec.name,
          icon: spec.icon,
          budgetPeriodId: period.id,
          allocatedAmount: Money.egp(spec.allocatedMinor),
          displayOrder: i,
        ),
      );
      envelopesByName[spec.name] = envelope;
    }

    var transactionCount = 0;

    // Salary lands on the first day of the period.
    await _transactionRepository.create(
      Transaction.income(
        accountId: bankAccount.id,
        amount: Money.egp(3500000),
        merchantRaw: 'CIB SALARY TRANSFER',
        merchantNormalized: 'Salary',
        transactionDate: _dateInPeriod(period.startDate, 1),
        source: TransactionSource.androidSms,
      ),
    );
    transactionCount++;

    for (final spec in _spendSpecs) {
      final envelope = envelopesByName[spec.envelope]!;
      final date = _dateInPeriod(period.startDate, spec.dayOfMonth);

      await _transactionRepository.create(
        Transaction(
          id: TransactionId.generate(),
          accountId: bankAccount.id,
          envelopeId: envelope.id,
          transactionType: spec.type,
          amount: Money.egp(spec.amountMinor),
          merchantRaw: spec.merchant.toUpperCase(),
          merchantNormalized: spec.merchant,
          transactionDate: date,
          source: TransactionSource.androidSms,
          confidenceScore: 1.0,
          status: TransactionStatus.confirmed,
          createdAt: date,
          updatedAt: date,
        ),
      );
      transactionCount++;
    }

    // Cash withdrawal: an outflow that belongs to no envelope.
    await _transactionRepository.create(
      Transaction.atmWithdrawal(
        fromAccountId: bankAccount.id,
        toAccountId: cashAccount.id,
        amount: Money.egp(100000),
        transactionDate: _dateInPeriod(period.startDate, 7),
        source: TransactionSource.androidSms,
      ),
    );
    transactionCount++;

    // Two uncategorized low-confidence imports, so the "needs review"
    // banner and review flow have something to show.
    for (final pending in const [
      ('AMAZON.EG ORDER 7741', 89900, 17, 0.55),
      ('POS TXN 4471 CAIRO', 34000, 19, 0.50),
    ]) {
      final date = _dateInPeriod(period.startDate, pending.$3);
      await _transactionRepository.create(
        Transaction(
          id: TransactionId.generate(),
          accountId: bankAccount.id,
          transactionType: TransactionType.purchase,
          amount: Money.egp(pending.$2),
          merchantRaw: pending.$1,
          transactionDate: date,
          source: TransactionSource.androidSms,
          confidenceScore: pending.$4,
          status: TransactionStatus.needsReview,
          createdAt: date,
          updatedAt: date,
        ),
      );
      transactionCount++;
    }

    // Derive each envelope's spent figure from the rows just written.
    await _envelopeSpendSync.syncAll(envelopesByName.values.map((e) => e.id));

    return DemoSeedSummary(
      accounts: 2,
      envelopes: envelopesByName.length,
      transactions: transactionCount,
    );
  }

  /// Places [dayOfMonth] inside the period, never in the future.
  DateTime _dateInPeriod(DateTime periodStart, int dayOfMonth) {
    final candidate = DateTime(
      periodStart.year,
      periodStart.month,
      dayOfMonth,
      12,
    );
    final now = DateTime.now();
    return candidate.isAfter(now) ? now : candidate;
  }
}
