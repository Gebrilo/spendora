import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/budget_providers.dart';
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

/// In-memory stand-in so the screen never reaches SQLite.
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

/// Serves a fixed list. Ordering is the repository's job in production
/// (`display_order ASC, created_at ASC`), so the list is handed over
/// already ordered and the screen is expected to respect it.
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
  Future<void> reorder(List<AccountId> orderedIds) async {}

  @override
  Stream<List<Account>> watchAll() => Stream.value(accounts);

  @override
  Stream<List<Account>> watchActive() => Stream.value(accounts);
}

Account _account({
  required String name,
  required double balance,
  String? institution,
  bool isActive = true,
}) {
  final now = DateTime(2026, 3, 4);
  return Account(
    id: AccountId.generate(),
    name: name,
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    institution: institution,
    currentBalance: Money.egpMajor(balance),
    openingBalance: Money.egpMajor(balance),
    currency: Currency.egp,
    isActive: isActive,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  Widget subject(List<Account> accounts) {
    return ProviderScope(
      overrides: [
        accountRepositoryProvider
            .overrideWithValue(_FakeAccountRepository(accounts)),
        userPreferencesRepositoryProvider
            .overrideWithValue(_FakeUserPreferencesRepository()),
        // Empty envelopes keep the test about the balance card. It also pins
        // `totalAvailableProvider` to zero, so an "available to spend"
        // fallback showing through would be visibly the wrong number.
        currentEnvelopesProvider.overrideWith((ref) async => <Envelope>[]),
        needsReviewCountProvider.overrideWith((ref) async => 0),
      ],
      child: const MaterialApp(home: HomeScreen()),
    );
  }

  group('HomeScreen balance card', () {
    testWidgets('with no accounts it falls back to the envelope total',
        (tester) async {
      await tester.pumpWidget(subject(const []));
      await tester.pumpAndSettle();

      // Skipping the onboarding bank step is allowed, so this is a real state
      // and it must still say something true.
      expect(find.text('Available to spend'), findsOneWidget);
      expect(find.byKey(homeAccountPagerKey), findsNothing);
      expect(find.byKey(homeAccountPageIndicatorKey), findsNothing);
      // And says nothing at all about what is left to budget. With no account
      // there is no evidence of what the user holds, and a figure of zero would
      // be a claim rather than a blank - see `deriveUnallocatedMoney`.
      expect(find.byKey(homeUnallocatedKey), findsNothing);
      expect(find.text('Left to budget'), findsNothing);
    });

    testWidgets('one account shows its balance with no swipe affordance',
        (tester) async {
      await tester.pumpWidget(
        subject([_account(name: 'CIB Current', balance: 12500)]),
      );
      await tester.pumpAndSettle();

      expect(find.text('CIB Current'), findsOneWidget);
      // Twice, and both are right: the headline balance, and "left to budget"
      // below it. They coincide here because no envelope has claimed any of it,
      // which is exactly what an account with no envelopes should report.
      expect(find.text(Money.egpMajor(12500).format()), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byKey(homeUnallocatedKey),
          matching: find.text(Money.egpMajor(12500).format()),
        ),
        findsOneWidget,
      );
      // The envelope-derived headline is gone: the card is about the account.
      expect(find.text('Available to spend'), findsNothing);
      // A one-page pager with one dot promises a swipe that goes nowhere.
      expect(find.byKey(homeAccountPagerKey), findsNothing);
      expect(find.byKey(homeAccountPageIndicatorKey), findsNothing);
    });

    testWidgets('the institution is part of the name shown', (tester) async {
      await tester.pumpWidget(
        subject([
          _account(name: 'Current', balance: 100, institution: 'CIB'),
        ]),
      );
      await tester.pumpAndSettle();

      expect(find.text('Current (CIB)'), findsOneWidget);
    });

    testWidgets('two accounts open on the default one and can be swiped',
        (tester) async {
      await tester.pumpWidget(
        subject([
          _account(name: 'CIB Current', balance: 12500),
          _account(name: 'QNB Savings', balance: 300),
        ]),
      );
      await tester.pumpAndSettle();

      // First in display order is the default, and that is the page shown.
      expect(find.byKey(homeAccountPagerKey), findsOneWidget);
      expect(find.byKey(homeAccountPageIndicatorKey), findsOneWidget);
      expect(find.text('CIB Current'), findsOneWidget);
      expect(find.text(Money.egpMajor(12500).format()), findsOneWidget);
      expect(find.text('QNB Savings'), findsNothing);

      await tester.drag(
        find.byKey(homeAccountPagerKey),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();

      expect(find.text('QNB Savings'), findsOneWidget);
      expect(find.text(Money.egpMajor(300).format()), findsOneWidget);
      expect(find.text('CIB Current'), findsNothing);
    });

    testWidgets('the indicator has one dot per account', (tester) async {
      await tester.pumpWidget(
        subject([
          _account(name: 'CIB Current', balance: 1),
          _account(name: 'QNB Savings', balance: 2),
          _account(name: 'HSBC Card', balance: 3),
        ]),
      );
      await tester.pumpAndSettle();

      final Row indicator = tester.widget(
        find.byKey(homeAccountPageIndicatorKey),
      );
      expect(indicator.children, hasLength(3));
    });

    testWidgets('an inactive account is neither the default nor a page',
        (tester) async {
      await tester.pumpWidget(
        subject([
          _account(name: 'Closed CIB', balance: 999, isActive: false),
          _account(name: 'QNB Savings', balance: 300),
        ]),
      );
      await tester.pumpAndSettle();

      // A closed account is not somewhere the user can spend from, so it must
      // not be the balance they are shown first.
      expect(find.text('QNB Savings'), findsOneWidget);
      expect(find.text('Closed CIB'), findsNothing);
      expect(find.byKey(homeAccountPagerKey), findsNothing);
    });
  });
}
