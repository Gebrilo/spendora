import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/application/services/parsing/message_parser_registry.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/parsed_transaction.dart';
import 'package:spendora/domain/entities/card.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/repositories/card_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/value_objects.dart';

class _MockTransactionRepository extends Mock implements TransactionRepository {}

class _MockAccountRepository extends Mock implements AccountRepository {}

class _MockBudgetPeriodRepository extends Mock
    implements BudgetPeriodRepository {}

class _MockCategorizationEngine extends Mock implements CategorizationEngine {}

class _MockEnvelopeSpendSync extends Mock implements EnvelopeSpendSync {}

/// In-memory stand-in for the `cards` table.
///
/// Written out rather than mocked because the one behaviour under test is what
/// [findByLast4] does when *two* rows match, and a `when(...).thenAnswer` that
/// returned a hand-fed list would be asserting against the fixture rather than
/// against the query. `cards.last4` carries no uniqueness constraint - see
/// `cardsLast4Index` - so this filters exactly as SQLite would and hands back
/// however many rows it finds.
class _FakeCardRepository implements CardRepository {
  _FakeCardRepository([List<Card>? cards]) : cards = [...?cards];

  List<Card> cards;

  @override
  Future<List<Card>> getAll() async => List<Card>.of(cards);

  @override
  Future<List<Card>> getByAccount(AccountId accountId) async =>
      cards.where((c) => c.accountId == accountId).toList();

  @override
  Future<List<Card>> findByLast4(String last4) async =>
      cards.where((c) => c.last4 == last4).toList();

  @override
  Future<Card?> getById(CardId id) async {
    for (final card in cards) {
      if (card.id == id) return card;
    }
    return null;
  }

  @override
  Future<Card> create(Card card) async {
    cards = [...cards, card];
    return card;
  }

  @override
  Future<Card> update(Card card) async {
    cards = [for (final c in cards) c.id == card.id ? card : c];
    return card;
  }

  @override
  Future<void> delete(CardId id) async {
    cards = [for (final c in cards) if (c.id != id) c];
  }
}

/// Which account an imported SMS is filed against, and what happens when the
/// question has no answer.
///
/// **The bug this file exists to pin.** `_resolveAccount` used to try the card
/// suffix against `Account.maskedCardDigits` and then, failing that, return
/// *the first bank account*. With two banks and four cards that is a coin toss
/// dressed as a decision, and it is how credit-card spending ended up draining
/// a current account: the charge posted, silently, to whichever bank account
/// happened to sort first. Nothing told the user.
///
/// **What the fixtures are shaped for.** Every account here is built from
/// independent parameters - institution, class, type and masked digits are all
/// separately settable, and a card's `last4` and `kind` are settable
/// independently of the account it points at. That is deliberate: the tests
/// that matter are the ones where the signals *disagree*, e.g. an account whose
/// institution says CIB while a registered card ending in the same digits says
/// QNB. A helper that could not express disagreement would let a reviewer swap
/// one predicate for another and keep the suite green.
///
/// **Categorization confidence is pinned high throughout** (see [confident]),
/// so `needsReview` in this file means one thing only: resolution refused to
/// guess. Left at the pipeline's usual low confidence, every assertion about
/// flagging would pass whether resolution flagged anything or not.
void main() {
  const envelopeId = EnvelopeId('env-groceries');
  final receivedAt = DateTime(2026, 3, 15, 9);

  /// Comfortably over [MessageIngestionService.autoConfirmThreshold], so a row
  /// that still lands in review landed there for the reason this file is about.
  const confident = 0.99;

  late _MockTransactionRepository transactionRepo;
  late _MockAccountRepository accountRepo;
  late _MockBudgetPeriodRepository periodRepo;
  late _MockCategorizationEngine categorizationEngine;
  late _MockEnvelopeSpendSync spendSync;
  late _FakeCardRepository cardRepo;

  /// The accounts the repository reports as active, in display order. The first
  /// is therefore the default account - the same rule `defaultAccountProvider`
  /// applies - which is what step 4 parks an unresolvable message on.
  late List<Account> activeAccounts;

  late Map<String, Transaction> stored;

  Account account({
    required String id,
    required String name,
    String? institution,
    AccountType type = AccountType.bank,
    AccountClass accountClass = AccountClass.asset,
    String? maskedCardDigits,
    bool isActive = true,
  }) {
    return Account(
      id: AccountId(id),
      name: name,
      type: type,
      institution: institution,
      accountClass: accountClass,
      currentBalance: Money.egp(1000000),
      openingBalance: Money.egp(1000000),
      currency: Currency.egp,
      maskedCardDigits: maskedCardDigits,
      isActive: isActive,
      createdAt: receivedAt,
      updatedAt: receivedAt,
    );
  }

  Card card({
    required String id,
    required String accountId,
    String? last4,
    CardKind kind = CardKind.credit,
  }) {
    return Card(
      id: CardId(id),
      accountId: AccountId(accountId),
      nickname: id,
      last4: last4,
      kind: kind,
      createdAt: receivedAt,
    );
  }

  RawFinancialMessage cibSms(String body) => RawFinancialMessage.fromSms(
        body: body,
        sender: 'CIB',
        receivedAt: receivedAt,
      );

  // Real CIB shapes, verified against CibMessageParser.
  //
  // A credit-card charge quotes the remaining *limit* and no balance; a debit
  // purchase quotes an available balance. That difference is the only thing in
  // an SMS that says which kind of card was used, and it is what step 2 reads.
  final creditCardSms = cibSms(
    'CIB: Your credit card ending with#7956 was charged for EGP 1338.00 '
    'at Instashop. Your available limit is EGP 48662.00',
  );
  final debitCardSms = cibSms(
    'CIB: Your account ending with#1234 was debited with EGP 250.00 '
    'at TALABAT. Your available balance is EGP 4500.00',
  );
  // Quotes a balance and names no card at all, so the suffix steps cannot fire
  // and step 2 is left to decide on the bank name alone.
  final plainCreditSms = cibSms(
    'CIB: EGP 5,000.00 has been credited to your account. '
    'Balance: EGP 12,000.00',
  );
  final salarySms = cibSms(
    'CIB: Salary of EGP 35,000.00 has been credited to your account. '
    'Balance: EGP 40,000.00',
  );

  setUpAll(() {
    registerFallbackValue(const BudgetPeriodId('fallback-period'));
    registerFallbackValue(const AccountId('fallback-account'));
    registerFallbackValue(Money.egp(0));
    registerFallbackValue(envelopeId);
    registerFallbackValue(
      Transaction.expense(
        accountId: const AccountId('fallback-account'),
        envelopeId: envelopeId,
        amount: Money.egp(1),
        transactionDate: DateTime(2026),
      ),
    );
  });

  setUp(() {
    transactionRepo = _MockTransactionRepository();
    accountRepo = _MockAccountRepository();
    periodRepo = _MockBudgetPeriodRepository();
    categorizationEngine = _MockCategorizationEngine();
    spendSync = _MockEnvelopeSpendSync();
    cardRepo = _FakeCardRepository();

    stored = {};
    activeAccounts = [];

    when(() => transactionRepo.findByHash(any())).thenAnswer(
      (i) async => stored[i.positionalArguments[0] as String],
    );
    when(() => transactionRepo.create(any())).thenAnswer((i) async {
      final transaction = i.positionalArguments[0] as Transaction;
      final hash = transaction.sourceReferenceHash;
      if (hash != null) stored[hash] = transaction;
      return transaction;
    });
    when(() => transactionRepo.latestWithReportedBalance(any()))
        .thenAnswer((_) async => null);
    when(() => transactionRepo.getAffectingAccount(any()))
        .thenAnswer((i) async {
      final id = i.positionalArguments[0] as AccountId;
      return stored.values.where((t) => t.accountId == id).toList();
    });

    when(() => accountRepo.getActive())
        .thenAnswer((_) async => List<Account>.of(activeAccounts));
    when(() => accountRepo.getById(any())).thenAnswer((i) async {
      final id = i.positionalArguments[0] as AccountId;
      for (final a in activeAccounts) {
        if (a.id == id) return a;
      }
      return null;
    });
    when(() => accountRepo.updateBalance(any(), any())).thenAnswer((_) async {});
    when(() => accountRepo.getCashAccount())
        .thenAnswer((_) async => account(id: 'acc-cash', name: 'Cash',
            type: AccountType.cash));

    when(() => periodRepo.getCurrent())
        .thenAnswer((_) async => BudgetPeriod.forMonth(year: 2026, month: 3));
    when(() => categorizationEngine.categorize(any(), any()))
        .thenAnswer((_) async => const CategorizationResult(
              envelopeId: envelopeId,
              confidence: confident,
              source: CategorizationSource.builtinRule,
            ));
    when(() => spendSync.sync(any())).thenAnswer((_) async {});
  });

  MessageIngestionService buildService() {
    return MessageIngestionService(
      parserRegistry: MessageParserRegistry(),
      categorizationEngine: categorizationEngine,
      transactionRepository: transactionRepo,
      accountRepository: accountRepo,
      budgetPeriodRepository: periodRepo,
      envelopeSpendSync: spendSync,
      cardRepository: cardRepo,
    );
  }

  /// The single row the pipeline stored, so a test can name the two facts it
  /// cares about: which account, and whether the app admitted it was unsure.
  Future<Transaction> ingest(RawFinancialMessage message) async {
    final result = await buildService().processMessage(message);
    expect(result, isA<IngestionSuccess>(),
        reason: 'the message must parse for its routing to be under test');
    return stored.values.single;
  }

  // ---------------------------------------------------------------------
  // Step 1: a registered card's last4.
  // ---------------------------------------------------------------------
  group('a registered card decides, whatever else the message says', () {
    test('the card wins over the bank name', () async {
      // The signals deliberately disagree. The message is from CIB and there
      // is a CIB credit card that step 2 would pick; the registered card says
      // QNB, and the registered card is the one statement about *this card*,
      // where the bank name is only a statement about the institution.
      //
      // No `masked_card_digits` here, and that is a decision rather than an
      // omission: digits on a *different* account are not a weaker rival for
      // the card to beat, they are a second answer to "which account", and two
      // answers is the contradiction under 'the two records of a card suffix
      // are one set of candidates'. The precedence being pinned here is over
      // the bank name only.
      activeAccounts = [
        account(
          id: 'acc-cib-current',
          name: 'CIB Current',
          institution: 'CIB',
        ),
        account(
          id: 'acc-cib-credit',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
        account(
          id: 'acc-qnb-credit',
          name: 'QNB Credit',
          institution: 'QNB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-qnb', accountId: 'acc-qnb-credit', last4: '7956'),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-qnb-credit'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('two cards ending in the same four digits resolve to neither',
        () async {
      // `cards.last4` is not unique and must not be: one user holding a debit
      // and a credit card both ending 1234 is an ordinary thing to hold. A
      // suffix that matches two cards is an unanswered question, so it is put
      // to the user rather than settled by row order.
      //
      // The unrelated account is first in display order, so it is the default
      // - which is where an unresolvable message is parked. Picking either
      // matched card instead would show up here as a different account *and*
      // as a confirmed status.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(
          id: 'acc-a',
          name: 'Card A account',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
        account(
          id: 'acc-b',
          name: 'Card B account',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-a', accountId: 'acc-a', last4: '7956'),
        card(id: 'card-b', accountId: 'acc-b', last4: '7956'),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-default'));
      expect(created.status, TransactionStatus.needsReview);
    });

    test('two cards on one account are not an ambiguity', () async {
      // The rule is "which account", not "which card". A user who has recorded
      // the same card twice, or two cards drawing on one account, has said
      // nothing ambiguous about where the money went.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(
          id: 'acc-card',
          name: 'Card account',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-1', accountId: 'acc-card', last4: '7956'),
        card(id: 'card-2', accountId: 'acc-card', last4: '7956'),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-card'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a card pointing at a deactivated account does not count as a match',
        () async {
      // Only active accounts are candidates at any step, so a card on a closed
      // account is not one of the two answers a suffix could have. Leaving it
      // in the count would make closing an old account *stop* resolution
      // working for the card that replaced it.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(
          id: 'acc-live',
          name: 'Live card',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-closed', accountId: 'acc-closed', last4: '7956'),
        card(id: 'card-live', accountId: 'acc-live', last4: '7956'),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-live'));
      expect(created.status, TransactionStatus.confirmed);
    });
  });

  // ---------------------------------------------------------------------
  // Step 1b: the legacy `Account.maskedCardDigits`.
  // ---------------------------------------------------------------------
  group("an account's own masked digits, for users who have no cards yet", () {
    test('they still beat the bank name', () async {
      // The `cards` table is empty for every existing install, and for those
      // users `masked_card_digits` is the only record of which account a card
      // suffix belongs to. Dropping it would take working resolution away from
      // exactly the people who already depend on it.
      //
      // The bank name is made to disagree on purpose: the message is from CIB
      // and the account carrying the digits is QNB's. A digit match is a
      // statement about this card; a bank match is a statement about the
      // institution, and cannot outrank it.
      activeAccounts = [
        account(id: 'acc-cib', name: 'CIB Current', institution: 'CIB'),
        account(
          id: 'acc-qnb',
          name: 'QNB Current',
          institution: 'QNB',
          maskedCardDigits: '1234',
        ),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-qnb'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('two accounts sharing masked digits resolve to neither', () async {
      // The same rule as two cards sharing a suffix, and for the same reason:
      // the column has never been unique either.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(id: 'acc-a', name: 'A', maskedCardDigits: '1234'),
        account(id: 'acc-b', name: 'B', maskedCardDigits: '1234'),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-default'));
      expect(created.status, TransactionStatus.needsReview);
    });
  });

  // ---------------------------------------------------------------------
  // Step 1 and 1b are one step: the two stores are counted together.
  // ---------------------------------------------------------------------
  group('the two records of a card suffix are one set of candidates', () {
    test('a card and an account carrying the same suffix resolve to neither',
        () async {
      // The hole this group exists to close. `cards` used to be consulted
      // first and `masked_card_digits` only when it came back empty, so this
      // shape - a debit card registered as a `cards` row ending 1234, and a
      // credit-card account carrying 1234 in its own column - resolved
      // straight to the debit account with full confidence. The second answer
      // was never looked at, so the two-match rule never saw it.
      //
      // It was unreachable until the account and card creation forms shipped.
      // A user can now enter both, and two accounts answering to one suffix is
      // the contradiction the rule is about, whichever table each answer came
      // from.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(id: 'acc-debit', name: 'CIB Current', institution: 'CIB'),
        account(
          id: 'acc-credit',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
          maskedCardDigits: '1234',
        ),
      ];
      cardRepo.cards = [
        card(
          id: 'card-debit',
          accountId: 'acc-debit',
          last4: '1234',
          kind: CardKind.debit,
        ),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-default'),
          reason: 'parked on the default account, which is all it is');
      expect(created.status, TransactionStatus.needsReview);
    });

    test('the collision is refused whichever store the message would suit',
        () async {
      // The mirror of the test above, with a credit-card charge instead of a
      // debit purchase. Neither the kind of card recorded nor the kind of
      // message that arrived may break the tie: a rule that let a charge fall
      // to the credit-card side would be picking a winner by the very
      // reasoning - "this one looks more likely" - the two-match rule exists
      // to forbid.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(id: 'acc-debit', name: 'CIB Current', institution: 'CIB'),
        account(
          id: 'acc-credit',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
          maskedCardDigits: '7956',
        ),
      ];
      cardRepo.cards = [
        card(
          id: 'card-debit',
          accountId: 'acc-debit',
          last4: '7956',
          kind: CardKind.debit,
        ),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-default'));
      expect(created.status, TransactionStatus.needsReview);
    });

    test('both stores naming one account are one candidate, not two',
        () async {
      // The dedupe the merge turns on. A user who registered a card *and*
      // filled in the account's masked digits has said one thing twice, and
      // counting records rather than accounts would turn their tidiest data
      // entry into a permanent review item.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(
          id: 'acc-mine',
          name: 'CIB Current',
          institution: 'CIB',
          maskedCardDigits: '1234',
        ),
      ];
      cardRepo.cards = [
        card(
          id: 'card-mine',
          accountId: 'acc-mine',
          last4: '1234',
          kind: CardKind.debit,
        ),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-mine'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('two cards on one account plus its own digits are still one answer',
        () async {
      // Every way of saying the same thing at once. Three records, one
      // account, no ambiguity - because the question is which account, and all
      // three give the same answer.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(
          id: 'acc-mine',
          name: 'CIB Current',
          institution: 'CIB',
          maskedCardDigits: '1234',
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-1', accountId: 'acc-mine', last4: '1234',
            kind: CardKind.debit),
        card(id: 'card-2', accountId: 'acc-mine', last4: '1234',
            kind: CardKind.debit),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-mine'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a card on a closed account cannot contest an account that answers',
        () async {
      // The exclusions survive the merge. An inactive account is not one of
      // the answers a suffix could have at any step, so a card pointing at one
      // must not be counted as the second match that refuses the first -
      // closing an old account would otherwise stop resolution working for the
      // account that replaced it.
      activeAccounts = [
        account(id: 'acc-default', name: 'Default Current', institution: 'CIB'),
        account(
          id: 'acc-live',
          name: 'CIB Current',
          institution: 'CIB',
          maskedCardDigits: '1234',
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-closed', accountId: 'acc-closed', last4: '1234',
            kind: CardKind.debit),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-live'));
      expect(created.status, TransactionStatus.confirmed);
    });
  });

  // ---------------------------------------------------------------------
  // Step 2: the bank name plus the kind of card the message implies.
  // ---------------------------------------------------------------------
  group('the bank name and the kind of card the message implies', () {
    test('the bank name picks between two current accounts', () async {
      // CIB's account is second in display order, so the old "first bank
      // account" fallback would have answered QNB.
      activeAccounts = [
        account(id: 'acc-qnb', name: 'QNB Current', institution: 'QNB'),
        account(id: 'acc-cib', name: 'CIB Current', institution: 'CIB'),
      ];

      final created = await ingest(plainCreditSms);

      expect(created.accountId, const AccountId('acc-cib'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a credit-card charge lands on the card, not the current account',
        () async {
      // The defect, stated as a test. Before this change the suffix 7956
      // matched nothing, so the message fell to "the first bank account" and
      // E£1,338 of borrowing was recorded as cash leaving the current account.
      //
      // Nothing here distinguishes the two accounts except their class and
      // what the message quotes: a credit-card charge reports the remaining
      // *limit*, never a balance, and that is the only thing in the body that
      // says which card was used.
      activeAccounts = [
        account(id: 'acc-current', name: 'CIB Current', institution: 'CIB'),
        account(
          id: 'acc-card',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-card'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a debit purchase lands on the current account, not the card',
        () async {
      // The mirror of the test above, and it is what stops the fix being "send
      // card-shaped messages to the credit card". A quoted available balance
      // is money held, so it is the asset account's.
      activeAccounts = [
        account(
          id: 'acc-card',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
        account(id: 'acc-current', name: 'CIB Current', institution: 'CIB'),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-current'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a CIB card charge never lands on QNB', () async {
      // Two banks, four accounts, and QNB sorts first - so it is the default,
      // and any fallback, guess or off-by-one lands there visibly. The brief's
      // worked example.
      activeAccounts = [
        account(id: 'acc-qnb-current', name: 'QNB Current',
            institution: 'QNB'),
        account(
          id: 'acc-qnb-credit',
          name: 'QNB Credit',
          institution: 'QNB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
        account(id: 'acc-cib-current', name: 'CIB Current',
            institution: 'CIB'),
        account(
          id: 'acc-cib-credit',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-cib-credit'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('and a CIB debit purchase lands on the CIB current account',
        () async {
      // Same four accounts, and the only thing that has changed is which
      // figure the bank quoted. Both halves are needed: a rule that read the
      // bank and ignored the class would answer this one correctly by
      // accident and the one above wrongly.
      activeAccounts = [
        account(id: 'acc-qnb-current', name: 'QNB Current',
            institution: 'QNB'),
        account(
          id: 'acc-qnb-credit',
          name: 'QNB Credit',
          institution: 'QNB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
        account(id: 'acc-cib-current', name: 'CIB Current',
            institution: 'CIB'),
        account(
          id: 'acc-cib-credit',
          name: 'CIB Credit',
          institution: 'CIB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-cib-current'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('the institution is matched whole, not by initials', () async {
      // 'CIB' must not claim an account filed under 'QNB ALAHLI' or 'HSBC'
      // because three letters happen to appear somewhere. Two accounts here,
      // neither of them CIB's, so the right answer is to admit as much.
      activeAccounts = [
        account(id: 'acc-a', name: 'A', institution: 'QNB'),
        account(id: 'acc-b', name: 'B', institution: 'Banque du Caire (CIBC)'),
      ];

      final created = await ingest(plainCreditSms);

      expect(created.status, TransactionStatus.needsReview);
    });

    test('the institution is matched ignoring case and surrounding space',
        () async {
      activeAccounts = [
        account(id: 'acc-qnb', name: 'QNB Current', institution: 'QNB'),
        account(id: 'acc-cib', name: 'CIB Current', institution: ' cib '),
      ];

      final created = await ingest(plainCreditSms);

      expect(created.accountId, const AccountId('acc-cib'));
      expect(created.status, TransactionStatus.confirmed);
    });
  });

  // ---------------------------------------------------------------------
  // Step 3: the only account it could be.
  // ---------------------------------------------------------------------
  group('the only account it could be', () {
    test('an existing user with one account and no cards still resolves',
        () async {
      // The degradation that matters most: `cards` is empty on every install
      // that exists today, and most of those installs have exactly one
      // account. Nothing about them may get worse.
      activeAccounts = [account(id: 'acc-only', name: 'My Bank')];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-only'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('a lone asset account does not absorb a credit-card charge',
        () async {
      // The user has a credit card in real life and has not added it here.
      // "There is only one account, so it must be that one" is precisely the
      // reasoning that drained the current account, and it is wrong for the
      // same reason: the message is about money borrowed, and no account here
      // records borrowing.
      activeAccounts = [
        account(id: 'acc-only', name: 'My Bank', institution: 'CIB'),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-only'));
      expect(created.status, TransactionStatus.needsReview);
    });

    test('a lone credit card takes the charge even under another bank',
        () async {
      // The bank name does not match, so step 2 cannot fire; there is exactly
      // one account that records borrowing, so step 3 can. Worth pinning as a
      // deliberate decision rather than a side effect: it is the same
      // uniqueness argument as the single-account case, applied within the
      // class the message implies.
      activeAccounts = [
        account(
          id: 'acc-card',
          name: 'QNB Credit',
          institution: 'QNB',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];

      final created = await ingest(creditCardSms);

      expect(created.accountId, const AccountId('acc-card'));
      expect(created.status, TransactionStatus.confirmed);
    });
  });

  // ---------------------------------------------------------------------
  // Step 4: flagged, never guessed.
  // ---------------------------------------------------------------------
  group('an unresolvable message is flagged, not guessed', () {
    /// Three current accounts at two banks, the message's bank matching two of
    /// them. Nothing can single one out, and QNB sorts first so it is the
    /// default an unresolved message is parked on.
    void twoAccountsAtTheSameBank() {
      activeAccounts = [
        account(id: 'acc-qnb', name: 'QNB Current', institution: 'QNB'),
        account(id: 'acc-cib-1', name: 'CIB Salary', institution: 'CIB'),
        account(id: 'acc-cib-2', name: 'CIB Joint', institution: 'CIB'),
      ];
    }

    test('it is parked on the default account and marked for review',
        () async {
      twoAccountsAtTheSameBank();

      final created = await ingest(plainCreditSms);

      // It has to be stored somewhere - the row is the thing the user
      // reviews - and the default account is where the rest of the app
      // already puts a transaction nobody assigned. What is new is that it
      // says so.
      expect(created.accountId, const AccountId('acc-qnb'));
      expect(created.status, TransactionStatus.needsReview);
    });

    test('the result reports it as needing review', () async {
      twoAccountsAtTheSameBank();

      final result = await buildService().processMessage(plainCreditSms);

      expect((result as IngestionSuccess).needsReview, isTrue);
    });

    test('income is flagged too when the account is unknown', () async {
      // `_determineStatus` confirms income outright, whatever the
      // categorization engine made of it, and that rule is right about
      // *categorisation*: there is no envelope a salary should match. It says
      // nothing about which account the salary arrived in. An unresolved
      // account outranks it, or a salary would be filed confidently against a
      // guessed bank and never questioned.
      twoAccountsAtTheSameBank();

      final created = await ingest(salarySms);

      expect(created.transactionType, TransactionType.income);
      expect(created.status, TransactionStatus.needsReview);
    });

    test('the first bank account is no longer a fallback', () async {
      // The deleted rule, stated so it cannot come back. Two asset accounts,
      // the first of them `AccountType.bank`, and a message whose bank matches
      // neither: the old code returned that first bank account with full
      // confidence.
      activeAccounts = [
        account(id: 'acc-bank', name: 'QNB Current', institution: 'QNB'),
        account(
          id: 'acc-savings',
          name: 'QNB Savings',
          institution: 'QNB',
          type: AccountType.savings,
        ),
      ];

      final created = await ingest(plainCreditSms);

      expect(created.status, TransactionStatus.needsReview);
    });

    test('a user with no accounts at all gets the cash account, flagged',
        () async {
      // `getCashAccount` creates one on demand, so there is somewhere to put
      // the row. It is not an answer to "which account did this touch?" - the
      // user has told us about none - so it is flagged like any other guess.
      activeAccounts = [];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-cash'));
      expect(created.status, TransactionStatus.needsReview);
    });
  });

  // ---------------------------------------------------------------------
  // The one string the parser and the router have to agree on.
  // ---------------------------------------------------------------------
  group('the available-limit metadata key', () {
    test('is the key CibMessageParser actually writes', () {
      // Nothing links the two at compile time: the parser writes the literal
      // and `_impliedAccountClass` reads `availableLimitMetadataKey`. Rename
      // either and this pipeline silently stops being able to tell a
      // credit-card charge from a debit purchase - no error, no failing type
      // check, just credit-card spending filed against current accounts again,
      // which is the whole bug. This is the assertion that fails instead.
      //
      // Asserted through the real parser rather than against a second copy of
      // the string, so it pins what is produced and not what someone typed
      // twice.
      final result = MessageParserRegistry().parseMessage(creditCardSms);

      expect(result, isA<ParseSuccess>());
      expect(
        (result as ParseSuccess).transaction.metadata,
        contains(availableLimitMetadataKey),
      );
    });

    test('is absent from a message that quotes a balance instead', () {
      // The other half: the key has to *discriminate*. A test that only
      // checked it was present would pass against a parser that attached it to
      // everything, and routing would then send every message to the credit
      // card.
      final result = MessageParserRegistry().parseMessage(debitCardSms);

      expect(result, isA<ParseSuccess>());
      final parsed = (result as ParseSuccess).transaction;
      expect(parsed.metadata, isNot(contains(availableLimitMetadataKey)));
      expect(parsed.balanceAfter, isNotNull);
    });
  });

  // ---------------------------------------------------------------------
  // The steps are ordered, and the order is the design.
  // ---------------------------------------------------------------------
  group('the order of the steps', () {
    test('a card suffix that matches nothing does not veto the later steps',
        () async {
      // A message naming a card we do not know about is not unresolvable on
      // that account alone; the bank and the implied kind may still answer.
      // Short-circuiting on "the suffix found nothing" would flag most of an
      // existing user's history.
      activeAccounts = [
        account(id: 'acc-qnb', name: 'QNB Current', institution: 'QNB'),
        account(id: 'acc-cib', name: 'CIB Current', institution: 'CIB'),
      ];
      cardRepo.cards = [
        card(id: 'card-other', accountId: 'acc-cib', last4: '9999'),
      ];

      final created = await ingest(debitCardSms);

      expect(created.accountId, const AccountId('acc-cib'));
      expect(created.status, TransactionStatus.confirmed);
    });

    test('an ambiguous suffix is not rescued by the later steps', () async {
      // The other half of the rule above, and the distinction is the whole
      // point: "no card matched" is a gap the bank name may fill, "two cards
      // matched" is a contradiction it may not. Here the bank name would
      // happily answer - one CIB account, and the message is from CIB - and
      // must not be allowed to, because a suffix that names two cards has
      // already told us the message is about a card that is not it.
      activeAccounts = [
        account(id: 'acc-cib', name: 'CIB Current', institution: 'CIB'),
        account(
          id: 'acc-a',
          name: 'A',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
        account(
          id: 'acc-b',
          name: 'B',
          type: AccountType.creditCard,
          accountClass: AccountClass.liability,
        ),
      ];
      cardRepo.cards = [
        card(id: 'card-a', accountId: 'acc-a', last4: '1234'),
        card(id: 'card-b', accountId: 'acc-b', last4: '1234'),
      ];

      final created = await ingest(debitCardSms);

      expect(created.status, TransactionStatus.needsReview);
      expect(created.accountId, const AccountId('acc-cib'),
          reason: 'parked on the default account, which is all it is');
    });
  });
}
