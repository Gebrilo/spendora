import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/budget/budget_cycle_service.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

void main() {
  late _FakePeriods periods;
  late _FakeEnvelopes envelopes;
  late _FakePreferences preferences;
  late _FakeAccounts accounts;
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
    // One EGP account holding nothing, so every test that says nothing about
    // accounts sees a pool of `0 - envelopes`, which is zero or negative and
    // therefore banks nothing. The tests below that care about the pool set
    // their own balance. An *empty* list would be wrong as a default: that is
    // the "no accounts on file" case, which means the pool is unknown, and it
    // has a test of its own.
    accounts = _FakeAccounts([_account(0)]);
    service = BudgetCycleService(
      periodRepository: periods,
      envelopeRepository: envelopes,
      preferencesRepository: preferences,
      accountRepository: accounts,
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

  /// The other half of the sweep: money that was never put in an envelope at
  /// all.
  ///
  /// The leftover loop above banks what each envelope did not spend. This banks
  /// `accounts - envelopes` - the pool Home calls *Left to budget* - so that
  /// after a close every pound in the accounts is claimed by something.
  ///
  /// The figure comes from `deriveUnallocatedMoney`, the same function Home
  /// reads, and it is computed over the *archive-inclusive* list the leftover
  /// loop iterates. Passing the active list instead double-counts every
  /// archived envelope, which is what the last two tests here are for.
  group('the unallocated pool', () {
    test('is banked alongside the leftovers', () async {
      // The user's own example. A salary of 20,000 arrives, 8,000 goes to fuel
      // and 6,000 to bills, leaving 6,000 that was never given a job. They
      // spend 6,800 of fuel and 5,600 of bills, so the bank holds
      // 20,000 - 12,400 = 7,600 when the cycle ends.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(7600)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 8000, spent: 6800));
      envelopes.store(_spending(current.id, allocated: 6000, spent: 5600));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      // 1,200 + 400 of leftovers, plus the 6,000 nobody budgeted. The total is
      // the whole account balance, which is the point: every pound the user
      // holds ends the cycle claimed by something.
      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits, 7600);
    });

    test('an unknown pool banks the leftovers and nothing more', () async {
      // No account on file, so `accounts - envelopes` has no left-hand side.
      // That is "not known", not "nothing", and it is never coalesced to zero -
      // but it is also not a reason to invent a figure, so the leftovers go on
      // being swept by themselves.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = const [];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 8000, spent: 6800));
      envelopes.store(_spending(current.id, allocated: 6000, spent: 5600));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits, 1200 + 400);
    });

    test('an over-allocated pool contributes nothing', () async {
      // The envelopes promise 3,000 against 1,000 in the bank, so the pool is
      // -1,500. Sweeping a negative would pull money back *out* of savings,
      // which is a second behaviour nobody asked for; the leftover half of the
      // sweep already refuses to net a negative off, and so does this.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(1000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 3000, spent: 500));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits, 2500,
          reason: 'the 2,500 leftover only - the pool is negative');
    });

    test('an overspent envelope does not inflate the pool either', () async {
      // The pool's half of the same rule the leftover loop follows. Fuel is 200
      // in the red, so `availableAmount` is -200, and subtracting a negative
      // would *add* to `accounts - envelopes`: an unclamped pool of 1,000 on
      // top of the 200 leftover banks 1,200 out of a 1,000 account, and the
      // next cycle opens 200 short. `deriveUnallocatedMoney` clamps each
      // envelope's contribution at zero, so the pool is 800 and the total is
      // exactly what the bank holds.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(1000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 500, spent: 700));
      envelopes.store(
          _spending(current.id, allocated: 300, spent: 100, name: 'Bills'));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits,
          accounts.accounts.single.currentBalance.minorUnits,
          reason: 'an overspend must not conjure money into savings');
    });

    test('is read from the closing cycle, before the envelopes reset',
        () async {
      // Groceries spent its whole 1,000 allocation, so it has no leftover, and
      // 1,000 is still in the bank because the salary was larger than the
      // budget. The pool is that 1,000.
      //
      // Order is the whole test. Read after the reset, the clone shows
      // allocated 1,000 / spent 0 / available 1,000, and `accounts -
      // envelopes` collapses to zero: a fresh cycle promises its entire budget
      // before any salary has arrived, so the pool computed there is
      // meaningless and usually deeply negative.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(1000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 1000, spent: 1000));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.minorUnits, 1000,
          reason: 'read after the reset this would bank 0');
    });

    test('is banked once across three cycles, not once per boundary', () async {
      // Three cycles lived through one at a time - three separate launches -
      // and the target is nominated once, at the start, exactly as a user would
      // do it. Each call re-reads preferences from the repository, so this is
      // the half of the re-pointing fix that proves the new id was *persisted*
      // rather than merely threaded through one call; the catch-up test below
      // proves the other half.
      //
      // Nothing marks the pool as spent. It does not need to: once the first
      // close has put it in savings, the savings envelope's own balance is part
      // of `envelopes`, so the second boundary computes a *negative* pool and
      // the negative rule keeps it out. The "once" falls out of the arithmetic
      // rather than out of a flag.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));
      envelopes.store(_spending(current.id, allocated: 1000, spent: 0));
      envelopes.store(savings);

      final banked = <int>[];
      for (final day in [
        DateTime(2026, 8, 26),
        DateTime(2026, 9, 26),
        DateTime(2026, 10, 26),
      ]) {
        await service.ensureCurrentPeriod(now: day);
        final newSavings = envelopes.created.lastWhere((e) => e.isSavings);
        banked.add(newSavings.rolloverAmount.minorUnits);
        expect(preferences.value.sweepTargetEnvelopeId, newSavings.id.value,
            reason: 'the close must leave the preference on the envelope it '
                'just created, or the next launch sweeps into nothing');
      }

      // 9,000 of pool plus a 1,000 leftover at the first boundary; a 1,000
      // leftover and nothing else at each of the next two.
      expect(banked, [10000, 11000, 12000]);
    });

    test('three missed cycles bank the pool once, not three times', () async {
      // The same money, reached through the catch-up loop inside a single call
      // instead of three launches. This is the half of the re-pointing fix that
      // proves the new id is threaded from one pass of the loop to the next:
      // the loop used to hand every pass the id it read from preferences before
      // it started, so from the second boundary on the target named an envelope
      // that no longer existed and nothing at all was banked.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));
      envelopes.store(_spending(current.id, allocated: 1000, spent: 0));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 11, 3));

      expect(periods.created.length, 3);
      final banked = envelopes.created
          .where((e) => e.isSavings)
          .map((e) => e.rolloverAmount.minorUnits)
          .toList();
      // Boundary 1: a 1,000 leftover and the 9,000 pool -> 10,000.
      // Boundary 2: savings now holds 10,000, so the pool is
      //   10,000 - (1,000 + 10,000) = -1,000 and is refused; the 1,000 leftover
      //   goes in alone -> 11,000.
      // Boundary 3: the pool is -2,000 and refused again -> 12,000.
      //
      // The climb of 1,000 a boundary is the leftover. The pool arrives once,
      // and the reason the later boundaries refuse it is the negative rule -
      // not, as it used to be, a lost target id silently banking nothing.
      expect(banked, [10000, 11000, 12000]);
      expect(preferences.value.sweepTargetEnvelopeId,
          envelopes.created.lastWhere((e) => e.isSavings).id.value);
    });

    test('an unresolved target is left alone, not cleared and not guessed',
        () async {
      // The close re-points the preference at the envelope it just cloned, and
      // that must not turn into a licence to write when there was nothing to
      // follow. With no target nominated, nothing is resolved, nothing is
      // banked, and nothing is written - a stored null stays null rather than
      // becoming some savings envelope the user never chose.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      envelopes.store(_spending(current.id, allocated: 1000, spent: 0));
      envelopes.store(_savings(current.id, saved: 0));

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      expect(preferences.value.sweepTargetEnvelopeId, isNull);
      expect(preferences.updates, 0,
          reason: 'no target was followed, so there is nothing to record');
    });

    test('a target that resolves to nothing keeps its stored id', () async {
      // The other way `_resolveSweepTarget` answers null: the id names a
      // spending envelope. The sweep is skipped, as it always was, and the
      // preference is left exactly as the user set it. Clearing it here would
      // quietly discard a setting on the strength of one bad close.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      final spending = _spending(current.id, allocated: 1000, spent: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: spending.id.value));
      envelopes.store(spending);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      expect(preferences.value.sweepTargetEnvelopeId, spending.id.value);
      expect(preferences.updates, 0);
    });

    test('re-pointing the target does not revert a setting changed mid-close',
        () async {
      // `UserPreferencesRepository.update` writes the whole row from an
      // entity, so what the service holds when it writes decides the fate of
      // every *other* column. `ensureCurrentPeriod` reads preferences at the
      // top; a close finishes many round-trips later. If the re-point wrote
      // from that opening snapshot, anything the user changed in between would
      // be silently put back — and the moment this runs is app-open on the
      // cycle day, so the report would be "opening the app reverted my
      // settings".
      //
      // `_repointSweepTarget` re-reads immediately before writing, which
      // narrows the window to that one call. This test is what stops the
      // re-read being tidied away: the doc alone cannot fail.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value.copyWith(
        sweepTargetEnvelopeId: savings.id.value,
        scanLookbackDays: 30,
        displayName: 'Abdelrhman',
      ));
      envelopes.store(savings);
      envelopes.store(_spending(current.id, allocated: 1000, spent: 0));

      // The settings screen writes between the opening read and the close.
      preferences.onNextGet = () => preferences.set(
            preferences.value.copyWith(scanLookbackDays: 365),
          );

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      expect(preferences.value.scanLookbackDays, 365,
          reason: 'the mid-close write must survive the re-point');
      expect(preferences.value.displayName, 'Abdelrhman');
      expect(
        preferences.value.sweepTargetEnvelopeId,
        isNot(savings.id.value),
        reason: 'and the re-point itself must still have happened',
      );
    });

    test('re-cutting the cycle day carries the sweep target with it', () async {
      // `_moveEnvelopes` clones too, and `_clone` generates a fresh id whatever
      // path it is on, so the mid-period re-cut lost the target just as a close
      // did. Nothing is swept here - the month has not ended - but the
      // preference still has to follow its envelope across, or changing the
      // cycle day would silently kill every sweep from then on.
      final calendar = BudgetPeriod.containing(
        DateTime(2026, 8, 10),
        isCurrent: true,
      );
      periods.store(calendar);
      final savings = _savings(calendar.id, saved: 300);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));
      envelopes.store(_spending(calendar.id, allocated: 3000, spent: 1000));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 22));

      final moved = envelopes.created.firstWhere((e) => e.isSavings);
      expect(moved.id.value, isNot(savings.id.value),
          reason: 'the clone really does get a new id');
      expect(preferences.value.sweepTargetEnvelopeId, moved.id.value);
    });

    test('a sweep after a re-cut still finds its target', () async {
      // The re-point above, proved by the money rather than by the id: re-cut
      // the cycle day in mid-August, then run on to the end of the new period
      // and check the leftovers and the pool actually land.
      final calendar = BudgetPeriod.containing(
        DateTime(2026, 8, 10),
        isCurrent: true,
      );
      periods.store(calendar);
      accounts.accounts = [_account(5000)];
      final savings = _savings(calendar.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));
      envelopes.store(_spending(calendar.id, allocated: 3000, spent: 1000));
      envelopes.store(savings);

      // Re-cut to the 26th cycle: 26 July - 25 August, envelopes untouched.
      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 22));
      // Then the cycle actually ends.
      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      // 2,000 left in groceries, and a pool of 5,000 - 2,000 = 3,000.
      final swept = envelopes.created.lastWhere((e) => e.isSavings);
      expect(swept.rolloverAmount.minorUnits,
          accounts.accounts.single.currentBalance.minorUnits);
    });

    test('a non-EGP period skips the pool but still sweeps its leftovers',
        () async {
      // `deriveUnallocatedMoney` answers in EGP by construction - it sums EGP
      // accounts only - while this period's money is USD. Adding the two would
      // either throw out of `Money`'s operators, aborting a rollover halfway
      // through, or silently add piastres to cents. The pool term is skipped
      // instead; the leftovers, which are already in the period's own currency,
      // are swept as usual.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(5000)];
      final savings = _savings(current.id, saved: 0, currency: Currency.usd);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id,
          allocated: 3000, spent: 1000, currency: Currency.usd));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      expect(newSavings.rolloverAmount.currency, Currency.usd);
      expect(newSavings.rolloverAmount.minorUnits, 2000,
          reason: 'the USD leftover only; the EGP account is not added in');
    });

    test('an archived spending envelope is subtracted, not counted twice',
        () async {
      // `EnvelopeRepository.archive` sets a flag and nothing else, so an
      // archived envelope keeps its allocation, rollover and spend, and that
      // balance is still inside the account balance. The leftover loop sweeps
      // it - it iterates the archive-inclusive list - so the pool must subtract
      // it from the same list. Computed over `getActiveByBudgetPeriod` the pool
      // would be 8,000 rather than 7,000, and the archived 1,000 would be
      // banked twice.
      //
      // The active envelope is here on purpose: with only an archived one, an
      // implementation that passed the archived-only list would reach the same
      // total and pass without deserving to.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      final savings = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: savings.id.value));

      envelopes.store(_spending(current.id, allocated: 2000, spent: 0));
      envelopes.store(_spending(current.id,
          allocated: 1000, spent: 0, archived: true, name: 'Old hobby'));
      envelopes.store(savings);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newSavings = envelopes.created.firstWhere((e) => e.isSavings);
      // 3,000 of leftovers plus a 7,000 pool. Equal to the account balance:
      // every pound in the accounts ends the cycle claimed by something, and
      // no pound is claimed twice.
      expect(newSavings.rolloverAmount.minorUnits,
          accounts.accounts.single.currentBalance.minorUnits);

      // The total above proves the sum; this proves the money is not also
      // sitting somewhere else. Both spending clones start the new cycle empty,
      // the archived one included.
      for (final spending in envelopes.created.where((e) => !e.isSavings)) {
        expect(spending.rolloverAmount.minorUnits, 0,
            reason: '${spending.name} should carry nothing forward');
      }
    });

    test('an archived savings envelope is subtracted, not counted twice',
        () async {
      // A different mechanism reaching the same bug, and nothing in the test
      // above touches it. The leftover loop skips savings envelopes entirely,
      // and `_resolveSweepTarget` refuses an archived target - so an archived
      // savings envelope is swept by neither half, while quietly carrying its
      // own 4,000 into the next cycle.
      //
      // Over the archive-inclusive list the pool is 10,000 - 4,000 = 6,000, and
      // 6,000 banked plus 4,000 carried is the 10,000 the account holds. Over
      // the active list the pool is the whole 10,000, which is banked *and*
      // carried: 14,000 out of a 10,000 account.
      final current = julyCycle();
      periods.store(current);
      accounts.accounts = [_account(10000)];
      final target = _savings(current.id, saved: 0);
      preferences.set(preferences.value
          .copyWith(sweepTargetEnvelopeId: target.id.value));

      envelopes.store(_savings(current.id,
          saved: 4000, archived: true, name: 'Closed holiday fund'));
      envelopes.store(target);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final newTarget =
          envelopes.created.firstWhere((e) => !e.isArchived && e.isSavings);
      final newArchived = envelopes.created.firstWhere((e) => e.isArchived);

      expect(newArchived.rolloverAmount.minorUnits, 4000,
          reason: 'archiving does not empty an envelope');
      expect(newTarget.rolloverAmount.minorUnits, 6000,
          reason: 'the pool is what the account holds beyond the archived 4,000');
      expect(
        newTarget.rolloverAmount.minorUnits +
            newArchived.rolloverAmount.minorUnits,
        accounts.accounts.single.currentBalance.minorUnits,
        reason: 'the next cycle must open holding exactly what the bank holds',
      );
    });
  });
}

Envelope _spending(
  BudgetPeriodId periodId, {
  required int allocated,
  required int spent,
  bool archived = false,
  Currency currency = Currency.egp,
  String name = 'Groceries',
}) =>
    Envelope(
      id: EnvelopeId.generate(),
      name: name,
      icon: 'shopping_cart',
      kind: EnvelopeKind.spending,
      budgetPeriodId: periodId,
      allocatedAmount: Money.fromMinor(allocated, currency),
      spentAmount: Money.fromMinor(spent, currency),
      rolloverMode: RolloverMode.none,
      rolloverAmount: Money.fromMinor(0, currency),
      isArchived: archived,
      createdAt: DateTime(2026, 7, 26),
      updatedAt: DateTime(2026, 7, 26),
    );

Envelope _savings(
  BudgetPeriodId periodId, {
  required int saved,
  int allocated = 0,
  bool archived = false,
  Currency currency = Currency.egp,
  String name = 'Emergency fund',
}) =>
    Envelope(
      id: EnvelopeId.generate(),
      name: name,
      icon: 'savings',
      kind: EnvelopeKind.savings,
      budgetPeriodId: periodId,
      allocatedAmount: Money.fromMinor(allocated, currency),
      spentAmount: Money.fromMinor(0, currency),
      rolloverMode: RolloverMode.none,
      rolloverAmount: Money.fromMinor(saved, currency),
      isArchived: archived,
      createdAt: DateTime(2026, 7, 26),
      updatedAt: DateTime(2026, 7, 26),
    );

/// An active account holding [balanceMinor], which is what the pool is summed
/// from.
Account _account(int balanceMinor, {Currency currency = Currency.egp}) =>
    Account(
      id: AccountId('cib-$balanceMinor-${currency.code}'),
      name: 'CIB',
      type: AccountType.bank,
      accountClass: AccountClass.asset,
      currentBalance: Money.fromMinor(balanceMinor, currency),
      openingBalance: Money.fromMinor(0, currency),
      currency: currency,
      isActive: true,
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

  /// Implemented although the service must never use it for the sweep, so that
  /// swapping the pool over to it fails on an amount rather than on a
  /// `noSuchMethod` throw. The archived-envelope tests exist to catch exactly
  /// that swap, and they should catch it by reporting the wrong money.
  @override
  Future<List<Envelope>> getActiveByBudgetPeriod(
    BudgetPeriodId periodId,
  ) async =>
      all
          .where((e) => e.budgetPeriodId == periodId && !e.isArchived)
          .toList();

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

class _FakeAccounts implements AccountRepository {
  List<Account> accounts;

  _FakeAccounts(this.accounts);

  @override
  Future<List<Account>> getActive() async => accounts;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _FakePreferences implements UserPreferencesRepository {
  UserPreferences value;

  /// Counts writes, so a test can say "and nothing was written" rather than
  /// only "the value did not change" - the two differ when a write happens to
  /// store the same thing back.
  int updates = 0;

  _FakePreferences(this.value);

  /// Seeds the fixture. Not a write: [updates] is left alone.
  void set(UserPreferences next) => value = next;

  /// Runs once, after the next [get] has handed back its answer.
  ///
  /// Stands in for a settings screen writing while a close is in progress.
  /// `ensureCurrentPeriod` reads preferences at the top and a close finishes
  /// many round-trips later, so the two really can interleave — and
  /// `update` writes the whole row from an entity, so a service holding the
  /// stale snapshot would put every other column back as it was.
  void Function()? onNextGet;

  @override
  Future<UserPreferences> get() async {
    final answer = value;
    final hook = onNextGet;
    if (hook != null) {
      onNextGet = null;
      hook();
    }
    return answer;
  }

  @override
  Future<UserPreferences> update(UserPreferences preferences) async {
    updates++;
    return value = preferences;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
