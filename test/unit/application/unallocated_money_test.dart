import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_providers.dart';
import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/services/budget/unallocated_money.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// "How much of my money is not in an envelope yet?" - the figure the envelope
/// form warns against and Home reports as *Left to budget*.
///
/// **What these tests prove:** that the figure follows the user's own worked
/// example (a salary arrives, two envelopes take it all, a third has nothing to
/// fund it), that spending does not move it, that money set aside in a savings
/// envelope counts as allocated rather than spare, that a credit card's debt is
/// not subtracted from it, and that with no account on file the answer is "not
/// known" rather than "nothing".
///
/// **What they do not prove:** anything about how the balances got there.
/// `account_balance_sync_test.dart` covers that; here the accounts are handed
/// in with the balances already on them.
///
/// Both homes of the figure are covered. [deriveUnallocatedMoney] is the
/// arithmetic itself, called with plain lists, and it is the one
/// `BudgetCycleService` will bank at the end of a cycle without a widget tree
/// anywhere near it. [unallocatedMoneyProvider] is the same figure fed from the
/// two async providers Home reads, and its tests exist to prove the wiring -
/// that the right two lists are handed in, and that the answer survives the
/// trip through them.
///
/// **Also not proven: what a loading frame answers.** Every provider test here
/// awaits both futures first, so all of them read a settled container. The
/// provider's own doc records the asymmetry - accounts still loading answer
/// null, envelopes still loading are counted as none and briefly overstate the
/// pool - and nothing below pins either half.
final _now = DateTime(2026, 8, 26);

/// [balanceMinor] is the balance the account holds *now*.
///
/// The opening balance defaults to zero rather than to [balanceMinor], so the
/// two are never accidentally interchangeable. The pool must be computed from
/// `currentBalance`: the whole of `AccountBalanceSync` exists to move that
/// figure away from the opening balance as transactions arrive, and
/// `deriveAccountBalance` falls back to `openingBalance` only when no bank
/// message has ever quoted one. A pool computed from opening balances would
/// ignore every transaction the user had ever made, and with the two fixtures
/// equal no test here would notice.
///
/// [type] defaults to whatever [accountClass] implies, so the ordinary cases
/// read without it - but it is settable *independently*, and that is the point.
/// The two agreeing by construction would make an overdraft unconstructible and
/// leave `type != creditCard` passing as a substitute for the class filter.
Account _account(String id, int balanceMinor, {
  Currency currency = Currency.egp,
  bool isActive = true,
  int openingMinor = 0,
  AccountClass accountClass = AccountClass.asset,
  AccountType? type,
}) {
  return Account(
    id: AccountId(id),
    name: id,
    type: type ??
        (accountClass.isLiability ? AccountType.creditCard : AccountType.bank),
    currentBalance: Money.fromMinor(balanceMinor, currency),
    accountClass: accountClass,
    openingBalance: Money.fromMinor(openingMinor, currency),
    currency: currency,
    isActive: isActive,
    createdAt: _now,
    updatedAt: _now,
  );
}

Envelope _envelope(
  String id, {
  required int allocatedMinor,
  int spentMinor = 0,
  int rolloverMinor = 0,
  EnvelopeKind kind = EnvelopeKind.spending,
}) {
  return Envelope(
    id: EnvelopeId(id),
    name: id,
    icon: 'wallet',
    kind: kind,
    budgetPeriodId: const BudgetPeriodId('period'),
    allocatedAmount: Money.egp(allocatedMinor),
    spentAmount: Money.egp(spentMinor),
    rolloverMode: RolloverMode.positiveOnly,
    rolloverAmount: Money.egp(rolloverMinor),
    createdAt: _now,
    updatedAt: _now,
  );
}

/// A container with the accounts and envelopes fixed, so the two providers
/// under test are the only thing being read.
ProviderContainer _container({
  required List<Account> accounts,
  required List<Envelope> envelopes,
}) {
  final container = ProviderContainer(
    overrides: [
      activeAccountsProvider.overrideWith((ref) async => accounts),
      currentEnvelopesProvider.overrideWith((ref) async => envelopes),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Reads the pool once both overridden futures have resolved.
///
/// Both are `FutureProvider`s and both are read through `valueOrNull`, so
/// reading synchronously would see the loading frame - which legitimately
/// answers null - and prove nothing about the arithmetic.
Future<Money?> _unallocated(ProviderContainer container) async {
  await container.read(activeAccountsProvider.future);
  await container.read(currentEnvelopesProvider.future);
  return container.read(unallocatedMoneyProvider);
}

void main() {
  group('deriveUnallocatedMoney', () {
    test('with no account the answer is not known, and is not zero', () {
      // The sweep at the end of a cycle will bank whatever this returns, so the
      // difference between "nothing" and "no evidence" is the difference
      // between moving no money and moving money nobody can account for.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: const [],
          periodEnvelopes: const [],
        ),
        isNull,
      );
    });

    test('money in no envelope is all unallocated', () {
      // The base case the whole figure rests on: with nothing claimed, every
      // pound the user holds is still theirs to budget.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 2000000)],
          periodEnvelopes: const [],
        ),
        Money.egp(2000000),
      );
    });

    test('a savings envelope counts as allocated, not as spare', () {
      // The one budget total that must not exclude savings. A holiday fund left
      // out here reads as spare money, and the user is invited to budget it a
      // second time.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 2000000)],
          periodEnvelopes: [
            _envelope(
              'holiday',
              allocatedMinor: 500000,
              kind: EnvelopeKind.savings,
            ),
          ],
        ),
        Money.egp(1500000),
      );
    });

    test('a foreign-currency account is skipped, not converted', () {
      // There is no exchange rate anywhere in this app and `Money`'s operators
      // throw across currencies, so the alternative to skipping is a crash on
      // the screen the user opens first. Understating the pool is the safer
      // half of that trade: it never invites over-budgeting.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account('cib', 2000000),
            _account('usd', 10000, currency: Currency.usd),
          ],
          periodEnvelopes: const [],
        ),
        Money.egp(2000000),
      );
    });

    test('a credit card does not reduce the money available to budget', () {
      // The bug the account class was added for: a 1,000 credit purchase left
      // the card at −1,000, and this sum folded that straight into "money you
      // have", so spending on credit silently ate the cash figure. The card's
      // debt is owed to the bank; it is not a hole in the current account.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account('cib', 5500000),
            _account(
              'visa',
              -100000,
              accountClass: AccountClass.liability,
            ),
          ],
          periodEnvelopes: const [],
        ),
        Money.egp(5500000),
      );
    });

    test('a credit card in credit is not spare money either', () {
      // An overpaid card holds a positive balance, and it would sum as neatly
      // as any current account. It is still not budgetable: getting at it means
      // asking the bank for the money back. The class decides, not the sign.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account('cib', 2000000),
            _account('visa', 30000, accountClass: AccountClass.liability),
          ],
          periodEnvelopes: const [],
        ),
        Money.egp(2000000),
      );
    });

    test('with only a credit card there is no pool at all', () {
      // Not zero: null means "no account to work it out from", and a card is
      // not an account money can be budgeted from. A user who has only added a
      // card is in the same position as one who added nothing - the app has no
      // evidence of what they hold, and the cycle sweep must bank nothing.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account(
              'visa',
              -100000,
              accountClass: AccountClass.liability,
            ),
          ],
          periodEnvelopes: const [],
        ),
        isNull,
      );
    });

    test('an overdrawn current account is skipped too', () {
      // The class decides, not the type. An overdraft is a `bank` account
      // classed as a liability - a state the domain explicitly supports, since
      // the class is settable independently - and its balance is money owed to
      // the bank exactly as a card's is. A filter written against
      // `AccountType.creditCard` instead would let this one back into the pool
      // the cycle sweep pays out, passing every credit-card test on the way.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account('cib', 2000000),
            _account(
              'cib-overdraft',
              -100000,
              accountClass: AccountClass.liability,
              type: AccountType.bank,
            ),
          ],
          periodEnvelopes: const [],
        ),
        Money.egp(2000000),
      );
    });

    test('with nothing on file in EGP the answer is not known', () {
      // The currency filter has to run *before* the emptiness test, not inside
      // the sum: filtering inside it would answer E£0.00 here, zero cash
      // asserted about a user who has told us they hold 500 dollars, and
      // "nothing to bank" told to the sweep. An account that cannot be summed
      // is not evidence of what its owner holds - the same rule as an empty
      // list, and `deriveNetPosition` pins the same one.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account('hsbc-usd', 50000, currency: Currency.usd),
          ],
          periodEnvelopes: const [],
        ),
        isNull,
      );
    });

    test('an overspent envelope contributes zero, not a negative', () {
      // `availableAmount` is allocated + rollover - spent, so an overspent
      // envelope reports a negative balance, and subtracting a negative *adds*
      // to the pool. Fuel is 200 in the red against 1,000 in the bank: without
      // the clamp this answers 1,200, money the user does not have. The cycle
      // sweep banks this figure, so the overstatement would be paid out of
      // savings for real.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 100000)],
          periodEnvelopes: [
            _envelope('fuel', allocatedMinor: 50000, spentMinor: 70000),
          ],
        ),
        Money.egp(100000),
      );
    });

    test('only the overspent envelope is clamped, not the others', () {
      // The clamp is per envelope, matching the rule the cycle sweep's leftover
      // loop already follows: one envelope's overspend neither eats nor funds
      // another's underspend. Bills still holds 400 and is still subtracted.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 100000)],
          periodEnvelopes: [
            _envelope('fuel', allocatedMinor: 50000, spentMinor: 70000),
            _envelope('bills', allocatedMinor: 60000, spentMinor: 20000),
          ],
        ),
        Money.egp(60000),
      );
    });

    test('over-allocating gives a negative figure', () {
      // Not clamped to zero. The envelopes promise 15,000 against 10,000 held,
      // and hiding that would leave the user to discover the shortfall when a
      // payment fails.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 1000000)],
          periodEnvelopes: [_envelope('fuel', allocatedMinor: 1500000)],
        ),
        Money.egp(-500000),
      );
    });
  });

  group('unallocatedMoneyProvider', () {
    test('a salary that no envelope has claimed is all unallocated', () async {
      final container = _container(
        accounts: [_account('cib', 2000000)],
        envelopes: const [],
      );

      expect(await _unallocated(container), Money.egp(2000000));
    });

    test('two envelopes splitting the salary leave nothing', () async {
      // The user's own example: 20,000 in, 10,000 to fuel, 10,000 to bills.
      final container = _container(
        accounts: [_account('cib', 2000000)],
        envelopes: [
          _envelope('fuel', allocatedMinor: 1000000),
          _envelope('bills', allocatedMinor: 1000000),
        ],
      );

      expect(await _unallocated(container), Money.zeroEgp);
    });

    test('spending from an envelope leaves the figure alone', () async {
      // Both sides move by the same amount, which is what makes this
      // "unbudgeted" rather than "unspent". 3,000 spent from fuel: the account
      // is down to 17,000 and the envelopes hold 17,000 between them.
      final container = _container(
        accounts: [_account('cib', 1700000)],
        envelopes: [
          _envelope('fuel', allocatedMinor: 1000000, spentMinor: 300000),
          _envelope('bills', allocatedMinor: 1000000),
        ],
      );

      expect(await _unallocated(container), Money.zeroEgp);
    });

    test('an uncategorised purchase comes out of it', () async {
      // Money gone from the account and claimed by no envelope is no longer
      // available to budget, so this is correct rather than a rounding artefact.
      final container = _container(
        accounts: [_account('cib', 1700000)],
        envelopes: [_envelope('fuel', allocatedMinor: 1000000)],
      );

      expect(await _unallocated(container), Money.egp(700000));
    });

    test('money in a savings envelope counts as allocated', () async {
      // The one budget total that must not exclude savings. Leaving a holiday
      // fund out here would report it as spare and invite the user to budget
      // the same money twice.
      final container = _container(
        accounts: [_account('cib', 2000000)],
        envelopes: [
          _envelope(
            'holiday',
            allocatedMinor: 500000,
            kind: EnvelopeKind.savings,
          ),
        ],
      );

      expect(await _unallocated(container), Money.egp(1500000));
    });

    test('a rollover balance counts as allocated too', () async {
      // `availableAmount` is allocated + rollover - spent, and the rollover half
      // is real money sitting in the envelope from last cycle.
      final container = _container(
        accounts: [_account('cib', 2000000)],
        envelopes: [
          _envelope('fuel', allocatedMinor: 1000000, rolloverMinor: 250000),
        ],
      );

      expect(await _unallocated(container), Money.egp(750000));
    });

    test('goes negative when the envelopes promise more than there is',
        () async {
      final container = _container(
        accounts: [_account('cib', 1000000)],
        envelopes: [
          _envelope('fuel', allocatedMinor: 1000000),
          _envelope('bills', allocatedMinor: 1000000),
        ],
      );

      expect(await _unallocated(container), Money.egp(-1000000));
    });

    test('every active account is counted', () async {
      final container = _container(
        accounts: [_account('cib', 1000000), _account('qnb', 30000)],
        envelopes: const [],
      );

      expect(await _unallocated(container), Money.egp(1030000));
    });

    test('is null with no account, rather than zero', () async {
      // Skipping the onboarding bank step is allowed. A user in that state
      // holds an amount this app cannot know, and answering zero would put a
      // "nothing left to budget" warning in front of every envelope they made.
      final container = _container(accounts: const [], envelopes: const []);

      expect(await _unallocated(container), isNull);
    });

    test('an overspent envelope does not inflate the Home figure', () async {
      // The same clamp, seen through the provider Home reads. *Left to budget*
      // used to grow by exactly the overspend, which read as spare money
      // appearing the moment the user went over on an envelope.
      final container = _container(
        accounts: [_account('cib', 100000)],
        envelopes: [
          _envelope('fuel', allocatedMinor: 50000, spentMinor: 70000),
        ],
      );

      expect(await _unallocated(container), Money.egp(100000));
    });

    test('a foreign-currency account is skipped, not added', () async {
      // `Money`'s operators throw across currencies and there is no rate
      // anywhere in this app, so the alternative to skipping is a crash on the
      // screen the user opens first.
      final container = _container(
        accounts: [
          _account('cib', 1000000),
          _account('hsbc-usd', 50000, currency: Currency.usd),
        ],
        envelopes: const [],
      );

      expect(await _unallocated(container), Money.egp(1000000));
    });
  });
}
