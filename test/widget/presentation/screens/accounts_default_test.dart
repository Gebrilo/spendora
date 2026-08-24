import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/settings/accounts_screen.dart';

/// In-memory stand-in so the screen never reaches SQLite. `reorder` rewrites
/// the list the way `AccountRepositoryImpl` rewrites `display_order`.
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;
  final List<List<String>> reorders = <List<String>>[];

  @override
  Future<List<Account>> getAll() async => List<Account>.of(accounts);

  @override
  Future<List<Account>> getActive() async =>
      accounts.where((a) => a.isActive).toList();

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<Account> getCashAccount() async => throw UnimplementedError();

  @override
  Future<Account> create(Account account) async => account;

  @override
  Future<Account> update(Account account) async => account;

  @override
  Future<void> delete(AccountId id) async {}

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    // Writes the balance rather than ignoring it, so this stays a stand-in for
    // the table: a no-op here would let a caller that reconciles the wrong
    // account, or reconciles nothing at all, pass unnoticed.
    accounts = [
      for (final account in accounts)
        if (account.id == id)
          account.copyWith(currentBalance: newBalance)
        else
          account,
    ];
  }

  @override
  Future<void> reorder(List<AccountId> orderedIds) async {
    reorders.add(orderedIds.map((id) => id.value).toList());
    final byId = {for (final account in accounts) account.id: account};
    accounts = [
      for (final id in orderedIds)
        if (byId[id] != null) byId[id]!,
    ];
  }

  @override
  Stream<List<Account>> watchAll() => Stream.value(accounts);

  @override
  Stream<List<Account>> watchActive() => Stream.value(accounts);
}

Account _account(String name) {
  final now = DateTime(2026, 3, 4);
  return Account(
    id: AccountId('id-$name'),
    name: name,
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.zeroEgp,
    openingBalance: Money.zeroEgp,
    currency: Currency.egp,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  late _FakeAccountRepository repository;

  Widget subject(List<Account> accounts) {
    repository = _FakeAccountRepository(accounts);
    return ProviderScope(
      overrides: [accountRepositoryProvider.overrideWithValue(repository)],
      child: const MaterialApp(home: AccountsScreen()),
    );
  }

  Future<void> openSheetFor(WidgetTester tester, String name) async {
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
  }

  group('AccountsScreen default account', () {
    testWidgets('the default one is labelled in the list', (tester) async {
      await tester.pumpWidget(subject([_account('CIB'), _account('QNB')]));
      await tester.pumpAndSettle();

      // Answered in the list, not one tap deep: "which account does Home open
      // on" is a question about the list itself.
      expect(find.textContaining('Default'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.textContaining('Default'),
          matching: find.widgetWithText(ListTile, 'CIB'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the default account is not offered the button',
        (tester) async {
      await tester.pumpWidget(subject([_account('CIB'), _account('QNB')]));
      await tester.pumpAndSettle();

      await openSheetFor(tester, 'CIB');

      expect(find.byKey(AccountsScreen.setDefaultKey), findsNothing);
    });

    testWidgets('another account is offered the button and it works',
        (tester) async {
      await tester.pumpWidget(subject([_account('CIB'), _account('QNB')]));
      await tester.pumpAndSettle();

      await openSheetFor(tester, 'QNB');
      expect(find.byKey(AccountsScreen.setDefaultKey), findsOneWidget);

      await tester.tap(find.byKey(AccountsScreen.setDefaultKey));
      await tester.pumpAndSettle();

      // The user's phrasing was "the default bank I select", so it has to be
      // selectable somewhere, and the selection has to reach the store.
      expect(repository.reorders.single, ['id-QNB', 'id-CIB']);
      // And the list reflects it without a reopen.
      expect(
        find.ancestor(
          of: find.textContaining('Default'),
          matching: find.widgetWithText(ListTile, 'QNB'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('adding an account is not offered the button', (tester) async {
      await tester.pumpWidget(subject([_account('CIB')]));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Add account'));
      await tester.pumpAndSettle();

      // Nothing exists to promote yet, and offering it would suggest the
      // account being typed is somehow already in the order.
      expect(find.byKey(AccountsScreen.setDefaultKey), findsNothing);
    });
  });
}
