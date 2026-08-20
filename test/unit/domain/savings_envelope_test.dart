import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// The savings/goal envelope kind.
///
/// The property under test throughout is that a savings envelope's progress
/// runs the *opposite* way to a spending envelope's: it counts up as money
/// arrives, and 100% is success rather than an overspend.
void main() {
  Envelope envelope({
    EnvelopeKind kind = EnvelopeKind.spending,
    int allocatedMinor = 0,
    int spentMinor = 0,
    int rolloverMinor = 0,
    int? targetMinor,
  }) {
    return Envelope(
      id: const EnvelopeId('env-1'),
      name: 'Holiday',
      icon: 'savings',
      kind: kind,
      targetAmount:
          targetMinor == null ? null : Money.fromMinor(targetMinor, Currency.egp),
      budgetPeriodId: const BudgetPeriodId('period-1'),
      allocatedAmount: Money.fromMinor(allocatedMinor, Currency.egp),
      spentAmount: Money.fromMinor(spentMinor, Currency.egp),
      rolloverMode: RolloverMode.all,
      rolloverAmount: Money.fromMinor(rolloverMinor, Currency.egp),
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 1),
    );
  }

  group('Envelope defaults to the spending kind', () {
    test('an envelope built without a kind is a spending envelope', () {
      final spending = envelope();

      expect(spending.kind, EnvelopeKind.spending);
      expect(spending.isSavings, isFalse);
      expect(spending.kind.usesSpendingAlerts, isTrue);
    });

    test('Envelope.create defaults to spending and refuses a stray goal', () {
      final created = Envelope.create(
        name: 'Groceries',
        icon: 'shopping_cart',
        budgetPeriodId: const BudgetPeriodId('period-1'),
        targetAmount: Money.egp(500000),
      );

      expect(created.kind, EnvelopeKind.spending);
      // A goal on a spending envelope is a figure nothing reads; it must not
      // be carried, or switching the envelope to savings later would
      // resurrect a target the user never set for it.
      expect(created.targetAmount, isNull);
      expect(created.hasGoal, isFalse);
    });

    test('Envelope.create keeps the goal for a savings envelope', () {
      final created = Envelope.create(
        name: 'Holiday',
        icon: 'savings',
        budgetPeriodId: const BudgetPeriodId('period-1'),
        kind: EnvelopeKind.savings,
        targetAmount: Money.egp(500000),
      );

      expect(created.kind, EnvelopeKind.savings);
      expect(created.targetAmount, Money.egp(500000));
    });
  });

  group('savings progress counts up towards the goal', () {
    test('savedAmount is what went in less what came back out', () {
      final holiday = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 30000,
        rolloverMinor: 20000,
        spentMinor: 5000,
        targetMinor: 100000,
      );

      expect(holiday.savedAmount, Money.egp(45000));
    });

    test('goalPercentage measures the saved amount against the target', () {
      final holiday = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 25000,
        targetMinor: 100000,
      );

      expect(holiday.goalPercentage, 25);
      expect(holiday.isGoalReached, isFalse);
      expect(holiday.remainingToGoal, Money.egp(75000));
    });

    test('reaching the target is success, not an overspend', () {
      final holiday = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 100000,
        targetMinor: 100000,
      );

      expect(holiday.goalPercentage, 100);
      expect(holiday.isGoalReached, isTrue);
      expect(holiday.remainingToGoal, Money.egp(0));
      // Nothing has been taken out, so nothing has been "used".
      expect(holiday.usedPercentage, 0);
      expect(holiday.isOverspent, isFalse);
    });

    test('saving past the target does not clamp the percentage', () {
      final holiday = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 150000,
        targetMinor: 100000,
      );

      expect(holiday.goalPercentage, 150);
      expect(holiday.isGoalReached, isTrue);
      expect(holiday.remainingToGoal, Money.egp(0));
    });

    test('a savings envelope with no target reports no progress', () {
      final pot = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 50000,
      );

      expect(pot.hasGoal, isFalse);
      expect(pot.goalPercentage, 0);
      expect(pot.isGoalReached, isFalse);
      expect(pot.remainingToGoal, Money.egp(0));
    });

    test('a zero target is treated as no target rather than dividing by it', () {
      final pot = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 50000,
        targetMinor: 0,
      );

      expect(pot.hasGoal, isFalse);
      expect(pot.goalPercentage, 0);
      // Saving 500 against a goal of nothing is not a goal met.
      expect(pot.isGoalReached, isFalse);
    });

    test('a spending envelope never reports goal progress', () {
      final groceries = envelope(allocatedMinor: 100000, spentMinor: 50000);

      expect(groceries.hasGoal, isFalse);
      expect(groceries.goalPercentage, 0);
      expect(groceries.usedPercentage, 50);
    });
  });

  group('copyWith', () {
    test('switching to savings keeps a goal set at the same time', () {
      final switched = envelope(allocatedMinor: 10000).copyWith(
        kind: EnvelopeKind.savings,
        targetAmount: Money.egp(100000),
      );

      expect(switched.kind, EnvelopeKind.savings);
      expect(switched.targetAmount, Money.egp(100000));
    });

    test('switching back to spending drops the goal', () {
      final saver = envelope(
        kind: EnvelopeKind.savings,
        allocatedMinor: 10000,
        targetMinor: 100000,
      );

      final asSpending = saver.copyWith(kind: EnvelopeKind.spending);

      // Left behind, the stale target would reappear the moment the envelope
      // was switched back to savings.
      expect(asSpending.targetAmount, isNull);
      expect(asSpending.hasGoal, isFalse);
    });
  });

  group('EnvelopeKind', () {
    test('only the spending kind is measured against budget thresholds', () {
      expect(EnvelopeKind.spending.usesSpendingAlerts, isTrue);
      expect(EnvelopeKind.savings.usesSpendingAlerts, isFalse);
    });

    test('fromName round-trips every kind', () {
      for (final kind in EnvelopeKind.values) {
        expect(EnvelopeKind.fromName(kind.name), kind);
      }
    });

    test('an unknown or missing stored kind falls back to spending', () {
      // A hand-edited row, or one written by a newer build, must degrade to
      // the original behaviour rather than throw on every envelope read.
      expect(EnvelopeKind.fromName('goal'), EnvelopeKind.spending);
      expect(EnvelopeKind.fromName(''), EnvelopeKind.spending);
      expect(EnvelopeKind.fromName(null), EnvelopeKind.spending);
    });
  });
}
