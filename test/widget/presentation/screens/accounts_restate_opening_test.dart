import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_actions.dart';
import 'package:spendora/application/providers/account_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/settings/accounts_screen.dart';

/// The sheet that corrects what an account opened with.
///
/// **What these tests prove.** That the correction is reachable, that it is
/// reachable *only* as its own named action rather than as a field on the edit
/// form, that a card's stated debt is stored negative, that the as-of day
/// becomes a submission-time instant rather than a midnight, and that the user
/// is shown the balance the change will produce before anything is written.
/// That last one is what makes this operation deliberate rather than silent,
/// and it is the entire justification for letting a figure move that
/// `Account.copyWith` refuses to move.
///
/// **What they do not prove.** That the write reaches the row. The route
/// through `AccountRepository.update` rather than `updateBalance`, and the
/// re-derivation afterwards, are pinned in
/// `test/unit/application/account_opening_restatement_test.dart`; this file
/// stops at the action boundary because there is no database in this suite.
class _RecordingAccountActions implements AccountActions {
  _RecordingAccountActions({required this.preview});

  /// What [previewOpeningRestatement] answers, so the confirmation's wording
  /// can be driven without a transaction store behind it.
  final OpeningRestatement preview;

  /// Every committed restatement, in order.
  final List<({Account account, Money openingBalance, DateTime asOf})>
      restated = [];

  /// Every preview asked for, in order. Recorded so "the figure shown is the
  /// figure stored" is assertable rather than assumed.
  final List<({Money openingBalance, DateTime asOf})> previewed = [];

  @override
  Future<OpeningRestatement> previewOpeningRestatement(
    Account account, {
    required Money openingBalance,
    required DateTime asOf,
  }) async {
    previewed.add((openingBalance: openingBalance, asOf: asOf));
    return preview;
  }

  @override
  Future<Account> restateOpeningBalance(
    Account account, {
    required Money openingBalance,
    required DateTime asOf,
  }) async {
    restated.add((
      account: account,
      openingBalance: openingBalance,
      asOf: asOf,
    ));
    return account;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final _then = DateTime(2026, 1, 5, 9, 30);

Account _card({int owingMinor = 2500000, DateTime? openingDate}) {
  return Account(
    id: const AccountId('acc-card'),
    name: 'CIB Titanium',
    type: AccountType.creditCard,
    accountClass: AccountClass.liability,
    currentBalance: Money.egp(-owingMinor),
    openingBalance: Money.egp(-owingMinor),
    openingBalanceDate: openingDate,
    creditLimit: Money.egp(5000000),
    currency: Currency.egp,
    createdAt: _then,
    updatedAt: _then,
  );
}

Account _bank({int holdingMinor = 5600000}) {
  return Account(
    id: const AccountId('acc-bank'),
    name: 'CIB Current',
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.egp(holdingMinor),
    openingBalance: Money.egp(holdingMinor),
    currency: Currency.egp,
    createdAt: _then,
    updatedAt: _then,
  );
}

void main() {
  late _RecordingAccountActions actions;

  /// Opens the account's edit sheet, then the correction sheet inside it.
  ///
  /// A tall surface, so nothing under test is merely scrolled out of reach —
  /// the edit sheet ends in three stacked buttons and the correction is one of
  /// them.
  Future<void> openRestateSheet(
    WidgetTester tester,
    Account account, {
    OpeningRestatement? preview,
  }) async {
    actions = _RecordingAccountActions(
      preview: preview ??
          OpeningRestatement(
            balance: Money.egp(-1840000),
            supersededByBank: false,
          ),
    );

    await tester.binding.setSurfaceSize(const Size(1000, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountActionsProvider.overrideWithValue(actions),
          accountsProvider.overrideWith((ref) async => [account]),
          activeAccountsProvider.overrideWith((ref) async => [account]),
        ],
        child: const MaterialApp(home: AccountsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(account.name));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AccountsScreen.restateOpeningKey));
    await tester.pumpAndSettle();
  }

  Future<void> review(WidgetTester tester) async {
    await tester.tap(find.byKey(AccountsScreen.restateSaveKey));
    await tester.pumpAndSettle();
  }

  /// Presses the confirmation's Save, scoped to the dialog.
  ///
  /// Scoped because the edit sheet underneath has a Save of its own, and that
  /// is the one this operation deliberately routes around: it goes through
  /// `AccountActions.update`, which cannot move the opening figure.
  Future<void> confirm(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(AccountsScreen.restateDialogKey),
        matching: find.text(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('the correction is its own action, not a field on the edit form', () {
    testWidgets('the edit sheet offers it, named for what it corrects',
        (tester) async {
      await openRestateSheet(tester, _card());

      // Reached, and reached by its own key. `AccountActions.update` cannot
      // move the opening figure and must not learn how - it runs on every
      // rename and re-type, where the change would be silent.
      expect(find.byKey(AccountsScreen.restateAmountKey), findsOneWidget);
      expect(find.byKey(AccountsScreen.restateDateKey), findsOneWidget);
    });

    testWidgets('the ordinary edit form carries no opening-balance field',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 2600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final account = _card();
      actions = _RecordingAccountActions(
        preview: OpeningRestatement(
          balance: Money.egp(-2500000),
          supersededByBank: false,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountActionsProvider.overrideWithValue(actions),
            accountsProvider.overrideWith((ref) async => [account]),
            activeAccountsProvider.overrideWith((ref) async => [account]),
          ],
          child: const MaterialApp(home: AccountsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('CIB Titanium'));
      await tester.pumpAndSettle();

      // The keys the add sheet uses for the opening figure. Their absence here
      // is the design, not an oversight: an opening balance sitting above Save
      // would go out through `update`, which refuses it.
      expect(find.byKey(AccountsScreen.openingBalanceKey), findsNothing);
      expect(find.byKey(AccountsScreen.amountOwedKey), findsNothing);
      expect(find.byKey(AccountsScreen.openingDateKey), findsNothing);
    });

    testWidgets('the sheet opens prefilled with the figure on record',
        (tester) async {
      await openRestateSheet(tester, _card(owingMinor: 2500000));

      // Stated the way the user states it - the stored balance is −2,500,000
      // and what they owe is 25,000. The prefill is the wrong number they are
      // here to correct, so it belongs on screen rather than in their memory.
      final field = tester.widget<TextFormField>(
        find.byKey(AccountsScreen.restateAmountKey),
      );
      expect(field.controller!.text, '25000');
    });
  });

  group('a card states what it owes, and it is stored as debt', () {
    testWidgets('the stated amount is negated on the way in', (tester) async {
      await openRestateSheet(tester, _card());

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '18000',
      );
      await review(tester);
      await confirm(tester, 'Save');

      // Stored positive the card reads as a pool of money the user can spend:
      // `outstandingBalance` clamps its debt to zero and the whole limit
      // reports as available. That is the bug `AccountClass` was added to fix.
      expect(actions.restated.single.openingBalance, Money.egp(-1800000));
    });

    testWidgets('the figure previewed is the figure stored', (tester) async {
      await openRestateSheet(tester, _card());

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '18000',
      );
      await review(tester);
      await confirm(tester, 'Save');

      // Both halves, one instant. Two calls to `openingBalanceInstant` around
      // a dialog the user may sit on would preview one instant and store
      // another, so the balance shown would not be the balance stored.
      expect(actions.previewed.single.openingBalance,
          actions.restated.single.openingBalance);
      expect(actions.previewed.single.asOf, actions.restated.single.asOf);
    });
  });

  group('a bank account states what it holds', () {
    testWidgets('the stated amount is stored as it was typed', (tester) async {
      await openRestateSheet(
        tester,
        _bank(),
        preview: OpeningRestatement(
          balance: Money.egp(7200000),
          supersededByBank: false,
        ),
      );

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '72000',
      );
      await review(tester);
      await confirm(tester, 'Save');

      expect(actions.restated.single.openingBalance, Money.egp(7200000));
    });

    testWidgets('and is asked for in an asset account\'s words',
        (tester) async {
      await openRestateSheet(tester, _bank());

      expect(find.text('Held on that day'), findsOneWidget);
      expect(find.text('Owed on that day'), findsNothing);
    });
  });

  group('the as-of day becomes an instant, not a midnight', () {
    testWidgets('today carries the submission time through', (tester) async {
      // A picker hands back midnight, and midnight is wrong for today: a
      // purchase made this morning is *after* midnight, so it is applied on
      // top of a figure the user read this afternoon that already contains it.
      // `openingBalanceInstant` is what closes that one-day window, and there
      // must not be a second implementation of the rule.
      await openRestateSheet(tester, _card());

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '18000',
      );

      final before = DateTime.now();
      await review(tester);
      await confirm(tester, 'Save');

      final asOf = actions.restated.single.asOf;
      final midnight = DateTime(before.year, before.month, before.day);
      expect(asOf, isNot(midnight));
      expect(asOf.isBefore(before), isFalse);
    });
  });

  group('the balance the change will produce is shown before it is written',
      () {
    testWidgets('the confirmation names it', (tester) async {
      await openRestateSheet(
        tester,
        _card(),
        preview: OpeningRestatement(
          balance: Money.egp(-1840000),
          supersededByBank: false,
        ),
      );

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '18000',
      );
      await review(tester);

      expect(find.byKey(AccountsScreen.restateDialogKey), findsOneWidget);
      expect(find.textContaining('18,400.00 owed'), findsOneWidget);
      // Nothing written yet. Seeing the consequence is the point of the step.
      expect(actions.restated, isEmpty);
    });

    testWidgets('cancelling writes nothing and leaves the sheet open',
        (tester) async {
      await openRestateSheet(tester, _card());

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '18000',
      );
      await review(tester);
      await confirm(tester, 'Cancel');

      expect(actions.restated, isEmpty);
      expect(find.byKey(AccountsScreen.restateAmountKey), findsOneWidget);
    });

    testWidgets('saving closes the edit sheet behind it too', (tester) async {
      // Not tidiness. The edit sheet holds the account as it was when it
      // opened; pressing Save afterwards would send that stale entity through
      // `AccountRepository.update`, which writes the whole row -
      // `opening_balance_minor` included - and silently undo the correction.
      await openRestateSheet(tester, _card());

      await tester.enterText(
        find.byKey(AccountsScreen.restateAmountKey),
        '18000',
      );
      await review(tester);
      await confirm(tester, 'Save');

      expect(find.byKey(AccountsScreen.restateAmountKey), findsNothing);
      expect(find.byKey(AccountsScreen.saveKey), findsNothing);
    });
  });

  group('restatementSummary', () {
    // A top-level function so the wording is assertable without pumping the
    // sheet, matching `deleteWarningFor`.
    test('a card is described by what it will owe, not by its balance', () {
      final summary = restatementSummary(
        account: _card(),
        preview: OpeningRestatement(
          balance: Money.egp(-1840000),
          supersededByBank: false,
        ),
      );

      expect(summary, contains('18,400.00 owed'));
      expect(summary, isNot(contains('-')));
    });

    test('an overpaid card owes nothing rather than a negative amount', () {
      // The clamp lives on `Account.outstandingBalance`, and this reads it off
      // the projected account rather than repeating it - two copies would be
      // free to disagree with the card panel.
      final summary = restatementSummary(
        account: _card(),
        preview: OpeningRestatement(
          balance: Money.egp(30000),
          supersededByBank: false,
        ),
      );

      expect(summary, contains('0.00 owed'));
    });

    test('a bank account is described by its balance', () {
      final summary = restatementSummary(
        account: _bank(),
        preview: OpeningRestatement(
          balance: Money.egp(7200000),
          supersededByBank: false,
        ),
      );

      expect(summary, contains('72,000.00'));
      expect(summary, isNot(contains('owed')));
    });

    test('an anchored account is told the correction will not move it', () {
      // Otherwise baffling: on an asset account the bank's last quoted balance
      // replaces the opening figure entirely, so a correct restatement changes
      // nothing on screen. A user told only the unchanged figure reads that as
      // a failed save and tries again with a larger number.
      final summary = restatementSummary(
        account: _bank(),
        preview: OpeningRestatement(
          balance: Money.egp(3300000),
          supersededByBank: true,
        ),
      );

      expect(summary, contains('your bank has quoted a balance'));
      expect(summary, contains('will not move'));
    });

    test('an unchanged figure says so rather than looking like a failed save',
        () {
      final summary = restatementSummary(
        account: _bank(holdingMinor: 5600000),
        preview: OpeningRestatement(
          balance: Money.egp(5600000),
          supersededByBank: false,
        ),
      );

      expect(summary, contains('nothing on screen changes'));
    });
  });

  group('the wording follows the account class', () {
    test('a card is asked about debt and an account about a balance', () {
      expect(restatementActionLabel(AccountClass.liability),
          'Correct what this card started owing');
      expect(restatementActionLabel(AccountClass.asset),
          'Correct what this account started with');
      expect(restatementAmountLabel(AccountClass.liability), 'Owed on that day');
      expect(restatementAmountLabel(AccountClass.asset), 'Held on that day');
    });

    test('only the asset explanation mentions a quoted bank balance', () {
      // A liability is never anchored — `deriveAccountBalance` refuses to adopt
      // a quoted figure on a card — so promising the user that one might
      // replace their correction would be false there.
      expect(restatementExplanation(AccountClass.asset),
          contains('quoted a balance'));
      expect(restatementExplanation(AccountClass.liability),
          isNot(contains('quoted')));
    });
  });
}
