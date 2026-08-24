import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion_service.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/application/services/parsing/message_parser_registry.dart';
import 'package:spendora/core/constants/transaction_labels.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/merchant_rule.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/merchant_rule_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/value_objects.dart';

class _MockTransactionRepository extends Mock implements TransactionRepository {}

class _MockAccountRepository extends Mock implements AccountRepository {}

class _MockBudgetPeriodRepository extends Mock
    implements BudgetPeriodRepository {}

class _MockEnvelopeRepository extends Mock implements EnvelopeRepository {}

class _MockMerchantRuleRepository extends Mock
    implements MerchantRuleRepository {}

class _MockEnvelopeSpendSync extends Mock implements EnvelopeSpendSync {}

/// What an SMS import ends up filed under, and what the user is told about it.
///
/// The parser and the [CategorizationEngine] are both real here. The bug these
/// tests were written for lived exactly in the seam between them - the parser
/// produced a perfectly good "CARREFOUR MAADI", and the engine still returned
/// no envelope - so a stubbed engine would have kept every one of them passing
/// while the user's Carrefour spend went on arriving uncategorized.
///
/// Only the repositories are mocked: they stand in for the tables, and the
/// merchant-rule table is deliberately left *empty*, which is the state a real
/// install starts in and the state the regression depended on.
void main() {
  final receivedAt = DateTime(2026, 3, 15, 9);
  final period = BudgetPeriod.forMonth(year: 2026, month: 3);

  late _MockTransactionRepository transactionRepo;
  late _MockAccountRepository accountRepo;
  late _MockBudgetPeriodRepository periodRepo;
  late _MockEnvelopeRepository envelopeRepo;
  late _MockMerchantRuleRepository ruleRepo;
  late _MockEnvelopeSpendSync spendSync;

  /// The envelopes the budget holds. Reassigned by tests that need a budget
  /// missing one of the categories the shipped table names.
  late List<Envelope> envelopes;

  /// The transaction the pipeline last wrote.
  Transaction? stored;

  Envelope envelopeNamed(String name) =>
      envelopes.firstWhere((envelope) => envelope.name == name);

  final bankAccount = Account(
    id: const AccountId('acc-1'),
    name: 'CIB Current',
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.egp(4000000),
    openingBalance: Money.egp(4000000),
    currency: Currency.egp,
    maskedCardDigits: '1234',
    createdAt: receivedAt,
    updatedAt: receivedAt,
  );

  RawFinancialMessage cibSms(String body) => RawFinancialMessage.fromSms(
        body: body,
        sender: 'CIB',
        receivedAt: receivedAt,
      );

  /// A CIB card-purchase SMS naming [merchant]. Verified against
  /// CibMessageParser: this shape classifies as a purchase and the merchant
  /// survives extraction verbatim.
  RawFinancialMessage purchaseAt(String merchant) => cibSms(
        'Your card ending 1234 was charged EGP 250.50 at $merchant '
        'on 15/03/2025.',
      );

  setUpAll(() {
    registerFallbackValue(const EnvelopeId('fallback-envelope'));
    registerFallbackValue(const BudgetPeriodId('fallback-period'));
    registerFallbackValue(const AccountId('fallback-account'));
    registerFallbackValue(Money.egp(0));
    registerFallbackValue(
      Transaction.expense(
        accountId: const AccountId('acc-1'),
        envelopeId: const EnvelopeId('fallback-envelope'),
        amount: Money.egp(1),
        transactionDate: DateTime(2026),
      ),
    );
  });

  setUp(() {
    transactionRepo = _MockTransactionRepository();
    accountRepo = _MockAccountRepository();
    periodRepo = _MockBudgetPeriodRepository();
    envelopeRepo = _MockEnvelopeRepository();
    ruleRepo = _MockMerchantRuleRepository();
    spendSync = _MockEnvelopeSpendSync();
    stored = null;

    envelopes = [
      for (final spec in DefaultEnvelopes.defaults)
        Envelope.create(
          name: spec.name,
          icon: spec.icon,
          budgetPeriodId: period.id,
          allocatedAmount: Money.egp(100000),
        ),
    ];

    when(() => transactionRepo.findByHash(any())).thenAnswer((_) async => null);
    when(() => transactionRepo.create(any())).thenAnswer((invocation) async {
      stored = invocation.positionalArguments[0] as Transaction;
      return stored!;
    });
    when(() => accountRepo.getActive()).thenAnswer((_) async => [bankAccount]);
    when(() => accountRepo.getById(any())).thenAnswer((_) async => bankAccount);
    // Ingestion derives the account balance after storing. This suite is about
    // merchant naming and envelope routing, so the queries behind that find
    // nothing and the balance is left where it is.
    when(() => transactionRepo.latestWithReportedBalance(any()))
        .thenAnswer((_) async => null);
    when(() => transactionRepo.getAffectingAccount(any()))
        .thenAnswer((_) async => <Transaction>[]);
    when(() => accountRepo.updateBalance(any(), any()))
        .thenAnswer((_) async {});
    when(() => periodRepo.getCurrent()).thenAnswer((_) async => period);
    // Ingestion files a row against the period containing the *transaction's*
    // date, and these fixtures are dated March 2025 against a March 2026
    // period - see `purchaseAt`. Answering with the seeded period is what keeps
    // this suite about merchant routing rather than about a user whose budget
    // does not reach back that far, which `envelope_period_scope_test.dart`
    // covers on its own.
    when(() => periodRepo.getByDate(any())).thenAnswer((_) async => period);
    when(() => envelopeRepo.getActiveByBudgetPeriod(any()))
        .thenAnswer((_) async => envelopes);
    // An install that has never taught the app anything: no user rules, no
    // learned rules, and - because nothing ever seeded them - no built-in rows.
    when(() => ruleRepo.getActive()).thenAnswer((_) async => <MerchantRule>[]);
    when(() => spendSync.sync(any())).thenAnswer((_) async {});
  });

  CategorizationEngine buildEngine() => CategorizationEngine(
        ruleRepository: ruleRepo,
        envelopeRepository: envelopeRepo,
      );

  MessageIngestionService buildService() => MessageIngestionService(
        parserRegistry: MessageParserRegistry(),
        categorizationEngine: buildEngine(),
        transactionRepository: transactionRepo,
        accountRepository: accountRepo,
        budgetPeriodRepository: periodRepo,
        envelopeSpendSync: spendSync,
      );

  group('CategorizationEngine shipped merchant table', () {
    test('files a known Egyptian merchant with no rules stored at all',
        () async {
      final result = await buildEngine().categorize('CARREFOUR MAADI', period.id);

      expect(result.envelopeId, envelopeNamed('Groceries').id);
      expect(result.source, CategorizationSource.builtinRule);
    });

    test('suggests rather than confirms, so the user still sees it', () async {
      final result = await buildEngine().categorize('CARREFOUR MAADI', period.id);

      expect(
        result.confidence,
        lessThan(MessageIngestionService.autoConfirmThreshold),
      );
    });

    test('matches a multi-word entry such as "pizza hut"', () async {
      final result =
          await buildEngine().categorize('PIZZA HUT NASR CITY', period.id);

      expect(result.envelopeId, envelopeNamed('Dining').id);
    });

    test('matches an entry the merchant spells with punctuation', () async {
      // The table says "mcdonalds"; normalization says "McDonald's".
      final result =
          await buildEngine().categorize('MCDONALDS HELIOPOLIS', period.id);

      expect(result.envelopeId, envelopeNamed('Dining').id);
    });

    test('does not let a short entry match inside a longer word', () async {
      // "rahma" ends in the table's "h&m". Matching on raw substrings files an
      // Egyptian grocer under Shopping; matching on words leaves it to the
      // "market" heuristic, which gets it right.
      final result =
          await buildEngine().categorize('RAHMA MARKET', period.id);

      expect(result.envelopeId, envelopeNamed('Groceries').id);
      expect(result.source, CategorizationSource.heuristic);
    });

    test('assigns nothing when the budget lacks the category it names',
        () async {
      envelopes = envelopes
          .where((envelope) => envelope.name != 'Groceries')
          .toList();

      final result = await buildEngine().categorize('CARREFOUR MAADI', period.id);

      expect(result.envelopeId, isNull);
      expect(result.source, CategorizationSource.none);
    });

    test('leaves a merchant nobody ships a rule for uncategorized', () async {
      final result =
          await buildEngine().categorize('ZAHRAA BOOKSHOP', period.id);

      expect(result.envelopeId, isNull);
      expect(result.confidence, 0.0);
    });
  });

  group('MessageIngestionService naming and routing', () {
    test('an SMS purchase reaches the envelope its merchant belongs to',
        () async {
      await buildService().processMessage(purchaseAt('CARREFOUR MAADI'));

      expect(stored?.envelopeId, envelopeNamed('Groceries').id);
    });

    test('a suggested envelope still routes the import into review', () async {
      final result =
          await buildService().processMessage(purchaseAt('CARREFOUR MAADI'));

      expect(stored?.status, TransactionStatus.needsReview);
      expect((result as IngestionSuccess).needsReview, isTrue);
    });

    test('stores the canonical merchant spelling, not the bank shouting',
        () async {
      await buildService().processMessage(purchaseAt('CARREFOUR MAADI'));

      expect(stored?.merchantNormalized, 'Carrefour');
      expect(stored?.displayMerchant, 'Carrefour');
    });

    test('names an unreadable merchant as a merchant, not as a category',
        () async {
      // Same purchase wording with no "at <merchant>" clause, so the parser
      // has no merchant to report.
      final result = await buildService().processMessage(
        cibSms('Your card ending 1234 was charged EGP 250.50 on 15/03/2025.'),
      );

      expect(stored?.merchantRaw, isNull);
      expect(
        (result as IngestionSuccess).description,
        contains(TransactionLabels.unknownMerchant),
      );
    });
  });
}
