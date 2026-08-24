import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';

/// An in-memory [BudgetPeriodRepository] over a fixed list of periods.
///
/// Shared rather than redeclared per file because `EnvelopeSpendSync` now takes
/// a period repository, and nine test files construct one. Eight of them are
/// about something else entirely - alerts, foreign currency, transfers - and
/// need only a repository that answers with the period their envelopes name;
/// writing the same eight-method stub eight times would be eight places for the
/// stub to drift from the interface.
///
/// [openEnded] is the shape those eight want: no periods at all, so
/// `EnvelopeSpendSync` resolves none for the envelope and
/// [countsInEnvelopePeriod] applies every row. That is deliberately the *same*
/// answer a real dangling `budgetPeriodId` gets, so a test that says nothing
/// about periods keeps testing exactly what it did before.
///
/// [getAllCalls] is here for the query-cost tests: the whole point of the index
/// inside `EnvelopeSpendSync` is that a sweep reads this once, not once per
/// envelope.
class FakeBudgetPeriods implements BudgetPeriodRepository {
  final List<BudgetPeriod> periods;

  /// How many times [getAll] has been called.
  int getAllCalls = 0;

  FakeBudgetPeriods(this.periods);

  /// A repository holding no periods: every row counts, whatever its date.
  FakeBudgetPeriods.openEnded() : periods = const [];

  @override
  Future<List<BudgetPeriod>> getAll() async {
    getAllCalls++;
    return periods;
  }

  @override
  Future<BudgetPeriod?> getById(BudgetPeriodId id) async {
    for (final period in periods) {
      if (period.id == id) return period;
    }
    return null;
  }

  @override
  Future<BudgetPeriod?> getByDate(DateTime date) async {
    for (final period in periods) {
      if (period.containsDate(date)) return period;
    }
    return null;
  }

  @override
  Future<BudgetPeriod> getCurrent({int firstDayOfMonth = 1}) async {
    for (final period in periods) {
      if (period.isCurrent) return period;
    }
    if (periods.isNotEmpty) return periods.first;
    throw StateError('No budget period to be current');
  }

  @override
  Future<BudgetPeriod> create(BudgetPeriod period) async {
    periods.add(period);
    return period;
  }

  @override
  Future<BudgetPeriod> createNext({int firstDayOfMonth = 1}) async {
    throw UnimplementedError();
  }

  @override
  Future<void> setCurrent(BudgetPeriodId id) async {}

  @override
  Stream<List<BudgetPeriod>> watchAll() => Stream.value(periods);

  @override
  Stream<BudgetPeriod> watchCurrent() async* {
    yield await getCurrent();
  }
}
