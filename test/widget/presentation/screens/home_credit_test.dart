import 'dart:async';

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

/// Serves a fixed list, already in display order - the same contract the real
/// repository keeps (`display_order ASC, created_at ASC`).
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts, {this.gate});

  List<Account> accounts;

  /// Held open by the cold-start test to keep the read in its loading state.
  final Future<void>? gate;

  @override
  Future<List<Account>> getAll() async => accounts;

  @override
  Future<List<Account>> getActive() async {
    if (gate != null) await gate;
    return accounts.where((a) => a.isActive).toList();
  }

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
  Future<void> updateBalance(AccountId id, Money newBalance) async {}

  @override
  Future<void> reorder(List<AccountId> orderedIds) async {}

  @override
  Stream<List<Account>> watchAll() => Stream.value(accounts);

  @override
  Stream<List<Account>> watchActive() => Stream.value(accounts);
}

/// Builders that can express every fixture this file needs, including the ones
/// that tell the four states apart.
///
/// Nothing about the class, the limit or the currency is fixed, because the
/// helper in `home_account_balance_test.dart` hard-codes `AccountClass.asset`
/// and so cannot build a card at all. A helper that cannot construct the
/// awkward fixture is how a wrong implementation stays green: the test that
/// would have caught it is not merely unwritten, it is unwritable.
Account _cash({
  required String name,
  required double balance,
  Currency currency = Currency.egp,
}) {
  final now = DateTime(2026, 3, 4);
  return Account(
    id: AccountId.generate(),
    name: name,
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.fromMajor(balance, currency),
    openingBalance: Money.fromMajor(balance, currency),
    currency: currency,
    createdAt: now,
    updatedAt: now,
  );
}

/// A credit card. [owed] is stated the way a user would say it - "I owe 12,000"
/// - and stored as the negative balance the sign convention calls for, so a
/// negative [owed] is an overpaid card.
///
/// [limit] is nullable and defaults to null on purpose: that is every card
/// migrated from before v8, and every card `AccountActions.create` makes today.
Account _card({
  required String name,
  required double owed,
  double? limit,
  Currency currency = Currency.egp,
  bool isActive = true,
}) {
  final now = DateTime(2026, 3, 4);
  return Account(
    id: AccountId.generate(),
    name: name,
    type: AccountType.creditCard,
    accountClass: AccountClass.liability,
    currentBalance: Money.fromMajor(-owed, currency),
    creditLimit: limit == null ? null : Money.fromMajor(limit, currency),
    openingBalance: Money.fromMajor(-owed, currency),
    currency: currency,
    isActive: isActive,
    createdAt: now,
    updatedAt: now,
  );
}

String _egp(double major) => Money.egpMajor(major).format();

void main() {
  Widget subject(List<Account> accounts, {Future<void>? gate}) {
    return ProviderScope(
      overrides: [
        accountRepositoryProvider
            .overrideWithValue(_FakeAccountRepository(accounts, gate: gate)),
        userPreferencesRepositoryProvider
            .overrideWithValue(_FakeUserPreferencesRepository()),
        // No envelopes keeps every figure on screen traceable to an account,
        // so a stray total cannot be blamed on the budget.
        currentEnvelopesProvider.overrideWith((ref) async => <Envelope>[]),
        needsReviewCountProvider.overrideWith((ref) async => 0),
      ],
      child: const MaterialApp(home: HomeScreen()),
    );
  }

  /// A surface tall enough that every sliver is built, so `findsNothing` means
  /// "not rendered" rather than "scrolled past the cache extent".
  void useTallSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  group('HomeScreen credit tile', () {
    testWidgets('no credit card means no credit tile', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject([_cash(name: 'CIB', balance: 10000)]));
      await tester.pumpAndSettle();

      // `availableCredit` is null here too, but for the other of its two
      // causes. Reading that null alone cannot tell this state from a card
      // with no limit on record, which is why the screen consults
      // `accountClass`.
      expect(find.byKey(homeCreditCardsKey), findsNothing);
      expect(find.byKey(homeNetPositionKey), findsNothing);
    });

    testWidgets('a card with a known limit shows owed, limit and available',
        (tester) async {
      useTallSurface(tester);
      final card = _card(name: 'CIB Titanium', owed: 12000, limit: 50000);
      await tester.pumpWidget(
        subject([_cash(name: 'CIB Current', balance: 10000), card]),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(homeCreditCardsKey), findsOneWidget);
      expect(find.text('CIB Titanium'), findsOneWidget);

      final row = find.byKey(homeCreditCardKey(card.id));
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text(_egp(12000))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text(_egp(50000))),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(homeCreditCardAvailableKey(card.id)),
          matching: find.text(_egp(38000)),
        ),
        findsOneWidget,
      );

      // And the same facts totalled.
      expect(
        find.descendant(
          of: find.byKey(homeCreditOwedKey),
          matching: find.text(_egp(12000)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(homeCreditAvailableKey),
          matching: find.text(_egp(38000)),
        ),
        findsOneWidget,
      );
      // Every card's limit is on record, so nothing is qualified.
      expect(find.byKey(homeCreditPartialLimitKey), findsNothing);
    });

    testWidgets('a card with no limit on record shows no available figure',
        (tester) async {
      useTallSurface(tester);
      final card = _card(name: 'Legacy Card', owed: 3000);
      await tester.pumpWidget(
        subject([_cash(name: 'CIB Current', balance: 10000), card]),
      );
      await tester.pumpAndSettle();

      // The debt is known and is shown. Only the headroom is missing.
      expect(find.byKey(homeCreditCardKey(card.id)), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(homeCreditCardKey(card.id)),
          matching: find.text(_egp(3000)),
        ),
        findsOneWidget,
      );

      // Neither per card nor in total, because there is nothing to total.
      expect(find.byKey(homeCreditCardAvailableKey(card.id)), findsNothing);
      expect(find.byKey(homeCreditAvailableKey), findsNothing);
      expect(find.byKey(homeCreditOverLimitKey), findsNothing);

      // The mutation this exists to catch: a missing limit rendered as zero,
      // or as a dash, reads as a maxed-out card the user must not pay down.
      // Scoped to the tile because "Spent this month" is a genuine zero and
      // always on screen.
      final tile = find.byKey(homeCreditCardsKey);
      expect(
        find.descendant(of: tile, matching: find.text(_egp(0))),
        findsNothing,
      );
      expect(find.descendant(of: tile, matching: find.text('-')), findsNothing);
      expect(find.descendant(of: tile, matching: find.text('—')), findsNothing);
    });

    testWidgets('some limits known and some not qualifies the total',
        (tester) async {
      useTallSurface(tester);
      final known = _card(name: 'CIB Titanium', owed: 12000, limit: 50000);
      final unknown = _card(name: 'Legacy Card', owed: 3000);
      await tester.pumpWidget(
        subject([_cash(name: 'CIB Current', balance: 10000), known, unknown]),
      );
      await tester.pumpAndSettle();

      // The total is real but partial, so it is shown and said to be partial.
      expect(
        find.descendant(
          of: find.byKey(homeCreditAvailableKey),
          matching: find.text(_egp(38000)),
        ),
        findsOneWidget,
      );
      expect(find.byKey(homeCreditPartialLimitKey), findsOneWidget);
      // The debt total is complete, and includes the card with no limit.
      expect(
        find.descendant(
          of: find.byKey(homeCreditOwedKey),
          matching: find.text(_egp(15000)),
        ),
        findsOneWidget,
      );
    });

    testWidgets('available credit joins no total the user could read as theirs',
        (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(
        subject([
          _cash(name: 'CIB Current', balance: 10000),
          _card(name: 'CIB Titanium', owed: 2000, limit: 50000),
        ]),
      );
      await tester.pumpAndSettle();

      // cash 10,000 - debt 2,000 = 8,000. Headroom of 48,000 is not a term.
      expect(
        find.descendant(
          of: find.byKey(homeNetPositionKey),
          matching: find.text(_egp(8000)),
        ),
        findsOneWidget,
      );
      // The cash figure is the account's own balance, untouched.
      expect(
        find.descendant(
          of: find.byKey(homeUnallocatedKey),
          matching: find.text(_egp(10000)),
        ),
        findsOneWidget,
      );

      // Every sum that would exist if headroom had been folded into a figure
      // the user reads as their own. None of them may appear anywhere on the
      // screen, which catches the mistake wherever it was made rather than
      // only in the widget expected to make it.
      for (final forbidden in <double>[
        58000, // cash + available
        56000, // net + available
        60000, // cash + limit
        50000 + 8000, // net + limit
      ]) {
        expect(
          find.text(_egp(forbidden)),
          findsNothing,
          reason: 'E$forbidden can only be a total that swallowed the '
              "bank's money",
        );
      }
      // 48,000 is legitimate, but only as the headroom figure itself: once on
      // the card's row and once in the total.
      expect(find.text(_egp(48000)), findsNWidgets(2));
    });

    testWidgets('no EGP account on file leaves every figure off',
        (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(
        subject([
          _card(
            name: 'Amex USD',
            owed: 500,
            limit: 3000,
            currency: Currency.usd,
          ),
        ]),
      );
      await tester.pumpAndSettle();

      // `netPositionProvider` answers null: there is nothing it can sum, and
      // an unsummable account is not evidence of what its owner holds. Zero
      // would be a claim.
      expect(find.byKey(homeCreditCardsKey), findsNothing);
      expect(find.byKey(homeNetPositionKey), findsNothing);
    });

    testWidgets('a foreign card is left off the totals it cannot join',
        (tester) async {
      useTallSurface(tester);
      final foreign = _card(
        name: 'Amex USD',
        owed: 500,
        limit: 3000,
        currency: Currency.usd,
      );
      await tester.pumpWidget(
        subject([
          _cash(name: 'CIB Current', balance: 10000),
          _card(name: 'CIB Titanium', owed: 2000, limit: 50000),
          foreign,
        ]),
      );
      await tester.pumpAndSettle();

      // `deriveNetPosition` skips it rather than converting it - there is no
      // exchange rate in this app - so listing its row under an EGP total
      // would show a debt the total silently does not contain.
      expect(find.byKey(homeCreditCardKey(foreign.id)), findsNothing);
      expect(find.text('Amex USD'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(homeCreditOwedKey),
          matching: find.text(_egp(2000)),
        ),
        findsOneWidget,
      );
      // And no note claiming the headroom total is partial: it covers every
      // card the tile is reporting.
      expect(find.byKey(homeCreditPartialLimitKey), findsNothing);
    });

    testWidgets('a cold start shows nothing rather than flashing a zero',
        (tester) async {
      useTallSurface(tester);
      // Held open deliberately. A read that resolves in a microtask never
      // renders its loading frame, so the frame this test is about would go
      // unexamined and a zero flashed there would ship unnoticed.
      final gate = Completer<void>();
      await tester.pumpWidget(
        subject(
          [
            _cash(name: 'CIB Current', balance: 10000),
            _card(name: 'CIB Titanium', owed: 2000, limit: 50000),
          ],
          gate: gate.future,
        ),
      );
      await tester.pump();

      // The loading frame answers null, the same as no accounts at all, and
      // null leaves the figures off rather than drawing them as zero.
      expect(find.byKey(homeNetPositionKey), findsNothing);
      expect(find.byKey(homeCreditCardsKey), findsNothing);
      expect(find.byKey(homeCreditOwedKey), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(homeNetPositionKey), findsOneWidget);
    });

    testWidgets('an overpaid card owes nothing rather than negative debt',
        (tester) async {
      useTallSurface(tester);
      final overpaid = _card(name: 'CIB Titanium', owed: -500, limit: 50000);
      await tester.pumpWidget(
        subject([
          _cash(name: 'CIB Current', balance: 10000),
          _card(name: 'QNB Card', owed: 2000, limit: 20000),
          overpaid,
        ]),
      );
      await tester.pumpAndSettle();

      // The 500 sitting on the overpaid card does not cancel the other card's
      // real debt, and does not become cash either.
      expect(
        find.descendant(
          of: find.byKey(homeCreditOwedKey),
          matching: find.text(_egp(2000)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(homeNetPositionKey),
          matching: find.text(_egp(8000)),
        ),
        findsOneWidget,
      );
      expect(find.text(_egp(1500)), findsNothing); // debt netted against it
      expect(find.text(_egp(10500)), findsNothing); // treated as cash
      // Its own row owes zero - a real figure here, not a stand-in for one
      // nobody supplied.
      expect(
        find.descendant(
          of: find.byKey(homeCreditCardKey(overpaid.id)),
          matching: find.text(_egp(0)),
        ),
        findsOneWidget,
      );
    });

    testWidgets('an over-limit card says how far over, not negative headroom',
        (tester) async {
      useTallSurface(tester);
      final over = _card(name: 'CIB Titanium', owed: 60000, limit: 50000);
      await tester.pumpWidget(
        subject([_cash(name: 'CIB Current', balance: 10000), over]),
      );
      await tester.pumpAndSettle();

      // There is no borrowing minus ten thousand pounds, so the slot that
      // means "still available" must not carry the figure.
      expect(find.byKey(homeCreditCardAvailableKey(over.id)), findsNothing);
      expect(find.byKey(homeCreditAvailableKey), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(homeCreditCardOverLimitKey(over.id)),
          matching: find.text(_egp(10000)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(homeCreditOverLimitKey),
          matching: find.text(_egp(10000)),
        ),
        findsOneWidget,
      );
      expect(find.text(_egp(-10000)), findsNothing);
      // And the debt still lands in the net position in full.
      expect(
        find.descendant(
          of: find.byKey(homeNetPositionKey),
          matching: find.text(_egp(-50000)),
        ),
        findsOneWidget,
      );
    });

    testWidgets('an over-limit card does not eat another card\'s headroom',
        (tester) async {
      useTallSurface(tester);
      final over = _card(name: 'QNB Card', owed: 60000, limit: 50000);
      final roomy = _card(name: 'CIB Titanium', owed: 12000, limit: 50000);
      await tester.pumpWidget(
        subject([_cash(name: 'CIB Current', balance: 10000), over, roomy]),
      );
      await tester.pumpAndSettle();

      // The bug the clamp closes, seen from the screen. The CIB card has
      // 38,000 the user can genuinely spend today, and the QNB card being
      // 10,000 over cannot take any of it away. Unclamped the total read
      // 28,000 - wrong about a card that is fine.
      expect(
        find.descendant(
          of: find.byKey(homeCreditAvailableKey),
          matching: find.text(_egp(38000)),
        ),
        findsOneWidget,
      );
      expect(find.text(_egp(28000)), findsNothing);
      // A real headroom figure is not displaced by the other card's overage:
      // the total slot means "what you can still spend", and here that is a
      // number, not nothing.
      expect(find.byKey(homeCreditOverLimitKey), findsNothing);

      // The overage is not lost - it is on the card that owes it, which is
      // where a warning belongs.
      expect(
        find.descendant(
          of: find.byKey(homeCreditCardOverLimitKey(over.id)),
          matching: find.text(_egp(10000)),
        ),
        findsOneWidget,
      );
      expect(find.byKey(homeCreditCardAvailableKey(over.id)), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(homeCreditCardAvailableKey(roomy.id)),
          matching: find.text(_egp(38000)),
        ),
        findsOneWidget,
      );
      expect(find.text(_egp(-10000)), findsNothing);
    });

    testWidgets('a card exactly at its limit is available zero, not over limit',
        (tester) async {
      useTallSurface(tester);
      final maxed = _card(name: 'QNB Card', owed: 50000, limit: 50000);
      await tester.pumpWidget(
        subject([_cash(name: 'CIB Current', balance: 10000), maxed]),
      );
      await tester.pumpAndSettle();

      // Zero here is a real figure and the true one: nothing left to borrow,
      // and nothing owed over the limit either. "Over limit by E£0.00" would
      // be a warning about something that has not happened.
      expect(find.byKey(homeCreditCardOverLimitKey(maxed.id)), findsNothing);
      expect(find.byKey(homeCreditOverLimitKey), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(homeCreditAvailableKey),
          matching: find.text(_egp(0)),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a card is not a page in the cash pager', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(
        subject([
          _cash(name: 'CIB Current', balance: 10000),
          _cash(name: 'QNB Savings', balance: 300),
          _card(name: 'CIB Titanium', owed: 2000, limit: 50000),
        ]),
      );
      await tester.pumpAndSettle();

      // Two cash accounts, two dots. The card is not somewhere money is held,
      // so swiping to it as though it were a balance is the original bug.
      final Row indicator =
          tester.widget(find.byKey(homeAccountPageIndicatorKey));
      expect(indicator.children, hasLength(2));
      // Its negative balance never appears as a headline figure.
      expect(find.text(_egp(-2000)), findsNothing);
    });

    testWidgets('an inactive card is neither debt nor a row', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(
        subject([
          _cash(name: 'CIB Current', balance: 10000),
          _card(name: 'Closed Card', owed: 4000, limit: 20000, isActive: false),
        ]),
      );
      await tester.pumpAndSettle();

      // A closed card is not debt the user is carrying.
      expect(find.byKey(homeCreditCardsKey), findsNothing);
      expect(find.text('Closed Card'), findsNothing);
    });
  });
}
