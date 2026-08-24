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

/// Deleting a bank account.
///
/// **What these tests prove:** that the confirmation says what will actually
/// happen, counting the transactions that are about to go with the account, and
/// that cancelling deletes nothing. The wording matters more than usual here:
/// this screen used to promise "transactions recorded against it are kept",
/// which the schema makes impossible - `transactions.account_id` is NOT NULL and
/// references `accounts(id)` with no ON DELETE clause, so the delete itself
/// failed with a raw `FOREIGN KEY constraint failed` on any account that had
/// ever received an import. That is the bug this file guards.
///
/// **What they do not prove:** that the delete satisfies the foreign keys.
/// That is SQL, and there is no database in this suite; the ordered statements
/// live in `AccountRepositoryImpl.delete`.
class _RecordingAccountActions implements AccountActions {
  _RecordingAccountActions({this.count = 0});

  /// What [transactionCount] reports.
  final int count;

  /// Ids passed to [delete], so "cancel deletes nothing" is assertable.
  final List<String> deleted = <String>[];

  @override
  Future<int> transactionCount(AccountId id) async => count;

  @override
  Future<void> delete(AccountId id) async => deleted.add(id.value);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final _now = DateTime(2026, 8, 22);

final _account = Account(
  id: const AccountId('acc-1'),
  name: 'CIB Current',
  type: AccountType.bank,
  accountClass: AccountClass.asset,
  currentBalance: Money.egp(1250000),
  openingBalance: Money.egp(1250000),
  currency: Currency.egp,
  createdAt: _now,
  updatedAt: _now,
);

void main() {
  late _RecordingAccountActions actions;

  Future<void> openDeleteDialog(
    WidgetTester tester, {
    required int transactionCount,
  }) async {
    actions = _RecordingAccountActions(count: transactionCount);

    // A tall surface, matching `accounts_credit_test.dart`. The edit sheet
    // scrolls in real use and the delete button is deliberately last in it, so
    // on the default 800x600 the tap lands outside the render tree and the
    // failure reads as "the button is gone" rather than "the sheet is taller
    // than the window".
    await tester.binding.setSurfaceSize(const Size(1000, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountActionsProvider.overrideWithValue(actions),
          accountsProvider.overrideWith((ref) async => [_account]),
          activeAccountsProvider.overrideWith((ref) async => [_account]),
        ],
        child: const MaterialApp(home: AccountsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Open the edit sheet for the one account, then the delete confirmation.
    await tester.tap(find.text('CIB Current'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete account'));
    await tester.pumpAndSettle();
  }

  group('deleteWarningFor', () {
    test('an account with nothing recorded against it says so', () {
      final warning = deleteWarningFor(0);

      expect(warning, contains('Nothing has been recorded'));
      expect(warning, isNot(contains('cannot be undone')));
    });

    test('one transaction is not "1 transactions"', () {
      expect(deleteWarningFor(1), contains('1 transaction '));
      expect(deleteWarningFor(1), isNot(contains('transactions')));
    });

    test('several are counted and named', () {
      final warning = deleteWarningFor(43);

      expect(warning, contains('43 transactions'));
      // The envelope consequence is part of the warning: their spending is
      // taken back out, which is money moving on a screen the user is not
      // looking at.
      expect(warning, contains('envelopes'));
      expect(warning, contains('cannot be undone'));
    });

    test('a negative count is treated as none', () {
      // Not reachable through `countByAccount`, but the branch decides between
      // two very different sentences and must not fall through to the
      // destructive one.
      expect(deleteWarningFor(-1), deleteWarningFor(0));
    });
  });

  group('AccountsScreen delete confirmation', () {
    testWidgets('names how many transactions will go with the account',
        (tester) async {
      await openDeleteDialog(tester, transactionCount: 43);

      expect(find.byKey(AccountsScreen.deleteDialogKey), findsOneWidget);
      expect(find.text('Delete CIB Current?'), findsOneWidget);
      expect(find.text(deleteWarningFor(43)), findsOneWidget);
      // Nothing happens until the user says so.
      expect(actions.deleted, isEmpty);
    });

    testWidgets('says nothing about transactions when there are none',
        (tester) async {
      await openDeleteDialog(tester, transactionCount: 0);

      expect(find.text(deleteWarningFor(0)), findsOneWidget);
    });

    testWidgets('cancelling deletes nothing', (tester) async {
      await openDeleteDialog(tester, transactionCount: 43);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(actions.deleted, isEmpty);
      expect(find.byKey(AccountsScreen.deleteDialogKey), findsNothing);
    });

    testWidgets('confirming deletes the account', (tester) async {
      await openDeleteDialog(tester, transactionCount: 43);

      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(actions.deleted, ['acc-1']);
    });
  });
}
