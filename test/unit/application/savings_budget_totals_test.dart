import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// What the Home screen's headline figures count.
///
/// The three budget totals answer "how much have I got left to spend this
/// month?". Money deliberately put aside in a savings envelope is not part of
/// that answer: counting it would overstate what the user can safely spend by
/// exactly the amount they were trying to protect, which is the opposite of
/// what setting a goal is for.
void main() {
  Envelope envelope({
    required String id,
    EnvelopeKind kind = EnvelopeKind.spending,
    required int allocatedMinor,
    int spentMinor = 0,
    int? targetMinor,
  }) {
    return Envelope(
      id: EnvelopeId(id),
      name: id,
      icon: 'savings',
      kind: kind,
      targetAmount:
          targetMinor == null ? null : Money.fromMinor(targetMinor, Currency.egp),
      budgetPeriodId: const BudgetPeriodId('period-1'),
      allocatedAmount: Money.fromMinor(allocatedMinor, Currency.egp),
      spentAmount: Money.fromMinor(spentMinor, Currency.egp),
      rolloverMode: RolloverMode.none,
      rolloverAmount: Money.zero(Currency.egp),
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 1),
    );
  }

  /// A container whose current envelopes are exactly [envelopes].
  Future<ProviderContainer> containerWith(List<Envelope> envelopes) async {
    final container = ProviderContainer(
      overrides: [
        currentEnvelopesProvider.overrideWith((ref) async => envelopes),
      ],
    );
    addTearDown(container.dispose);
    // The totals read the async value synchronously, so it has to have
    // resolved before they are read.
    await container.read(currentEnvelopesProvider.future);
    return container;
  }

  group('budget totals exclude savings envelopes', () {
    late List<Envelope> mixed;

    setUp(() {
      mixed = [
        envelope(id: 'groceries', allocatedMinor: 100000, spentMinor: 40000),
        envelope(id: 'fuel', allocatedMinor: 50000, spentMinor: 10000),
        envelope(
          id: 'holiday',
          kind: EnvelopeKind.savings,
          allocatedMinor: 300000,
          targetMinor: 500000,
        ),
      ];
    });

    test('allocated counts only the spending envelopes', () async {
      final container = await containerWith(mixed);

      // 1000 + 500, not 1000 + 500 + 3000.
      expect(container.read(totalAllocatedProvider), Money.egp(150000));
    });

    test('available counts only the spending envelopes', () async {
      final container = await containerWith(mixed);

      // The number the Home screen presents as money left to spend.
      expect(container.read(totalAvailableProvider), Money.egp(100000));
    });

    test('spent counts only the spending envelopes', () async {
      final container = await containerWith(mixed);

      expect(container.read(totalSpentProvider), Money.egp(50000));
    });

    test('a withdrawal from savings is not the month\'s spending', () async {
      final container = await containerWith([
        envelope(id: 'groceries', allocatedMinor: 100000, spentMinor: 40000),
        envelope(
          id: 'holiday',
          kind: EnvelopeKind.savings,
          allocatedMinor: 300000,
          spentMinor: 250000,
          targetMinor: 500000,
        ),
      ]);

      expect(container.read(totalSpentProvider), Money.egp(40000));
    });

    test('savings are reported separately rather than lost', () async {
      final container = await containerWith(mixed);

      expect(container.read(totalSavedProvider), Money.egp(300000));
    });

    test('a budget of savings envelopes alone totals zero, not an error',
        () async {
      final container = await containerWith([
        envelope(
          id: 'holiday',
          kind: EnvelopeKind.savings,
          allocatedMinor: 300000,
          targetMinor: 500000,
        ),
      ]);

      expect(container.read(totalAllocatedProvider), Money.zeroEgp);
      expect(container.read(totalAvailableProvider), Money.zeroEgp);
      expect(container.read(totalSpentProvider), Money.zeroEgp);
      expect(container.read(totalSavedProvider), Money.egp(300000));
    });

    test('with no savings envelopes the totals are unchanged', () async {
      // The regression guard: the ordinary budget must total exactly as it
      // did before savings envelopes existed.
      final container = await containerWith([
        envelope(id: 'groceries', allocatedMinor: 100000, spentMinor: 40000),
        envelope(id: 'fuel', allocatedMinor: 50000, spentMinor: 10000),
      ]);

      expect(container.read(totalAllocatedProvider), Money.egp(150000));
      expect(container.read(totalSpentProvider), Money.egp(50000));
      expect(container.read(totalAvailableProvider), Money.egp(100000));
      expect(container.read(totalSavedProvider), Money.zeroEgp);
    });
  });
}
