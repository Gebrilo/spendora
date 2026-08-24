import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/providers/account_providers.dart';
import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/providers/data_refresh.dart';
import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/application/providers/transaction_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/home/home_screen.dart';

/// Home showing money that was written while Home was not looking.
///
/// The bug: `activeAccountsProvider` is a `FutureProvider`, so it resolves once
/// and holds that value until something invalidates it - and the only things
/// that did were the user's own actions in the app. Message ingestion writes
/// transactions and account balances straight through the repositories, from a
/// foreground scan or from the background scan task, and touches no provider at
/// all. So a salary SMS could be parsed, stored, and counted into the account
/// balance while the total on Home stayed exactly where it was, with no way for
/// the user to make it move.
void main() {
  Widget subject(_FakeAccountRepository accounts) {
    return ProviderScope(
      overrides: [
        accountRepositoryProvider.overrideWithValue(accounts),
        userPreferencesRepositoryProvider
            .overrideWithValue(_FakeUserPreferencesRepository()),
        currentEnvelopesProvider.overrideWith((ref) async => <Envelope>[]),
        needsReviewCountProvider.overrideWith((ref) async => 0),
        // No inbox to read, so a pull is only the re-read half of the refresh.
        // That is the half this test is about, and it is also the real state on
        // iOS and wherever the SMS permission was declined.
        smsEnabledProvider.overrideWith((ref) async => false),
      ],
      child: const MaterialApp(home: HomeScreen()),
    );
  }

  group('HomeScreen pull-to-refresh', () {
    testWidgets('shows a balance written since the screen last read it',
        (tester) async {
      final repository =
          _FakeAccountRepository([_account(name: 'CIB Current', balance: 12500)]);

      await tester.pumpWidget(subject(repository));
      await tester.pumpAndSettle();

      expect(find.text(Money.egpMajor(12500).format()), findsNWidgets(2));

      // What ingestion does: writes the row, and never tells a provider.
      repository.accounts = [
        _account(name: 'CIB Current', balance: 47500),
      ];
      await tester.pumpAndSettle();

      // Still the cached figure. Not an assertion about what *should* happen -
      // a `FutureProvider` holding its value is the point of one - but about why
      // the pull below has to exist.
      expect(find.text(Money.egpMajor(12500).format()), findsNWidgets(2));

      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();

      expect(find.text(Money.egpMajor(47500).format()), findsNWidgets(2));
      expect(find.text(Money.egpMajor(12500).format()), findsNothing);
    });
  });

  group('refreshPersistedData', () {
    test('invalidates the providers Home reads its total from', () {
      final invalidated = <ProviderOrFamily>[];

      refreshPersistedData(invalidated.add);

      // Named individually rather than counted: the account providers are the
      // ones the reported bug was about - the total on Home - and the
      // transaction providers are what the list under it reads. A refresh that
      // quietly stopped covering either would leave the screen stale again.
      expect(invalidated, contains(activeAccountsProvider));
      expect(invalidated, contains(accountsProvider));
      expect(invalidated, contains(recentTransactionsProvider));
      expect(invalidated, contains(needsReviewCountProvider));
    });
  });
}

Account _account({
  required String name,
  required double balance,
}) {
  final now = DateTime(2026, 3, 4);
  return Account(
    id: AccountId('acc-${name.hashCode}'),
    name: name,
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.egpMajor(balance),
    openingBalance: Money.egpMajor(balance),
    currency: Currency.egp,
    createdAt: now,
    updatedAt: now,
  );
}

class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;

  @override
  Future<List<Account>> getAll() async => accounts;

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
  Stream<List<Account>> watchAll() => Stream.value(accounts);

  @override
  Stream<List<Account>> watchActive() => Stream.value(accounts);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored = UserPreferences.defaults();

  @override
  Future<UserPreferences> get() async => stored;

  @override
  Future<UserPreferences> update(UserPreferences preferences) async =>
      stored = preferences;

  @override
  Future<void> completeOnboarding() async =>
      stored = stored.copyWith(onboardingCompleted: true);

  @override
  Future<UserPreferences> reset() async => stored = UserPreferences.defaults();

  @override
  Stream<UserPreferences> watch() => Stream.value(stored);
}
