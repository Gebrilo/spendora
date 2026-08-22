import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/budget/budget_cycle_service.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

void main() {
  late _FakePeriods periods;
  late _FakeEnvelopes envelopes;
  late _FakePreferences preferences;
  late BudgetCycleService service;

  /// A cycle running 26 July - 25 August, which is the shape this exists for.
  BudgetPeriod julyCycle() => BudgetPeriod.containing(
        DateTime(2026, 8, 1),
        firstDayOfMonth: 26,
        isCurrent: true,
      );

  setUp(() {
    periods = _FakePeriods();
    envelopes = _FakeEnvelopes();
    preferences = _FakePreferences(
      UserPreferences(firstDayOfBudgetMonth: 26, updatedAt: DateTime(2026, 7, 26)),
    );
    service = BudgetCycleService(
      periodRepository: periods,
      envelopeRepository: envelopes,
      preferencesRepository: preferences,
    );
  });

  group('ensureCurrentPeriod', () {
    test('leaves a live cycle alone', () async {
      final current = julyCycle();
      periods.store(current);
      envelopes.store(_spending(current.id, allocated: 3000, spent: 1000));

      final result = await service.ensureCurrentPeriod(now: DateTime(2026, 8, 22));

      expect(result.id, current.id);
      expect(periods.created, isEmpty);
      expect(envelopes.created, isEmpty, reason: 'nothing should be cloned');
    });

    test('advances on the cycle day, resetting spending envelopes', () async {
      final current = julyCycle();
      periods.store(current);
      envelopes.store(_spending(current.id, allocated: 3000, spent: 1000));

      final result =
          await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      expect(result.startDate, DateTime(2026, 8, 26));
      expect(result.endDate, DateTime(2026, 9, 25));
      expect(result.id, isNot(current.id));

      final carried = envelopes.created.single;
      expect(carried.budgetPeriodId, result.id);
      expect(carried.allocatedAmount.minorUnits, 3000);
      expect(carried.spentAmount.minorUnits, 0, reason: 'the budget resets');
      expect(carried.rolloverAmount.minorUnits, 0,
          reason: 'leftovers are swept, not carried');
    });

    test('sweeps every leftover into the nominated savings envelope', () async {
      final current = julyCycle();
      periods.store(current);
      final savings = _savings(current.id, saved: 5000);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 3000, spent: 2400));
      envelopes.store(_spending(current.id, allocated: 1000, spent: 250));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      // 600 left in groceries, 750 in the other, on top of 5000 already saved.
      expect(newSavings.rolloverAmount.minorUnits, 5000 + 600 + 750);
      expect(newSavings.spentAmount.minorUnits, 0);

      for (final spending in envelopes.created.where((e) => !e.isSavings)) {
        expect(spending.rolloverAmount.minorUnits, 0);
      }
    });

    test('an overspent envelope contributes nothing to the sweep', () async {
      final current = julyCycle();
      periods.store(current);
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 1000, spent: 1500));
      envelopes.store(_spending(current.id, allocated: 1000, spent: 400));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      // Only the 600 underspend is banked: one envelope's overspend does not
      // eat another's leftover.
      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits, 600);
    });

    test('a savings envelope keeps its balance and its allocation', () async {
      final current = julyCycle();
      periods.store(current);
      // 5000 carried in, plus a 500 monthly contribution, so this period's
      // balance is already 5500.
      envelopes.store(_savings(current.id, saved: 5000, allocated: 500));

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final carried = envelopes.created.single;
      // The whole balance comes across as rollover, and the allocation is
      // applied again - which is what makes a savings envelope accumulate one
      // contribution per period instead of resetting to it.
      expect(carried.rolloverAmount.minorUnits, 5500);
      expect(carried.allocatedAmount.minorUnits, 500);
      expect(carried.savedAmount.minorUnits, 6000);
    });

    test('banks nothing when no target is nominated', () async {
      final current = julyCycle();
      periods.store(current);
      envelopes.store(_spending(current.id, allocated: 3000, spent: 1000));
      envelopes.store(_savings(current.id, saved: 100));

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits, 100,
          reason: 'its own balance only - the 2000 leftover is not guessed into it');
    });

    test('ignores a target that is not a savings envelope', () async {
      final current = julyCycle();
      periods.store(current);
      final spending = _spending(current.id, allocated: 3000, spent: 1000);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: spending.id.value));
      envelopes.store(spending);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      expect(envelopes.created.single.rolloverAmount.minorUnits, 0);
    });

    test('is idempotent, so a sweep cannot run twice', () async {
      final current = julyCycle();
      periods.store(current);
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));
      envelopes.store(_spending(current.id, allocated: 3000, spent: 1000));
      envelopes.store(savings);

      final first =
          await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));
      final createdAfterFirst = envelopes.created.length;

      final second =
          await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      expect(second.id, first.id);
      expect(envelopes.created.length, createdAfterFirst,
          reason: 'the second call must clone and sweep nothing');
    });

    test('catches up across several missed cycles', () async {
      final current = julyCycle();
      periods.store(current);
      envelopes.store(_spending(current.id, allocated: 1000, spent: 0));

      // Opened again in November, three cycle boundaries later.
      final result =
          await service.ensureCurrentPeriod(now: DateTime(2026, 11, 3));

      expect(result.startDate, DateTime(2026, 10, 26));
      expect(result.endDate, DateTime(2026, 11, 25));
      expect(periods.created.length, 3);
      expect(result.containsDate(DateTime(2026, 11, 3)), isTrue);
    });

    test('re-aligning the cycle day does not sweep a live month', () async {
      // A calendar period, with the user switching to a 26th cycle mid-August.
      final calendar = BudgetPeriod.containing(
        DateTime(2026, 8, 10),
        isCurrent: true,
      );
      periods.store(calendar);
      final savings = _savings(calendar.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));
      envelopes.store(_spending(calendar.id, allocated: 3000, spent: 1000));
      envelopes.store(savings);

      final result =
          await service.ensureCurrentPeriod(now: DateTime(2026, 8, 22));

      expect(result.startDate, DateTime(2026, 7, 26));
      final movedSpending = envelopes.created.firstWhere((e) => !e.isSavings);
      expect(movedSpending.spentAmount.minorUnits, 1000,
          reason: 'the month has not ended; spending so far is not erased');
      final movedSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(movedSavings.rolloverAmount.minorUnits, 0,
          reason: 'no sweep for a month that is still running');
    });
  });
}

Envelope _spending(BudgetPeriodId periodId,
        {required int allocated, required int spent}) =>
    Envelope(
      id: EnvelopeId.generate(),
      name: 'Groceries',
      icon: 'shopping_cart',
      kind: EnvelopeKind.spending,
      budgetPeriodId: periodId,
      allocatedAmount: Money.egp(allocated),
      spentAmount: Money.egp(spent),
      rolloverMode: RolloverMode.none,
      rolloverAmount: Money.egp(0),
      createdAt: DateTime(2026, 7, 26),
      updatedAt: DateTime(2026, 7, 26),
    );

Envelope _savings(BudgetPeriodId periodId,
        {required int saved, int allocated = 0}) =>
    Envelope(
      id: EnvelopeId.generate(),
      name: 'Emergency fund',
      icon: 'savings',
      kind: EnvelopeKind.savings,
      budgetPeriodId: periodId,
      allocatedAmount: Money.egp(allocated),
      spentAmount: Money.egp(0),
      rolloverMode: RolloverMode.none,
      rolloverAmount: Money.egp(saved),
      createdAt: DateTime(2026, 7, 26),
      updatedAt: DateTime(2026, 7, 26),
    );

class _FakePeriods implements BudgetPeriodRepository {
  final List<BudgetPeriod> all = [];
  final List<BudgetPeriod> created = [];

  void store(BudgetPeriod period) => all.add(period);

  @override
  Future<BudgetPeriod> getCurrent({int firstDayOfMonth = 1}) async =>
      all.firstWhere((p) => p.isCurrent);

  @override
  Future<BudgetPeriod> create(BudgetPeriod period) async {
    created.add(period);
    all.add(period);
    return period;
  }

  @override
  Future<void> setCurrent(BudgetPeriodId id) async {
    for (var i = 0; i < all.length; i++) {
      all[i] = all[i].copyWith(isCurrent: all[i].id == id);
    }
  }

  @override
  Future<List<BudgetPeriod>> getAll() async => all;

  @override
  Future<BudgetPeriod?> getById(BudgetPeriodId id) async =>
      all.where((p) => p.id == id).firstOrNull;

  @override
  Future<BudgetPeriod?> getByDate(DateTime date) async =>
      all.where((p) => p.containsDate(date)).firstOrNull;

  @override
  Future<BudgetPeriod> createNext({int firstDayOfMonth = 1}) async {
    final current = await getCurrent(firstDayOfMonth: firstDayOfMonth);
    return create(current.next(firstDayOfMonth: firstDayOfMonth));
  }

  @override
  Stream<List<BudgetPeriod>> watchAll() => const Stream.empty();

  @override
  Stream<BudgetPeriod> watchCurrent() => const Stream.empty();
}

class _FakeEnvelopes implements EnvelopeRepository {
  final List<Envelope> all = [];
  final List<Envelope> created = [];

  void store(Envelope envelope) => all.add(envelope);

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId periodId) async =>
      all.where((e) => e.budgetPeriodId == periodId).toList();

  @override
  Future<Envelope> create(Envelope envelope) async {
    created.add(envelope);
    all.add(envelope);
    return envelope;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _FakePreferences implements UserPreferencesRepository {
  UserPreferences value;

  _FakePreferences(this.value);

  void set(UserPreferences next) => value = next;

  @override
  Future<UserPreferences> get() async => value;

  @override
  Future<UserPreferences> update(UserPreferences preferences) async =>
      value = preferences;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
