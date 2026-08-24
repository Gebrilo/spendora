import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/notifications/budget_alert_evaluator.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/value_objects.dart';
import '../../test_utils/fake_budget_periods.dart';

class _MockEnvelopeRepository extends Mock implements EnvelopeRepository {}

class _MockTransactionRepository extends Mock implements TransactionRepository {}

class _MockAccountRepository extends Mock implements AccountRepository {}

/// Budget alert behaviour of [EnvelopeSpendSync].
///
/// The mock envelope repository is wired as a tiny stand-in for the row: what
/// `updateSpentAmount` writes is what the next `getById` returns, and what
/// `setAlertLevel` writes is what the next `getAlertLevel` returns. Without
/// that, an implementation evaluating the *pre-transaction* envelope would pass
/// every test here - which is the exact failure the evaluator's dartdoc warns
/// about.
void main() {
  const envelopeId = EnvelopeId('env-1');
  const otherEnvelopeId = EnvelopeId('env-2');
  const accountId = AccountId('acc-1');
  const periodId = BudgetPeriodId('period-1');
  final fixedDate = DateTime(2026, 1, 15);

  late _MockEnvelopeRepository envelopeRepo;
  late _MockTransactionRepository transactionRepo;
  late _MockAccountRepository accountRepo;
  late List<({Envelope envelope, BudgetAlertLevel level})> delivered;
  late List<Transaction> transactions;

  Envelope envelopeRow({
    required int allocatedMinor,
    required int spentMinor,
    EnvelopeKind kind = EnvelopeKind.spending,
    int? targetMinor,
  }) {
    return Envelope(
      id: envelopeId,
      name: 'Groceries',
      icon: 'shopping_cart',
      kind: kind,
      targetAmount: targetMinor == null ? null : Money.egp(targetMinor),
      budgetPeriodId: periodId,
      allocatedAmount: Money.egp(allocatedMinor),
      spentAmount: Money.egp(spentMinor),
      rolloverMode: RolloverMode.positiveOnly,
      rolloverAmount: Money.zero(Currency.egp),
      createdAt: fixedDate,
      updatedAt: fixedDate,
    );
  }

  Transaction purchase(int minorUnits) => Transaction.expense(
        accountId: accountId,
        envelopeId: envelopeId,
        amount: Money.egp(minorUnits),
        merchantNormalized: 'Carrefour',
        transactionDate: fixedDate,
      );

  Transaction deposit(int minorUnits) => Transaction(
        id: TransactionId.generate(),
        accountId: accountId,
        envelopeId: envelopeId,
        transactionType: TransactionType.income,
        amount: Money.egp(minorUnits),
        transactionDate: fixedDate,
        source: TransactionSource.manual,
        status: TransactionStatus.confirmed,
        createdAt: fixedDate,
        updatedAt: fixedDate,
      );

  Transaction refund(int minorUnits) => Transaction(
        id: TransactionId.generate(),
        accountId: accountId,
        envelopeId: envelopeId,
        transactionType: TransactionType.refund,
        amount: Money.egp(minorUnits),
        transactionDate: fixedDate,
        source: TransactionSource.manual,
        status: TransactionStatus.confirmed,
        createdAt: fixedDate,
        updatedAt: fixedDate,
      );

  /// Stubs the envelope row so reads reflect earlier writes.
  void stubEnvelopeRow({
    required int allocatedMinor,
    int alertLevel = 0,
    EnvelopeKind kind = EnvelopeKind.spending,
    int? targetMinor,
  }) {
    var spentMinor = 0;
    var storedLevel = alertLevel;

    when(() => envelopeRepo.getById(envelopeId)).thenAnswer(
      (_) async => envelopeRow(
        allocatedMinor: allocatedMinor,
        spentMinor: spentMinor,
        kind: kind,
        targetMinor: targetMinor,
      ),
    );
    when(() => envelopeRepo.updateSpentAmount(envelopeId, any()))
        .thenAnswer((invocation) async {
      spentMinor = (invocation.positionalArguments[1] as Money).minorUnits;
    });
    // Unstubbed Future<int> members throw rather than returning 0, so the
    // "nothing announced yet" baseline has to be spelled out.
    when(() => envelopeRepo.getAlertLevel(envelopeId))
        .thenAnswer((_) async => storedLevel);
    when(() => envelopeRepo.setAlertLevel(any(), any()))
        .thenAnswer((invocation) async {
      storedLevel = invocation.positionalArguments[1] as int;
    });
  }

  EnvelopeSpendSync buildSync({
    bool withCallback = true,
    Future<void> Function(Envelope, BudgetAlertLevel)? onAlert,
    Future<int> Function()? warnPercentReader,
  }) {
    return EnvelopeSpendSync(
      periodRepository: FakeBudgetPeriods.openEnded(),
      envelopeRepository: envelopeRepo,
      transactionRepository: transactionRepo,
      accountRepository: accountRepo,
      onAlert: withCallback
          ? (onAlert ??
              (envelope, level) async {
                delivered.add((envelope: envelope, level: level));
              })
          : null,
      warnPercentReader: warnPercentReader,
    );
  }

  setUpAll(() {
    registerFallbackValue(const EnvelopeId('fallback'));
    registerFallbackValue(Money.zero(Currency.egp));
  });

  setUp(() {
    envelopeRepo = _MockEnvelopeRepository();
    transactionRepo = _MockTransactionRepository();
    accountRepo = _MockAccountRepository();
    delivered = [];
    transactions = [];
    when(() => transactionRepo.getByEnvelope(envelopeId))
        .thenAnswer((_) async => transactions);
    // No account states an opening date here, so every row still counts and
    // these tests stay about alert thresholds and nothing else.
    when(() => accountRepo.getAll()).thenAnswer((_) async => const []);
  });

  group('EnvelopeSpendSync budget alerts', () {
    test('crossing the warning threshold alerts once, naming the envelope',
        () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(8500)];

      await buildSync().sync(envelopeId);

      expect(delivered, hasLength(1));
      expect(delivered.single.level, BudgetAlertLevel.nearingBudget);
      expect(delivered.single.envelope.name, 'Groceries');
      // The envelope handed to the callback carries the *new* spend.
      expect(delivered.single.envelope.usedPercentage, 85);
      // 80 is the tier marker, never the configured percentage.
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(1);
    });

    test('evaluates the stored spend, not the pre-transaction figure',
        () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(8500)];

      await buildSync().sync(envelopeId);

      verifyInOrder([
        () => envelopeRepo.getById(envelopeId),
        () => envelopeRepo.updateSpentAmount(envelopeId, any()),
        () => envelopeRepo.getById(envelopeId),
        () => envelopeRepo.getAlertLevel(envelopeId),
        () => envelopeRepo.setAlertLevel(envelopeId, 80),
      ]);
    });

    test('a second spend inside the warning band alerts no further', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      final sync = buildSync();

      transactions = [purchase(8000)];
      await sync.sync(envelopeId);
      transactions = [purchase(8000), purchase(500)];
      await sync.sync(envelopeId);

      expect(delivered, hasLength(1));
      // Not re-stored: neither the same 80 again nor a spurious clear.
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(1);
      verifyNever(() => envelopeRepo.setAlertLevel(envelopeId, 0));
    });

    test('overspending alerts again after a warning', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      final sync = buildSync();

      transactions = [purchase(8500)];
      await sync.sync(envelopeId);
      transactions = [purchase(8500), purchase(2000)];
      await sync.sync(envelopeId);

      expect(
        delivered.map((d) => d.level),
        [BudgetAlertLevel.nearingBudget, BudgetAlertLevel.overspent],
      );
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 100)).called(1);
    });

    test('overspending twice alerts once', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      final sync = buildSync();

      transactions = [purchase(12000)];
      await sync.sync(envelopeId);
      transactions = [purchase(12000), purchase(3000)];
      await sync.sync(envelopeId);

      expect(delivered.map((d) => d.level), [BudgetAlertLevel.overspent]);
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 100)).called(1);
    });

    test('without a callback nothing is delivered but the level is recorded',
        () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(8500)];

      // How "the user turned threshold alerts off" is modelled: suppressing
      // the bookkeeping too would replay the crossing on re-enabling.
      await buildSync(withCallback: false).sync(envelopeId);

      expect(delivered, isEmpty);
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(1);
    });

    test('a refund dropping usage below the threshold clears the level',
        () async {
      stubEnvelopeRow(allocatedMinor: 10000, alertLevel: 80);
      // `sync` subtracts refunds with no floor at zero, so usage can go
      // negative - still simply "under the threshold".
      transactions = [purchase(8500), refund(9000)];

      await buildSync().sync(envelopeId);

      expect(delivered, isEmpty);
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 0)).called(1);
    });

    test('a refund then fresh spending warns again', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      final sync = buildSync();

      transactions = [purchase(8500)];
      await sync.sync(envelopeId);
      transactions = [purchase(8500), refund(5000)];
      await sync.sync(envelopeId);
      transactions = [purchase(8500), refund(5000), purchase(5000)];
      await sync.sync(envelopeId);

      expect(
        delivered.map((d) => d.level),
        [BudgetAlertLevel.nearingBudget, BudgetAlertLevel.nearingBudget],
      );
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 0)).called(1);
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(2);
    });

    test('a callback that throws still records the level', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(8500)];
      final sync = buildSync(
        onAlert: (_, _) async => throw StateError('delivery failed'),
      );

      await expectLater(sync.sync(envelopeId), completes);

      // Otherwise the alert is retried on every later transaction.
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(1);
    });

    test('a missing envelope does not throw and touches no alert state',
        () async {
      when(() => envelopeRepo.getById(otherEnvelopeId))
          .thenAnswer((_) async => null);

      await expectLater(buildSync().sync(otherEnvelopeId), completes);

      expect(delivered, isEmpty);
      verifyNever(() => envelopeRepo.getAlertLevel(any()));
      verifyNever(() => envelopeRepo.setAlertLevel(any(), any()));
    });

    test('an envelope deleted mid-sync does not throw', () async {
      var reads = 0;
      when(() => envelopeRepo.getById(envelopeId)).thenAnswer((_) async {
        return reads++ == 0
            ? envelopeRow(allocatedMinor: 10000, spentMinor: 0)
            : null;
      });
      when(() => envelopeRepo.updateSpentAmount(envelopeId, any()))
          .thenAnswer((_) async {});
      transactions = [purchase(8500)];

      await expectLater(buildSync().sync(envelopeId), completes);

      expect(delivered, isEmpty);
      verifyNever(() => envelopeRepo.setAlertLevel(any(), any()));
    });

    test('an envelope with zero allocation never alerts', () async {
      stubEnvelopeRow(allocatedMinor: 0);
      transactions = [purchase(5000)];

      await buildSync().sync(envelopeId);

      expect(delivered, isEmpty);
      // usedPercentage is 0, so there is nothing to clear either.
      verifyNever(() => envelopeRepo.setAlertLevel(any(), any()));
    });

    test('the injected warn percent decides when the warning fires', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(7500)];

      await buildSync(warnPercentReader: () async => 70).sync(envelopeId);

      expect(delivered.map((d) => d.level), [BudgetAlertLevel.nearingBudget]);
      // A warning at 70% still stores the 80 tier marker.
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(1);
    });

    test('75% usage stays silent at the default threshold', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(7500)];

      await buildSync().sync(envelopeId);

      expect(delivered, isEmpty);
    });

    test('the same warn percent drives the clear, so no warning repeats',
        () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      final sync = buildSync(warnPercentReader: () async => 70);

      transactions = [purchase(7500)];
      await sync.sync(envelopeId);
      transactions = [purchase(7500), purchase(200)];
      await sync.sync(envelopeId);

      // A reset evaluated at 80 instead of 70 would have cleared the level at
      // 77% and warned all over again.
      expect(delivered, hasLength(1));
      verifyNever(() => envelopeRepo.setAlertLevel(envelopeId, 0));
    });

    test('a failing warn percent read falls back to the default', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(8500)];
      final sync = buildSync(
        warnPercentReader: () async => throw StateError('prefs unavailable'),
      );

      await expectLater(sync.sync(envelopeId), completes);

      expect(delivered.map((d) => d.level), [BudgetAlertLevel.nearingBudget]);
      verify(() => envelopeRepo.setAlertLevel(envelopeId, 80)).called(1);
    });

    test('syncAll evaluates every envelope it is given', () async {
      stubEnvelopeRow(allocatedMinor: 10000);
      when(() => envelopeRepo.getById(otherEnvelopeId))
          .thenAnswer((_) async => null);
      transactions = [purchase(8500)];

      await buildSync().syncAll([envelopeId, otherEnvelopeId]);

      expect(delivered, hasLength(1));
      expect(delivered.single.envelope.id, envelopeId);
    });
  });

  group('savings envelopes are never graded on spending', () {
    // The failure this whole group exists to prevent: telling the user they
    // have *overspent* their holiday fund because they finished saving into
    // it. A savings envelope reaching 100% is the goal being met.

    test('a savings envelope at 100% raises no overspent alert', () async {
      // Allocated 100.00 and every piastre of it withdrawn again, so
      // usedPercentage is exactly 100 - the figure that makes a spending
      // envelope overspent.
      stubEnvelopeRow(
        allocatedMinor: 10000,
        kind: EnvelopeKind.savings,
        targetMinor: 10000,
      );
      transactions = [purchase(10000)];

      await buildSync().sync(envelopeId);

      expect(delivered, isEmpty);
      verifyNever(() => envelopeRepo.setAlertLevel(envelopeId, 100));
    });

    test('a savings envelope well past 100% still raises nothing', () async {
      stubEnvelopeRow(
        allocatedMinor: 10000,
        kind: EnvelopeKind.savings,
        targetMinor: 10000,
      );
      transactions = [purchase(25000)];

      await buildSync().sync(envelopeId);

      expect(delivered, isEmpty);
      verifyNever(() => envelopeRepo.setAlertLevel(envelopeId, 100));
    });

    test('a savings envelope in the warning band raises nothing', () async {
      stubEnvelopeRow(
        allocatedMinor: 10000,
        kind: EnvelopeKind.savings,
        targetMinor: 10000,
      );
      transactions = [purchase(8500)];

      await buildSync().sync(envelopeId);

      expect(delivered, isEmpty);
      verifyNever(() => envelopeRepo.setAlertLevel(envelopeId, 80));
    });

    test('the same figures on a spending envelope do alert', () async {
      // The control. Without it, a mutation that broke alerts for *every*
      // envelope would pass the three tests above.
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [purchase(10000)];

      await buildSync().sync(envelopeId);

      expect(delivered.map((d) => d.level), [BudgetAlertLevel.overspent]);
    });
  });

  group('savings envelopes take money in', () {
    test('income assigned to a savings envelope counts as a contribution',
        () async {
      stubEnvelopeRow(
        allocatedMinor: 0,
        kind: EnvelopeKind.savings,
        targetMinor: 100000,
      );
      transactions = [deposit(25000)];

      await buildSync().sync(envelopeId);

      // Stored as negative spend, which is what raises savedAmount.
      final stored = verify(
        () => envelopeRepo.updateSpentAmount(envelopeId, captureAny()),
      ).captured.single as Money;
      expect(stored, Money.egp(-25000));
    });

    test('a withdrawal takes it back out again', () async {
      stubEnvelopeRow(
        allocatedMinor: 0,
        kind: EnvelopeKind.savings,
        targetMinor: 100000,
      );
      transactions = [deposit(25000), purchase(10000)];

      await buildSync().sync(envelopeId);

      final stored = verify(
        () => envelopeRepo.updateSpentAmount(envelopeId, captureAny()),
      ).captured.single as Money;
      expect(stored, Money.egp(-15000));
    });

    test('income into a spending envelope is still ignored', () async {
      // Income is not a contribution to a budget you spend down, and never
      // has been; only the savings kind changes that.
      stubEnvelopeRow(allocatedMinor: 10000);
      transactions = [deposit(25000)];

      await buildSync().sync(envelopeId);

      final stored = verify(
        () => envelopeRepo.updateSpentAmount(envelopeId, captureAny()),
      ).captured.single as Money;
      expect(stored, Money.egp(0));
    });

    test('an ignored deposit does not count', () async {
      stubEnvelopeRow(
        allocatedMinor: 0,
        kind: EnvelopeKind.savings,
        targetMinor: 100000,
      );
      transactions = [
        deposit(25000).copyWith(status: TransactionStatus.ignored),
      ];

      await buildSync().sync(envelopeId);

      final stored = verify(
        () => envelopeRepo.updateSpentAmount(envelopeId, captureAny()),
      ).captured.single as Money;
      expect(stored, Money.egp(0));
    });
  });
}
