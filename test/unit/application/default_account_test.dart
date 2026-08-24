import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_actions.dart';
import 'package:spendora/application/providers/account_providers.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// In-memory stand-in that reproduces the one behaviour the default-account
/// rule leans on: `getAll`/`getActive` come back in display order, and
/// `reorder` is what sets that order.
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;

  /// Every list [reorder] was called with, in order, so a test can assert on
  /// the instruction and not only on its effect.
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
    // Mirrors `AccountRepositoryImpl.reorder`, which writes `display_order = i`
    // and leaves later reads sorted by it.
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

Account _account(String name, {bool isActive = true}) {
  final now = DateTime(2026, 3, 4);
  return Account(
    id: AccountId('id-$name'),
    name: name,
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.zeroEgp,
    openingBalance: Money.zeroEgp,
    currency: Currency.egp,
    isActive: isActive,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  late _FakeAccountRepository repository;
  late ProviderContainer container;

  void makeContainer(List<Account> accounts) {
    repository = _FakeAccountRepository(accounts);
    container = ProviderContainer(
      overrides: [accountRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
  }

  group('defaultAccountProvider', () {
    test('is the first active account in display order', () async {
      makeContainer([_account('CIB'), _account('QNB')]);

      final account = await container.read(defaultAccountProvider.future);

      expect(account?.name, 'CIB');
    });

    test('skips an inactive account that sorts first', () async {
      makeContainer([_account('Closed', isActive: false), _account('QNB')]);

      // A closed account is not somewhere money can be spent from, so it must
      // not be what Home opens on or what a manual transaction lands in.
      final account = await container.read(defaultAccountProvider.future);

      expect(account?.name, 'QNB');
    });

    test('is null when there is no account at all', () async {
      makeContainer([]);

      // The onboarding bank step is skippable, so this is a real state.
      expect(await container.read(defaultAccountProvider.future), isNull);
    });
  });

  group('AccountActions.setDefault', () {
    test('moves the chosen account to the front of the order', () async {
      makeContainer([_account('CIB'), _account('QNB'), _account('HSBC')]);

      await container.read(accountActionsProvider).setDefault(AccountId('id-HSBC'));

      expect(
        await container.read(defaultAccountProvider.future),
        isA<Account>().having((a) => a.name, 'name', 'HSBC'),
      );
    });

    test('keeps the others in their existing relative order', () async {
      makeContainer([_account('CIB'), _account('QNB'), _account('HSBC')]);

      await container.read(accountActionsProvider).setDefault(AccountId('id-HSBC'));

      // Not just "HSBC is first": promoting one account must not shuffle the
      // rest, or every change of default silently reorders the accounts screen.
      expect(repository.reorders.single, ['id-HSBC', 'id-CIB', 'id-QNB']);
    });

    test('passes inactive accounts through so they cannot steal it back',
        () async {
      makeContainer([
        _account('Closed', isActive: false),
        _account('CIB'),
        _account('QNB'),
      ]);

      await container.read(accountActionsProvider).setDefault(AccountId('id-QNB'));

      // Leaving the inactive one out of the reorder would hand it index 0 by
      // omission, and reactivating it later would take the default back.
      expect(repository.reorders.single, ['id-QNB', 'id-Closed', 'id-CIB']);
    });

    test('choosing the account that is already default is a no-op in effect',
        () async {
      makeContainer([_account('CIB'), _account('QNB')]);

      await container.read(accountActionsProvider).setDefault(AccountId('id-CIB'));

      expect(repository.reorders.single, ['id-CIB', 'id-QNB']);
      expect(
        await container.read(defaultAccountProvider.future),
        isA<Account>().having((a) => a.name, 'name', 'CIB'),
      );
    });
  });
}
