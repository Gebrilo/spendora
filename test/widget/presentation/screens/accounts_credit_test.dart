import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_actions.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/card.dart' as domain;
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/card_kind.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/card_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/settings/accounts_screen.dart';

/// Creating accounts and cards, and correcting the class of an account that
/// already exists.
///
/// **What these tests prove.** That the add sheet can state every fact v8 gave
/// an account and had no way to enter — a credit limit, an account class, an
/// opening-balance date — and states them *correctly*: the limit in the
/// currency the user picked, the debt signed negative, the opening date as an
/// instant rather than a truncated day. And that a misfiled account can be put
/// back, which until now `Account.copyWith`'s doc described as a requirement
/// and nothing implemented.
///
/// **Why the class matters here at all.** The v8 backfill re-filed every credit
/// card as a liability. That is right — the money is not the user's to budget —
/// but no screen displayed the class and no screen could change it, so the
/// balance simply left the cash figure with no explanation and no way back.
/// These tests are the closing of that loop, so they assert the explanation as
/// hard as they assert the write.
///
/// **What they do not prove.** That any of it survives SQLite. There is no
/// database in this suite; the columns are `AccountModel`'s business, and
/// `accounts.credit_limit_minor` being currency-less is exactly why the
/// currency tests below exist at the layer above it.
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;

  /// Accounts handed to [create], in order.
  final List<Account> created = <Account>[];

  /// Accounts handed to [update], in order.
  final List<Account> updated = <Account>[];

  /// Ids handed to [delete], in order. Recorded rather than ignored so
  /// "deleting a card did not delete an account" is assertable at all.
  final List<AccountId> deleted = <AccountId>[];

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
  Future<Account> create(Account account) async {
    created.add(account);
    accounts = [...accounts, account];
    return account;
  }

  @override
  Future<Account> update(Account account) async {
    updated.add(account);
    accounts = [
      for (final existing in accounts)
        if (existing.id == account.id) account else existing,
    ];
    return account;
  }

  @override
  Future<void> delete(AccountId id) async {
    deleted.add(id);
    accounts = [
      for (final account in accounts)
        if (account.id != id) account,
    ];
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {}

  @override
  Future<void> reorder(List<AccountId> orderedIds) async {}

  @override
  Stream<List<Account>> watchAll() => Stream.value(accounts);

  @override
  Stream<List<Account>> watchActive() => Stream.value(accounts);
}

/// Records rows without enforcing anything `cards` does not enforce.
///
/// In particular there is no uniqueness check on [domain.Card.last4], because
/// the table has none and must not — see `CardRepository.findByLast4`. A fake
/// that rejected a duplicate suffix would make a test pass on a rule the real
/// app deliberately does not have.
class _FakeCardRepository implements CardRepository {
  final List<domain.Card> cards = <domain.Card>[];

  /// Cards handed to [update], in order, and ids handed to [delete]. Both are
  /// recorded because "which row did the sheet write to" is the question two
  /// of the tests below exist to ask.
  final List<domain.Card> updated = <domain.Card>[];
  final List<CardId> deleted = <CardId>[];

  @override
  Future<List<domain.Card>> getAll() async => List<domain.Card>.of(cards);

  @override
  Future<List<domain.Card>> getByAccount(AccountId accountId) async =>
      cards.where((card) => card.accountId == accountId).toList();

  @override
  Future<List<domain.Card>> findByLast4(String last4) async =>
      cards.where((card) => card.last4 == last4).toList();

  @override
  Future<domain.Card?> getById(CardId id) async {
    for (final card in cards) {
      if (card.id == id) return card;
    }
    return null;
  }

  @override
  Future<domain.Card> create(domain.Card card) async {
    cards.add(card);
    return card;
  }

  @override
  Future<domain.Card> update(domain.Card card) async {
    updated.add(card);
    cards
      ..removeWhere((existing) => existing.id == card.id)
      ..add(card);
    return card;
  }

  @override
  Future<void> delete(CardId id) async {
    deleted.add(id);
    cards.removeWhere((card) => card.id == id);
  }
}

final _then = DateTime(2026, 1, 5, 9, 30);

Account _account({
  String id = 'acc-1',
  String name = 'CIB Current',
  AccountType type = AccountType.bank,
  AccountClass accountClass = AccountClass.asset,
  Currency currency = Currency.egp,
  Money? balance,
  Money? creditLimit,
  DateTime? openingBalanceDate,
}) {
  return Account(
    id: AccountId(id),
    name: name,
    type: type,
    accountClass: accountClass,
    currentBalance: balance ?? Money.zero(currency),
    openingBalance: balance ?? Money.zero(currency),
    openingBalanceDate: openingBalanceDate,
    creditLimit: creditLimit,
    currency: currency,
    createdAt: _then,
    updatedAt: _then,
  );
}

domain.Card _card({
  required String id,
  String accountId = 'acc-1',
  String nickname = 'Travel Visa',
  String? last4,
  CardKind kind = CardKind.debit,
}) {
  return domain.Card(
    id: CardId(id),
    accountId: AccountId(accountId),
    nickname: nickname,
    last4: last4,
    kind: kind,
    createdAt: _then,
  );
}

void main() {
  late _FakeAccountRepository accountRepository;
  late _FakeCardRepository cardRepository;

  Widget subject(List<Account> accounts, List<domain.Card> cards) {
    accountRepository = _FakeAccountRepository(accounts);
    cardRepository = _FakeCardRepository()..cards.addAll(cards);
    return ProviderScope(
      overrides: [
        accountRepositoryProvider.overrideWithValue(accountRepository),
        cardRepositoryProvider.overrideWithValue(cardRepository),
      ],
      child: const MaterialApp(home: AccountsScreen()),
    );
  }

  /// A tall surface, so nothing under test is merely scrolled out of reach.
  /// The sheet scrolls in real use; a `findsNothing` that only meant "below the
  /// fold" would be the easiest false pass in this file.
  Future<void> pumpScreen(
    WidgetTester tester,
    List<Account> accounts, {
    List<domain.Card> cards = const <domain.Card>[],
  }) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(subject(accounts, cards));
    await tester.pumpAndSettle();
  }

  /// Opens the sheet for one specific card, by id rather than by position.
  Future<void> openCard(WidgetTester tester, domain.Card card) async {
    await tester.tap(find.byKey(AccountsScreen.cardKey(card.id)));
    await tester.pumpAndSettle();
  }

  Future<void> openAddSheet(WidgetTester tester, Key kind) async {
    await tester.tap(find.byTooltip('Add account'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(kind));
    await tester.pumpAndSettle();
  }

  Future<void> chooseFromDropdown(
    WidgetTester tester,
    Key dropdown,
    String option,
  ) async {
    await tester.tap(find.byKey(dropdown));
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.byKey(AccountsScreen.saveKey));
    await tester.pumpAndSettle();
  }

  group('opening balance is a figure the user states, never one we invent', () {
    testWidgets('the bank form does not call it optional', (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindBankKey);

      // The original −56,000 had two causes and this label was one of them:
      // "(optional)" invited a blank, a blank became null, and null became
      // zero, so an account holding E£56,000 opened at zero and the first
      // imported purchase took it to −56,000.
      expect(find.text('Opening balance (optional)'), findsNothing);
      expect(find.text('Balance today'), findsOneWidget);
      expect(find.textContaining('Enter 0 if it is empty'), findsOneWidget);
    });

    testWidgets('a blank balance is refused, not defaulted to zero',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindBankKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Current');
      await save(tester);

      // Nothing stored, and the sheet still open asking for the figure. A form
      // that quietly wrote zero here would pass every other test in this file.
      expect(accountRepository.created, isEmpty);
      expect(find.text('Enter an amount, or 0'), findsOneWidget);
    });

    testWidgets('the figure typed is the figure the account opens at',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindBankKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Current');
      await tester.enterText(
        find.byKey(AccountsScreen.openingBalanceKey),
        '56000',
      );
      await save(tester);

      final created = accountRepository.created.single;
      expect(created.openingBalance, Money.egp(5600000));
      expect(created.currentBalance, Money.egp(5600000));
      expect(created.accountClass, AccountClass.asset);
    });

    testWidgets('a stated zero is stored as zero', (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindBankKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'Wallet');
      await tester.enterText(find.byKey(AccountsScreen.openingBalanceKey), '0');
      await save(tester);

      // Zero is a perfectly good answer. The bug was never zero, it was zero
      // arrived at by nobody.
      expect(accountRepository.created.single.openingBalance, Money.egp(0));
    });
  });

  group('the opening balance is dated to an instant, not a day (F6)', () {
    test('today is dated at the moment of submission', () {
      final now = DateTime(2026, 8, 24, 14, 30, 5);
      final today = DateTime(2026, 8, 24);

      // Midnight would leave a one-day hole: a purchase made at noon is after
      // midnight, so it is applied on top of a balance the user read that
      // afternoon which already included it. That is the double-count
      // `deriveAccountBalance`'s date guard exists to kill.
      expect(openingBalanceInstant(today, now), now);
      expect(openingBalanceInstant(today, now), isNot(today));
    });

    test('an earlier day is dated at its midnight', () {
      final now = DateTime(2026, 8, 24, 14, 30, 5);
      final earlier = DateTime(2026, 6, 1);

      // And midnight is right here, deliberately. The user is stating what the
      // account held at the start of that day, and `deriveAccountBalance`
      // applies a transaction dated exactly on the opening date rather than
      // dropping it. Borrowing today's clock time would swallow that morning.
      expect(openingBalanceInstant(earlier, now), DateTime(2026, 6, 1));
    });

    testWidgets('the form wires the submission time through, not midnight',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindBankKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Current');
      await tester.enterText(
        find.byKey(AccountsScreen.openingBalanceKey),
        '1200',
      );

      final before = DateTime.now();
      await save(tester);

      final dated = accountRepository.created.single.openingBalanceDate;
      expect(dated, isNotNull);
      // Not merely "some date on the right day": a midnight for today is
      // strictly before the moment this test reached the save button.
      expect(dated!.isBefore(before), isFalse);
    });

    testWidgets('a credit card is dated the same way', (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Titanium');
      await tester.enterText(find.byKey(AccountsScreen.amountOwedKey), '25000');

      final before = DateTime.now();
      await save(tester);

      final dated = accountRepository.created.single.openingBalanceDate;
      expect(dated, isNotNull);
      expect(dated!.isBefore(before), isFalse);
    });
  });

  group('a credit card is debt, and is stored as debt', () {
    testWidgets('what is owed is stored as a negative balance',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Titanium');
      await tester.enterText(find.byKey(AccountsScreen.amountOwedKey), '25000');
      await save(tester);

      final created = accountRepository.created.single;
      // Signed from the holder's point of view: owing E£25,000 is −2,500,000.
      // Stored positive, the card reads as a pool of money and is added to the
      // cash there is to budget from — the exact bug `AccountClass` was added
      // to fix.
      expect(created.openingBalance, Money.egp(-2500000));
      expect(created.currentBalance, Money.egp(-2500000));
      expect(created.accountClass, AccountClass.liability);
      expect(created.outstandingBalance, Money.egp(2500000));
    });

    testWidgets('the form offers a limit and what is owed, not a balance',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      expect(find.byKey(AccountsScreen.creditLimitKey), findsOneWidget);
      expect(find.byKey(AccountsScreen.amountOwedKey), findsOneWidget);
      // "Opening balance" on a card would be asking the wrong question and
      // inviting the wrong sign.
      expect(find.byKey(AccountsScreen.openingBalanceKey), findsNothing);
      expect(find.text('Owed today'), findsOneWidget);
    });

    testWidgets('a blank limit is left absent rather than recorded as zero',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Titanium');
      await tester.enterText(find.byKey(AccountsScreen.amountOwedKey), '25000');
      await save(tester);

      final created = accountRepository.created.single;
      // Zero is a real limit; "we were not told" is not zero. `availableCredit`
      // returns null so the figure can be omitted instead of shown wrong.
      expect(created.creditLimit, isNull);
      expect(created.availableCredit, isNull);
    });

    testWidgets('the limit is recorded when it is given', (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Titanium');
      await tester.enterText(find.byKey(AccountsScreen.creditLimitKey), '50000');
      await tester.enterText(find.byKey(AccountsScreen.amountOwedKey), '25000');
      await save(tester);

      final created = accountRepository.created.single;
      expect(created.creditLimit, Money.egp(5000000));
      expect(created.availableCredit, Money.egp(2500000));
    });

    testWidgets('the last four digits are not promised to be unique',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      // Two cards ending 1234 is an ordinary thing to hold, and the resolver
      // treats a suffix matching two accounts as an unanswered question. A
      // screen implying the digits identify one card would be describing an
      // app that does not exist.
      expect(
        find.textContaining('Two cards can end in the same four digits'),
        findsOneWidget,
      );
    });
  });

  group('the credit limit is built in the account currency (D1)', () {
    testWidgets('picking a currency re-denominates every amount on the form',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      await chooseFromDropdown(
        tester,
        AccountsScreen.currencyKey,
        'USD (\$)',
      );
      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'Travel Card');
      await tester.enterText(find.byKey(AccountsScreen.creditLimitKey), '5000');
      await tester.enterText(find.byKey(AccountsScreen.amountOwedKey), '1200');
      await save(tester);

      final created = accountRepository.created.single;
      // `accounts.credit_limit_minor` is a currency-less INTEGER, so a limit
      // built in the wrong currency is not rejected on the way down — it is
      // written as a bare number and read back as that many units of whatever
      // the account holds. `Account`'s assert catches it only in debug.
      expect(created.currency, Currency.usd);
      expect(created.creditLimit, Money.fromMinor(500000, Currency.usd));
      expect(created.openingBalance, Money.fromMinor(-120000, Currency.usd));
    });

    testWidgets('a bank account in another currency opens in that currency',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindBankKey);

      await chooseFromDropdown(
        tester,
        AccountsScreen.currencyKey,
        'USD (\$)',
      );
      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'HSBC USD');
      await tester.enterText(
        find.byKey(AccountsScreen.openingBalanceKey),
        '2000',
      );
      await save(tester);

      final created = accountRepository.created.single;
      expect(created.currency, Currency.usd);
      expect(created.openingBalance, Money.fromMinor(200000, Currency.usd));
    });

    test('AccountActions refuses a limit denominated in another currency', () {
      final repository = _FakeAccountRepository([]);
      final container = ProviderContainer(
        overrides: [accountRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      final actions = container.read(accountActionsProvider);

      // An `ArgumentError` and not an `AssertionError`: `Account`'s own assert
      // is compiled out of release builds, so leaning on it would leave the
      // rule holding only where it is cheapest to break.
      expect(
        () => actions.create(
          name: 'Travel Card',
          type: AccountType.creditCard,
          currency: Currency.usd,
          creditLimit: Money.egp(5000000),
        ),
        throwsArgumentError,
      );
      expect(repository.created, isEmpty);
    });

    test('and refuses one on update too', () {
      final usdCard = _account(
        id: 'acc-usd',
        type: AccountType.creditCard,
        accountClass: AccountClass.liability,
        currency: Currency.usd,
      );
      final repository = _FakeAccountRepository([usdCard]);
      final container = ProviderContainer(
        overrides: [accountRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);

      expect(
        () => container.read(accountActionsProvider).update(
              usdCard,
              creditLimit: Money.egp(5000000),
            ),
        throwsArgumentError,
      );
      expect(repository.updated, isEmpty);
    });
  });

  group('a card can be corrected after it is recorded (F7)', () {
    testWidgets('tapping a card opens the card, not the account it hangs under',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);

      // The row's own tap still belongs to the account. If the card had no tap
      // target of its own, a mistyped suffix would only be reachable through
      // the database - which is the whole gap this sheet closes.
      expect(find.text('Edit card'), findsOneWidget);
      expect(find.text('Edit account'), findsNothing);
      expect(find.byKey(AccountsScreen.last4Key), findsOneWidget);
    });

    testWidgets('it says that changing the digits changes where messages land',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);
      await openCard(tester, card);

      // This is the one edit on the screen whose effect is invisible once
      // made: a wrongly routed purchase does not look wrong, it is simply
      // filed against another account.
      expect(
        find.textContaining('which account future messages land in'),
        findsOneWidget,
      );
    });

    testWidgets('the correction is written to the card that was opened',
        (tester) async {
      final first = _card(id: 'card-1', nickname: 'Everyday', last4: '1111');
      final second = _card(id: 'card-2', nickname: 'Travel Visa', last4: '2222');
      await pumpScreen(tester, [_account()], cards: [first, second]);

      await openCard(tester, second);
      await tester.enterText(find.byKey(AccountsScreen.last4Key), '9999');
      await save(tester);

      // A sheet that wrote to "the card" rather than *this* card would pass
      // every single-card test in this file and silently re-point the wrong
      // four digits the moment a user held two.
      final written = cardRepository.updated.single;
      expect(written.id, const CardId('card-2'));
      expect(written.last4, '9999');
      expect(written.nickname, 'Travel Visa');
      // And the untouched card is exactly as it was.
      expect(
        cardRepository.cards.firstWhere((c) => c.id == const CardId('card-1')),
        first,
      );
    });

    testWidgets('the nickname can be corrected too', (tester) async {
      final card = _card(id: 'card-1', nickname: 'Trvael Visa', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);
      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'Travel Visa');
      await save(tester);

      expect(cardRepository.updated.single.nickname, 'Travel Visa');
      expect(cardRepository.updated.single.last4, '1234');
    });

    testWidgets('clearing the digits removes them rather than keeping them',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);
      await tester.enterText(find.byKey(AccountsScreen.last4Key), '');
      await save(tester);

      // `Card.copyWith` reads a null `last4` as "leave it alone", which is the
      // right default for a partial update and the wrong one here: a blank
      // field is the user saying they do not know the digits. Through
      // `copyWith` a wrong suffix could be corrected but never removed, and it
      // would keep routing messages in the meantime.
      expect(cardRepository.updated.single.last4, isNull);
    });

    testWidgets('a card can be moved to the account it now spends from',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(
        tester,
        [_account(), _account(id: 'acc-2', name: 'QNB')],
        cards: [card],
      );

      await openCard(tester, card);
      await chooseFromDropdown(tester, AccountsScreen.cardAccountKey, 'QNB');
      await save(tester);

      // A bank reissuing a card against another account is ordinary, and
      // nothing derived needs correcting afterwards because a card holds no
      // balance.
      expect(cardRepository.updated.single.accountId, const AccountId('acc-2'));
      expect(accountRepository.updated, isEmpty);
    });

    testWidgets('an empty nickname is refused rather than stored',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);
      await tester.enterText(find.byKey(AccountsScreen.nameKey), '   ');
      await save(tester);

      // The second reason cards exist is to name an account on screen; a
      // nameless one would serve only the first.
      expect(cardRepository.updated, isEmpty);
      expect(find.text('Enter a name'), findsOneWidget);
    });
  });

  group('deleting a card loses the mapping and nothing else (F7)', () {
    test('the warning says what stops working, and does not over-warn', () {
      final warning = cardDeleteWarningFor('1234');

      expect(warning, contains('1234'));
      expect(warning, contains('no money moves'));
      // The part that is not obvious: the digits were doing work, and losing
      // them sends future messages down the remaining resolution steps.
      expect(warning, contains('set aside for you to review'));
      // And the part that must not be borrowed from `deleteWarningFor`. A card
      // owns no transactions and rewrites no envelope; alarming about it would
      // teach the user to dismiss the dialog that does matter.
      expect(warning, isNot(contains('cannot be undone')));
      expect(warning, isNot(contains('envelope')));
    });

    test('a card recorded without digits promises nothing about digits', () {
      final warning = cardDeleteWarningFor(null);

      expect(warning, contains('no money moves'));
      expect(warning, isNot(contains('••••')));
      expect(cardDeleteWarningFor(''), warning);
    });

    testWidgets('the confirmation is raised before anything is removed',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);
      await tester.tap(find.text('Delete card'));
      await tester.pumpAndSettle();

      expect(find.byKey(AccountsScreen.cardDeleteDialogKey), findsOneWidget);
      expect(find.text('Delete Travel Visa?'), findsOneWidget);
      expect(find.text(cardDeleteWarningFor('1234')), findsOneWidget);
      expect(cardRepository.deleted, isEmpty);
    });

    testWidgets('cancelling removes nothing', (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);
      await tester.tap(find.text('Delete card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(cardRepository.deleted, isEmpty);
      expect(cardRepository.cards, hasLength(1));
    });

    testWidgets('confirming removes the card and leaves the account standing',
        (tester) async {
      final card = _card(id: 'card-1', last4: '1234');
      await pumpScreen(tester, [_account()], cards: [card]);

      await openCard(tester, card);
      await tester.tap(find.text('Delete card'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(cardRepository.deleted, [const CardId('card-1')]);
      // The account is where the money is. `cards.account_id` cascades *from*
      // the account, never towards it, and a delete that took the account with
      // the card would take every transaction on it too.
      expect(accountRepository.deleted, isEmpty);
      expect(find.text('CIB Current'), findsOneWidget);
      expect(find.textContaining('Travel Visa'), findsNothing);
    });

    testWidgets('a suffix shared with another card is still deletable',
        (tester) async {
      final mine = _card(id: 'card-1', nickname: 'Everyday', last4: '1234');
      final other = _card(
        id: 'card-2',
        accountId: 'acc-2',
        nickname: 'Travel Visa',
        last4: '1234',
      );
      await pumpScreen(
        tester,
        [_account(), _account(id: 'acc-2', name: 'QNB')],
        cards: [mine, other],
      );

      await openCard(tester, mine);
      await tester.tap(find.text('Delete card'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      // Two cards ending 1234 is an ordinary thing to hold - `cards.last4`
      // carries no uniqueness constraint and must not. A delete that treated
      // the sibling as a conflict would refuse a state the rest of the app is
      // written to handle, and would leave the wrong mapping in place.
      expect(cardRepository.deleted, [const CardId('card-1')]);
      expect(cardRepository.cards.single.id, const CardId('card-2'));
    });
  });

  group('a credit card is owed as of a day the user chooses (F6)', () {
    testWidgets('the form offers the day, as the bank form does',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      expect(find.byKey(AccountsScreen.openingDateKey), findsOneWidget);
      expect(find.text('Owed as of'), findsOneWidget);
    });

    testWidgets('a figure read on an earlier day keeps that day, at midnight',
        (tester) async {
      await pumpScreen(tester, []);
      await openAddSheet(tester, AccountsScreen.kindCreditKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'CIB Titanium');
      await tester.enterText(find.byKey(AccountsScreen.amountOwedKey), '25000');

      // Last month, so the day exists in every month and is safely before
      // today's `lastDate`.
      await tester.tap(find.byKey(AccountsScreen.openingDateKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Previous month'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      await save(tester);

      final now = DateTime.now();
      final lastMonth = DateTime(now.year, now.month - 1, 15);
      final dated = accountRepository.created.single.openingBalanceDate;
      // Midnight, and deliberately so: the user is stating what was owed at
      // the start of that day, and `deriveAccountBalance` applies a
      // transaction dated exactly on the opening date rather than dropping it.
      // Borrowing today's clock time would swallow that morning's purchases.
      expect(dated, lastMonth);
      expect(accountRepository.created.single.openingBalance,
          Money.egp(-2500000));
    });
  });

  group('a debit card is a name for four digits, not a pool of money', () {
    testWidgets('it is offered no balance field of any kind', (tester) async {
      await pumpScreen(tester, [_account()]);
      await openAddSheet(tester, AccountsScreen.kindDebitKey);

      // The absence is the design. A debit card's purchases come out of the
      // account it spends from; a figure of its own would put one purchase in
      // two places and leave the two free to disagree.
      expect(find.byKey(AccountsScreen.openingBalanceKey), findsNothing);
      expect(find.byKey(AccountsScreen.amountOwedKey), findsNothing);
      expect(find.byKey(AccountsScreen.creditLimitKey), findsNothing);
      expect(find.byKey(AccountsScreen.openingDateKey), findsNothing);
      expect(
        find.textContaining('holds no balance of its own'),
        findsOneWidget,
      );
    });

    testWidgets('it records a card against an account, and no new account',
        (tester) async {
      await pumpScreen(tester, [_account(), _account(id: 'acc-2', name: 'QNB')]);
      await openAddSheet(tester, AccountsScreen.kindDebitKey);

      await chooseFromDropdown(tester, AccountsScreen.cardAccountKey, 'QNB');
      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'Travel Visa');
      await tester.enterText(find.byKey(AccountsScreen.last4Key), '1234');
      await save(tester);

      final card = cardRepository.cards.single;
      expect(card.accountId, const AccountId('acc-2'));
      expect(card.nickname, 'Travel Visa');
      expect(card.last4, '1234');
      expect(card.kind, CardKind.debit);
      // No second pool of money was created alongside it.
      expect(accountRepository.created, isEmpty);
    });

    testWidgets('the card then appears under the account it spends from',
        (tester) async {
      await pumpScreen(tester, [_account()]);
      await openAddSheet(tester, AccountsScreen.kindDebitKey);

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'Travel Visa');
      await save(tester);

      // Otherwise the user has recorded something and has no way to see that
      // they did.
      expect(find.textContaining('Travel Visa'), findsOneWidget);
    });

    testWidgets('two cards may end in the same four digits', (tester) async {
      await pumpScreen(tester, [_account(), _account(id: 'acc-2', name: 'QNB')]);

      for (final account in ['CIB Current', 'QNB']) {
        await openAddSheet(tester, AccountsScreen.kindDebitKey);
        await chooseFromDropdown(
          tester,
          AccountsScreen.cardAccountKey,
          account,
        );
        await tester.enterText(
          find.byKey(AccountsScreen.nameKey),
          '$account card',
        );
        await tester.enterText(find.byKey(AccountsScreen.last4Key), '1234');
        await save(tester);
      }

      // Nothing here rejected the second one, and nothing should: the resolver
      // is built to treat an ambiguous suffix as a question for the user, and a
      // form that refused the collision would forbid a state the rest of the
      // app is written to handle.
      expect(cardRepository.cards, hasLength(2));
      expect(
        cardRepository.cards.map((card) => card.last4),
        ['1234', '1234'],
      );
    });
  });

  group('an account filed under the wrong class can be put back (F4)', () {
    final card = _account(
      id: 'acc-card',
      name: 'CIB Titanium',
      type: AccountType.creditCard,
      accountClass: AccountClass.liability,
      balance: Money.egp(-2500000),
    );

    testWidgets('the list says why the balance is not part of the cash',
        (tester) async {
      await pumpScreen(tester, [card]);

      // The migration moved this money out of the budgeting pool. Saying so on
      // the row is the difference between a decision and a glitch.
      expect(find.textContaining('Money you owe'), findsOneWidget);
    });

    testWidgets('the edit sheet shows the class and explains it',
        (tester) async {
      await pumpScreen(tester, [card]);
      await tester.tap(find.text('CIB Titanium'));
      await tester.pumpAndSettle();

      expect(find.byKey(AccountsScreen.accountClassKey), findsOneWidget);
      expect(
        find.text(accountClassExplanation(AccountClass.liability)),
        findsOneWidget,
      );
    });

    testWidgets('the explanation names what the class does to the figures',
        (tester) async {
      // Asserted as wording because wording is the whole fix here. "Liability"
      // names the class; it does not answer the question the user actually
      // has, which is why their money stopped counting.
      expect(
        accountClassExplanation(AccountClass.liability),
        allOf(contains('debt'), contains('budget')),
      );
      expect(
        accountClassExplanation(AccountClass.asset),
        contains('budget'),
      );
      expect(accountClassLabel(AccountClass.liability), 'Money you owe');
      expect(accountClassLabel(AccountClass.asset), 'Money you have');
    });

    testWidgets('moving it back to an asset is stored', (tester) async {
      await pumpScreen(tester, [card]);
      await tester.tap(find.text('CIB Titanium'));
      await tester.pumpAndSettle();

      await chooseFromDropdown(
        tester,
        AccountsScreen.accountClassKey,
        'Money you have',
      );
      await save(tester);

      final updated = accountRepository.updated.single;
      // `Account.copyWith` says a misfiled account "has to be correctable
      // without deleting and re-adding it". This is the line that makes that
      // sentence describe the code.
      expect(updated.accountClass, AccountClass.asset);
      expect(updated.type, AccountType.creditCard);
    });

    testWidgets('re-typing a bank account to a card moves the class with it',
        (tester) async {
      await pumpScreen(tester, [_account()]);
      await tester.tap(find.text('CIB Current'));
      await tester.pumpAndSettle();

      expect(
        find.text(accountClassExplanation(AccountClass.asset)),
        findsOneWidget,
      );

      await chooseFromDropdown(
        tester,
        AccountsScreen.typeKey,
        AccountType.creditCard.displayName,
      );

      // The control has to follow, because the save passes the class through
      // explicitly and so `copyWith`'s own re-seeding never runs. Left behind,
      // it would store `type: creditCard, accountClass: asset` — a card still
      // counted as a pool of cash, reached through the front door.
      expect(
        find.text(accountClassExplanation(AccountClass.liability)),
        findsOneWidget,
      );

      await save(tester);
      expect(accountRepository.updated.single.accountClass,
          AccountClass.liability);
    });

    testWidgets('a limit can be raised on an account that already exists',
        (tester) async {
      await pumpScreen(tester, [card]);
      await tester.tap(find.text('CIB Titanium'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(AccountsScreen.creditLimitKey), '60000');
      await save(tester);

      expect(accountRepository.updated.single.creditLimit, Money.egp(6000000));
    });

    testWidgets('editing leaves the opening balance and its date alone',
        (tester) async {
      final dated = _account(
        id: 'acc-dated',
        name: 'QNB',
        balance: Money.egp(100000),
        openingBalanceDate: DateTime(2026, 2, 1, 11, 15),
      );
      await pumpScreen(tester, [dated]);
      await tester.tap(find.text('QNB'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(AccountsScreen.nameKey), 'QNB Current');
      await save(tester);

      final updated = accountRepository.updated.single;
      // One fact about the past stated in two columns. Editing either would
      // silently move every balance derived since — which is why neither is on
      // `copyWith` and neither is on `AccountActions.update`.
      expect(updated.name, 'QNB Current');
      expect(updated.openingBalance, Money.egp(100000));
      expect(updated.openingBalanceDate, DateTime(2026, 2, 1, 11, 15));
    });

    testWidgets('a plain asset account is offered no credit limit',
        (tester) async {
      await pumpScreen(tester, [_account()]);
      await tester.tap(find.text('CIB Current'));
      await tester.pumpAndSettle();

      // There is nothing to be available against.
      expect(find.byKey(AccountsScreen.creditLimitKey), findsNothing);
    });
  });
}
