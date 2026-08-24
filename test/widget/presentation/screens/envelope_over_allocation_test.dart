import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_providers.dart';
import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/providers/envelope_actions.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/envelopes/envelope_form_screen.dart';

/// Budgeting money that is not there.
///
/// **What these tests prove:** that the form says what an allocation leaves
/// behind while it is being typed, that allocating past the unallocated pool
/// asks before it happens, that cancelling creates nothing and confirming goes
/// ahead - a warning, not a refusal, because the user knows about salaries and
/// cash this app cannot see - and that editing an envelope without raising its
/// allocation is not warned about.
///
/// **What they do not prove:** the pool arithmetic. That is
/// `unallocated_money_test.dart`; here the accounts and envelopes are fixed so
/// the pool is a known number and the form is the only thing under test.
class _RecordingEnvelopeActions implements EnvelopeActions {
  final List<Money> created = <Money>[];
  final List<Money> updated = <Money>[];

  @override
  Future<Envelope> create({
    required String name,
    required String icon,
    required Money allocatedAmount,
    EnvelopeKind kind = EnvelopeKind.spending,
    Money? targetAmount,
    RolloverMode rolloverMode = RolloverMode.positiveOnly,
  }) async {
    created.add(allocatedAmount);
    return Envelope.create(
      name: name,
      icon: icon,
      budgetPeriodId: const BudgetPeriodId('period'),
      allocatedAmount: allocatedAmount,
    );
  }

  @override
  Future<Envelope> update(
    Envelope envelope, {
    String? name,
    String? icon,
    Money? allocatedAmount,
    EnvelopeKind? kind,
    Money? targetAmount,
    RolloverMode? rolloverMode,
  }) async {
    updated.add(allocatedAmount ?? envelope.allocatedAmount);
    return envelope;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final _now = DateTime(2026, 8, 26);

Account _account(int balanceMinor) => Account(
      id: const AccountId('cib'),
      name: 'CIB Current',
      type: AccountType.bank,
      accountClass: AccountClass.asset,
      currentBalance: Money.egp(balanceMinor),
      openingBalance: Money.egp(balanceMinor),
      currency: Currency.egp,
      createdAt: _now,
      updatedAt: _now,
    );

Envelope _envelope(String id, int allocatedMinor) => Envelope(
      id: EnvelopeId(id),
      name: id,
      icon: 'wallet',
      budgetPeriodId: const BudgetPeriodId('period'),
      allocatedAmount: Money.egp(allocatedMinor),
      spentAmount: Money.zeroEgp,
      rolloverMode: RolloverMode.positiveOnly,
      rolloverAmount: Money.zeroEgp,
      createdAt: _now,
      updatedAt: _now,
    );

void main() {
  late _RecordingEnvelopeActions actions;

  Future<void> pumpForm(
    WidgetTester tester, {
    required List<Account> accounts,
    required List<Envelope> envelopes,
    Envelope? editing,
  }) async {
    actions = _RecordingEnvelopeActions();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          envelopeActionsProvider.overrideWithValue(actions),
          activeAccountsProvider.overrideWith((ref) async => accounts),
          currentEnvelopesProvider.overrideWith((ref) async => envelopes),
        ],
        child: MaterialApp(home: EnvelopeFormScreen(envelope: editing)),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Fills the form in and presses Create (or Save).
  Future<void> submit(
    WidgetTester tester, {
    required String name,
    required String amount,
    bool editing = false,
  }) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), name);
    await tester.enterText(
      find.byType(TextFormField).at(1),
      amount,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(editing ? 'Save' : 'Create'));
    await tester.pumpAndSettle();
  }

  group('EnvelopeFormScreen allocation helper', () {
    testWidgets('reports what is not in an envelope yet', (tester) async {
      // 20,000 held, 10,000 already budgeted.
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [_envelope('fuel', 1000000)],
      );

      expect(find.text('E£ 10,000.00 not in an envelope yet'), findsOneWidget);
    });

    testWidgets('reports what this allocation would leave, as it is typed',
        (tester) async {
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: const [],
      );

      await tester.enterText(find.byType(TextFormField).at(1), '15000');
      await tester.pumpAndSettle();

      expect(find.text('Leaves E£ 5,000.00 unallocated'), findsOneWidget);
    });

    testWidgets('warns in the field before the dialog is ever reached',
        (tester) async {
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: const [],
      );

      await tester.enterText(find.byType(TextFormField).at(1), '25000');
      await tester.pumpAndSettle();

      expect(
        find.text('Over-allocates your budget by E£ 5,000.00'),
        findsOneWidget,
      );
    });

    testWidgets('says nothing at all with no account on file', (tester) async {
      // The bank step is skippable. With no account this app does not know what
      // the user holds, and a limit it invented would be worse than silence.
      await pumpForm(tester, accounts: const [], envelopes: const []);

      expect(find.textContaining('not in an envelope yet'), findsNothing);
      expect(find.textContaining('unallocated'), findsNothing);
    });
  });

  group('EnvelopeFormScreen over-allocation warning', () {
    testWidgets('an envelope inside the budget is created without a dialog',
        (tester) async {
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: const [],
      );

      await submit(tester, name: 'Fuel', amount: '10000');

      expect(find.byKey(EnvelopeFormScreen.overAllocationDialogKey),
          findsNothing);
      expect(actions.created, [Money.egp(1000000)]);
    });

    testWidgets('a third envelope with nothing left to fund it is questioned',
        (tester) async {
      // The user's own case: 20,000 salary, two 10,000 envelopes, then a third.
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [
          _envelope('fuel', 1000000),
          _envelope('bills', 1000000),
        ],
      );

      await submit(tester, name: 'Dining', amount: '5000');

      expect(
        find.byKey(EnvelopeFormScreen.overAllocationDialogKey),
        findsOneWidget,
      );
      expect(find.text('Nothing left to budget'), findsOneWidget);
      // The three figures the dialog exists to show, and the shortfall is the
      // whole allocation because the pool is empty.
      expect(find.text('Unallocated'), findsOneWidget);
      expect(find.text('E£ 0.00'), findsOneWidget);
      expect(find.text('Over-allocated'), findsOneWidget);
      expect(find.text('E£ 5,000.00'), findsNWidgets(2));
      // Not created yet.
      expect(actions.created, isEmpty);
    });

    testWidgets('overshooting a pool that still has money in it is named '
        'differently', (tester) async {
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [_envelope('fuel', 1800000)],
      );

      await submit(tester, name: 'Bills', amount: '5000');

      expect(find.text('More than you have left'), findsOneWidget);
      // 2,000 left, 5,000 asked for.
      expect(find.text('E£ 3,000.00'), findsOneWidget);
    });

    testWidgets('cancelling creates nothing', (tester) async {
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [_envelope('fuel', 2000000)],
      );

      await submit(tester, name: 'Dining', amount: '5000');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(actions.created, isEmpty);
      // And the form is still there to lower the amount in.
      expect(find.text('New Envelope'), findsOneWidget);
    });

    testWidgets('confirming creates it anyway', (tester) async {
      // A warning, not a refusal: a salary landing tomorrow, or cash in a
      // drawer, are things this app has no way to know about.
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [_envelope('fuel', 2000000)],
      );

      await submit(tester, name: 'Dining', amount: '5000');
      await tester.tap(find.text('Create anyway'));
      await tester.pumpAndSettle();

      expect(actions.created, [Money.egp(500000)]);
    });

    testWidgets('with no account on file nothing is questioned',
        (tester) async {
      await pumpForm(tester, accounts: const [], envelopes: const []);

      await submit(tester, name: 'Fuel', amount: '10000');

      expect(
        find.byKey(EnvelopeFormScreen.overAllocationDialogKey),
        findsNothing,
      );
      expect(actions.created, [Money.egp(1000000)]);
    });
  });

  group('EnvelopeFormScreen editing an existing envelope', () {
    testWidgets('saving an unchanged allocation is not an over-allocation',
        (tester) async {
      // The envelope's own allocation is already counted in the pool, so
      // re-saving it claims nothing new. Without that term every edit of a
      // fully-budgeted envelope would raise a dialog.
      final fuel = _envelope('fuel', 2000000);
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [fuel],
        editing: fuel,
      );

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(EnvelopeFormScreen.overAllocationDialogKey),
        findsNothing,
      );
      expect(actions.updated, [Money.egp(2000000)]);
    });

    testWidgets('raising the allocation past the pool is questioned',
        (tester) async {
      final fuel = _envelope('fuel', 2000000);
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [fuel],
        editing: fuel,
      );

      await submit(tester, name: 'Fuel', amount: '25000', editing: true);

      expect(
        find.byKey(EnvelopeFormScreen.overAllocationDialogKey),
        findsOneWidget,
      );
      // The wording follows the action being confirmed.
      expect(find.text('Save anyway'), findsOneWidget);
      expect(actions.updated, isEmpty);
    });

    testWidgets('lowering it is not', (tester) async {
      final fuel = _envelope('fuel', 2000000);
      await pumpForm(
        tester,
        accounts: [_account(2000000)],
        envelopes: [fuel],
        editing: fuel,
      );

      await submit(tester, name: 'Fuel', amount: '8000', editing: true);

      expect(
        find.byKey(EnvelopeFormScreen.overAllocationDialogKey),
        findsNothing,
      );
      expect(actions.updated, [Money.egp(800000)]);
    });
  });
}
