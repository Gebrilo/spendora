import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_providers.dart';
import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/services/budget/net_position.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// "What have I got, what do I owe, and what is left when one pays off the
/// other?" - the three figures the dashboard reports side by side, and the one
/// figure that must never quietly absorb the others.
///
/// **What these tests prove:** that the brief's worked example comes out at
/// 35,000 / 18,000 / 17,000; that a credit limit raises nobody's cash by a
/// piastre no matter how large it is; that a card whose limit is unknown still
/// owes what it owes; that an overpaid card owes nothing rather than owing a
/// negative; that foreign-currency accounts are skipped rather than converted;
/// and that with nothing on file the answer is "not known" rather than "you
/// have nothing".
///
/// **What they do not prove:** anything about how the balances got onto the
/// accounts (`account_balance_sync_test.dart` covers that), nor how a card's
/// outstanding balance and available credit are projected off its stored
/// balance (`account_test.dart` covers that). Here the accounts arrive with
/// their balances and limits already set.
///
/// Both homes of the figures are covered: [deriveNetPosition] is the arithmetic
/// itself over plain lists, and [netPositionProvider] is the same arithmetic fed
/// from the async provider the dashboard reads, whose tests exist to prove the
/// wiring rather than the sums.
final _now = DateTime(2026, 8, 26);

/// [balanceMinor] is signed from the holder's point of view, so a card owing
/// E£12,000 is passed as `-1200000`.
///
/// The opening balance is deliberately left at zero rather than mirroring
/// [balanceMinor]: every figure here must come from `currentBalance`, and with
/// the two fixtures equal no test below could tell if one read the wrong field.
Account _account(
  String id,
  int balanceMinor, {
  Currency currency = Currency.egp,
  AccountClass accountClass = AccountClass.asset,
  int? creditLimitMinor,
}) {
  return Account(
    id: AccountId(id),
    name: id,
    type: accountClass.isLiability ? AccountType.creditCard : AccountType.bank,
    currentBalance: Money.fromMinor(balanceMinor, currency),
    accountClass: accountClass,
    creditLimit: creditLimitMinor == null
        ? null
        : Money.fromMinor(creditLimitMinor, currency),
    openingBalance: Money.zero(currency),
    currency: currency,
    createdAt: _now,
    updatedAt: _now,
  );
}

/// A card owing [owedMinor], stated the way a user would say it.
Account _card(String id, {required int owedMinor, int? creditLimitMinor}) {
  return _account(
    id,
    -owedMinor,
    accountClass: AccountClass.liability,
    creditLimitMinor: creditLimitMinor,
  );
}

ProviderContainer _container(List<Account> accounts) {
  final container = ProviderContainer(
    overrides: [
      activeAccountsProvider.overrideWith((ref) async => accounts),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Reads the figures once the overridden future has resolved.
///
/// `activeAccountsProvider` is a `FutureProvider` read through `valueOrNull`, so
/// reading synchronously would see the loading frame - which legitimately
/// answers null - and prove nothing about the arithmetic.
Future<NetPosition?> _position(ProviderContainer container) async {
  await container.read(activeAccountsProvider.future);
  return container.read(netPositionProvider);
}

void main() {
  group('deriveNetPosition', () {
    test('the worked example: two banks and two cards', () {
      // Straight from the brief. 15,000 + 20,000 in current accounts, 12,000 +
      // 6,000 owed on cards, and 17,000 left when one pays off the other.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib-current', 1500000),
          _account('qnb-current', 2000000),
          _card('cib-card', owedMinor: 1200000),
          _card('qnb-card', owedMinor: 600000),
        ],
      );

      expect(result, isNotNull);
      expect(result!.totalCash, Money.egp(3500000));
      expect(result.totalCreditDebt, Money.egp(1800000));
      expect(result.netPosition, Money.egp(1700000));
    });

    test('a credit limit is never added to cash', () {
      // The single most important assertion in this file. A 50,000 limit is the
      // bank's money, offered - not the user's, held. Folding it into cash
      // would tell somebody with 1,000 in the bank that they have 51,000 to
      // budget with, and every downstream figure that trusts cash would inherit
      // the fiction.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib-current', 100000),
          _card('visa', owedMinor: 0, creditLimitMinor: 5000000),
        ],
      );

      expect(result!.totalCash, Money.egp(100000));
      expect(result.netPosition, Money.egp(100000));
      // It is reported, just never as the user's own money.
      expect(result.totalAvailableCredit, Money.egp(5000000));
      expect(result.totalCreditDebt, Money.zeroEgp);
    });

    test('spending the limit moves debt, not cash', () {
      // The same card as above after 2,000 goes on it. Cash is untouched -
      // nothing left the current account - while debt and headroom move by the
      // same 2,000 in opposite directions, and the net position falls.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib-current', 100000),
          _card('visa', owedMinor: 200000, creditLimitMinor: 5000000),
        ],
      );

      expect(result!.totalCash, Money.egp(100000));
      expect(result.totalCreditDebt, Money.egp(200000));
      expect(result.totalAvailableCredit, Money.egp(4800000));
      expect(result.netPosition, Money.egp(-100000));
    });

    test('a card with no limit on record still owes what it owes', () {
      // Null is not zero and it is not a crash: a card migrated from before
      // credit limits existed, or one whose limit the user never typed, still
      // has real debt on it. Dropping it from the debt total would flatter the
      // net position by the whole balance.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib-current', 1000000),
          _card('legacy-card', owedMinor: 300000),
        ],
      );

      expect(result!.totalCreditDebt, Money.egp(300000));
      expect(result.netPosition, Money.egp(700000));
      // And it contributes no headroom, because none is known. Guessing zero
      // would report a maxed-out card; guessing anything else invents a limit.
      expect(result.totalAvailableCredit, Money.zeroEgp);
    });

    test('only the cards with a known limit contribute headroom', () {
      // The unknown one must not drag the known one's figure down, and the
      // known one must not be taken to speak for the unknown one either.
      final result = deriveNetPosition(
        activeAccounts: [
          _card('known', owedMinor: 100000, creditLimitMinor: 1000000),
          _card('unknown', owedMinor: 100000),
        ],
      );

      expect(result!.totalAvailableCredit, Money.egp(900000));
      expect(result.totalCreditDebt, Money.egp(200000));
    });

    test('an overpaid card owes zero, not a negative', () {
      // A card in credit holds a positive balance. Left unclamped it would
      // subtract from the debt total, so one overpaid card would cancel out
      // another card's real debt and report the user as owing less than they
      // do. Debt is what is owed, and nobody owes minus five hundred.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib-current', 1000000),
          _card('overpaid', owedMinor: -50000),
          _card('visa', owedMinor: 300000),
        ],
      );

      expect(result!.totalCreditDebt, Money.egp(300000));
      expect(result.netPosition, Money.egp(700000));
    });

    test('an overpaid card is not cash either', () {
      // The mirror of the clamp: the 500 sitting on the card is positive and
      // would sum as neatly as any current account, but getting at it means
      // asking the bank for it back. The class decides, not the sign - the same
      // rule `deriveUnallocatedMoney` follows.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib-current', 1000000),
          _card('overpaid', owedMinor: -50000),
        ],
      );

      expect(result!.totalCash, Money.egp(1000000));
      expect(result.totalCreditDebt, Money.zeroEgp);
      expect(result.netPosition, Money.egp(1000000));
    });

    test('accounts at several banks aggregate', () {
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib', 1500000),
          _account('qnb', 2000000),
          _account('banque-misr', 500000),
          _card('cib-card', owedMinor: 400000, creditLimitMinor: 1000000),
          _card('qnb-card', owedMinor: 100000, creditLimitMinor: 2000000),
        ],
      );

      expect(result!.totalCash, Money.egp(4000000));
      expect(result.totalCreditDebt, Money.egp(500000));
      expect(result.totalAvailableCredit, Money.egp(2500000));
      expect(result.netPosition, Money.egp(3500000));
    });

    test('debt larger than cash gives a negative net position', () {
      // Not clamped. Being underwater is a real state, and hiding it is how a
      // dashboard lies most usefully to the person who most needs the truth.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib', 100000),
          _card('visa', owedMinor: 500000),
        ],
      );

      expect(result!.netPosition, Money.egp(-400000));
    });

    test('with no account on file the answer is not known, not zero', () {
      // Null rather than zeros, following `deriveUnallocatedMoney`. A user who
      // skipped the bank step during onboarding holds an unknown amount, not
      // nothing, and "net position E£0.00" reads as a statement of fact about
      // an empty wallet the app has never seen.
      expect(deriveNetPosition(activeAccounts: const []), isNull);
    });

    test('a foreign-currency account is skipped, not converted', () {
      // There is no exchange rate anywhere in this app and `Money`'s operators
      // throw across currencies, so the alternative to skipping is a crash on
      // the dashboard. Both sides are skipped alike: the USD card's debt is
      // dropped along with the USD account's balance.
      final result = deriveNetPosition(
        activeAccounts: [
          _account('cib', 1000000),
          _account('hsbc-usd', 50000, currency: Currency.usd),
          _card('visa', owedMinor: 200000),
          _account(
            'amex-usd',
            -30000,
            currency: Currency.usd,
            accountClass: AccountClass.liability,
            creditLimitMinor: 100000,
          ),
        ],
      );

      expect(result!.totalCash, Money.egp(1000000));
      expect(result.totalCreditDebt, Money.egp(200000));
      expect(result.totalAvailableCredit, Money.zeroEgp);
      expect(result.netPosition, Money.egp(800000));
    });

    test('with nothing on file in EGP the answer is not known', () {
      // The same rule as an empty list, and for the same reason: an account
      // that cannot be summed is not evidence of what the user holds. Zeros
      // here would report a user with a funded USD account as having nothing.
      expect(
        deriveNetPosition(
          activeAccounts: [_account('hsbc-usd', 50000, currency: Currency.usd)],
        ),
        isNull,
      );
    });

    test('a card on its own still reports its debt', () {
      // Deliberately *not* null, and this is where these figures part company
      // with `deriveUnallocatedMoney`, which answers null for exactly this list.
      // The pool refuses to guess because a sweep moves real money on it. These
      // figures only report, and the debt is evidence the user did give us -
      // suppressing the panel would hide the one thing on file.
      final result = deriveNetPosition(
        activeAccounts: [_card('visa', owedMinor: 1200000)],
      );

      expect(result!.totalCreditDebt, Money.egp(1200000));
      expect(result.totalCash, Money.zeroEgp);
      expect(result.netPosition, Money.egp(-1200000));
    });
  });

  group('netPositionProvider', () {
    test('reports the worked example through the provider', () async {
      final container = _container([
        _account('cib-current', 1500000),
        _account('qnb-current', 2000000),
        _card('cib-card', owedMinor: 1200000),
        _card('qnb-card', owedMinor: 600000),
      ]);

      final result = await _position(container);

      expect(result!.totalCash, Money.egp(3500000));
      expect(result.totalCreditDebt, Money.egp(1800000));
      expect(result.netPosition, Money.egp(1700000));
    });

    test('a limit does not reach the dashboard as cash', () async {
      // The wiring half of the assertion that matters most: whatever the
      // function does, what the dashboard reads must not have grown.
      final container = _container([
        _account('cib-current', 100000),
        _card('visa', owedMinor: 0, creditLimitMinor: 5000000),
      ]);

      final result = await _position(container);

      expect(result!.totalCash, Money.egp(100000));
      expect(result.netPosition, Money.egp(100000));
      expect(result.totalAvailableCredit, Money.egp(5000000));
    });

    test('is null with no account, rather than zero', () async {
      final container = _container(const []);

      expect(await _position(container), isNull);
    });

    test('is null while the accounts are still loading', () async {
      // Read without awaiting: the loading frame has no accounts to sum, and
      // "not known" is the honest answer for it too. Reporting zeros for a
      // frame would flash an empty net position on every cold start.
      final container = _container([_account('cib', 1000000)]);

      expect(container.read(netPositionProvider), isNull);
    });
  });
}
