import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/providers/notification_providers.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/notifications/app_notification.dart';
import 'package:spendora/application/services/notifications/fake_notification_service.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/card.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/budget_period_repository.dart';
import 'package:spendora/domain/repositories/card_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';
import 'package:spendora/domain/value_objects/value_objects.dart';
import '../../test_utils/fake_budget_periods.dart';

class _MockEnvelopeRepository extends Mock implements EnvelopeRepository {}

class _MockTransactionRepository extends Mock
    implements TransactionRepository {}

class _MockAccountRepository extends Mock implements AccountRepository {}

class _MockBudgetPeriodRepository extends Mock
    implements BudgetPeriodRepository {}

/// A user with no accounts on record.
///
/// Overridden rather than left to the real repository for the same reason
/// [_NoCardsRepository] is: the unoverridden one opens the on-disk database,
/// and `EnvelopeSpendSync` now reads the accounts to find each transaction's
/// opening-balance date. No account means no account states one, so every
/// transaction assigned to an envelope still counts - which is what these
/// alert-threshold figures were written against.
class _NoAccountsRepository implements AccountRepository {
  const _NoAccountsRepository();

  @override
  Future<List<Account>> getAll() async => const <Account>[];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _MockCategorizationEngine extends Mock implements CategorizationEngine {}

/// A user who has registered no cards - which is every install that exists
/// today, the `cards` table having shipped empty.
///
/// Overridden rather than left to the real repository because the unoverridden
/// one opens the on-disk database, and this suite is about notifications. The
/// answers it gives are the ones an empty table gives, so account resolution
/// falls through to the account's own masked digits exactly as it does in
/// production for these users - see `MessageIngestionService._resolveAccount`.
class _NoCardsRepository implements CardRepository {
  const _NoCardsRepository();

  @override
  Future<List<Card>> getAll() async => const <Card>[];

  @override
  Future<List<Card>> getByAccount(AccountId accountId) async => const <Card>[];

  @override
  Future<List<Card>> findByLast4(String last4) async => const <Card>[];

  @override
  Future<Card?> getById(CardId id) async => null;

  @override
  Future<Card> create(Card card) async => throw UnimplementedError();

  @override
  Future<Card> update(Card card) async => throw UnimplementedError();

  @override
  Future<void> delete(CardId id) async {}
}

class _MockEnvelopeSpendSync extends Mock implements EnvelopeSpendSync {}

/// Preferences held in memory, counting reads.
///
/// The read count is the whole point of the caching assertions below: the
/// dispatcher is asked for the warning threshold once per envelope, and what
/// must not happen is one SQLite round-trip per envelope behind it.
class _CountingPreferencesRepository implements UserPreferencesRepository {
  _CountingPreferencesRepository(this._preferences);

  UserPreferences _preferences;

  /// How many times [get] has been called.
  int reads = 0;

  @override
  Future<UserPreferences> get() async {
    reads++;
    return _preferences;
  }

  @override
  Future<UserPreferences> update(UserPreferences preferences) async {
    _preferences = preferences;
    return _preferences;
  }

  @override
  Future<void> completeOnboarding() async {
    _preferences = _preferences.copyWith(onboardingCompleted: true);
  }

  @override
  Future<UserPreferences> reset() async {
    _preferences = UserPreferences.defaults();
    return _preferences;
  }

  @override
  Stream<UserPreferences> watch() => Stream<UserPreferences>.value(
        _preferences,
      );
}

/// A [FakeNotificationService] that fails the test on a pre-`init()` delivery.
///
/// `LocalNotificationService` only asserts this in debug builds, and the
/// consequences in release are invisible: Android discards a post to a channel
/// it was never told about, and an uninitialised `tz.local` is `Etc/UTC`, which
/// puts every schedule two or three hours early in Egypt. Asserting it here is
/// what proves the wiring awaits `init()` rather than hoping a startup hook ran
/// first.
/// A strict fake whose `init()` throws its first [failures] times.
///
/// Models the one thing that turns the whole notification subsystem off with
/// no exception anyone sees: `tz_data.initializeTimeZones()` or the Android
/// channel creation inside `LocalNotificationService.init` throwing once at
/// launch. The retry has to work, because nothing invalidates
/// `notificationStartupProvider` - it runs once per app start and never again.
class _FlakyInitNotificationService extends _StrictFakeNotificationService {
  _FlakyInitNotificationService({required this.failures});

  /// How many further `init()` calls should throw.
  int failures;

  /// How many times `init()` has been attempted, successful or not.
  int initAttempts = 0;

  @override
  Future<void> init() async {
    initAttempts++;
    if (failures > 0) {
      failures--;
      throw StateError('time zone database unavailable');
    }
    await super.init();
  }
}

class _StrictFakeNotificationService extends FakeNotificationService {
  @override
  Future<void> show(AppNotification notification) {
    _requireInitialized('show');
    return super.show(notification);
  }

  @override
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  }) {
    _requireInitialized('scheduleWeekly');
    return super.scheduleWeekly(notification, weekday: weekday, hour: hour);
  }

  @override
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  }) {
    _requireInitialized('scheduleMonthly');
    return super.scheduleMonthly(
      notification,
      dayOfMonth: dayOfMonth,
      hour: hour,
    );
  }

  @override
  Future<void> cancel(int id) {
    _requireInitialized('cancel');
    return super.cancel(id);
  }

  void _requireInitialized(String method) {
    expect(
      initialized,
      isTrue,
      reason: '$method() ran before init() completed. On a device the '
          'channels would not exist and the post would be dropped silently.',
    );
  }
}

/// Wiring between the notification-agnostic services and the delivery layer.
///
/// Everything here is driven through a `ProviderContainer` rather than by
/// constructing the services by hand, because the wiring *is* what is under
/// test: `envelope_spend_sync_alerts_test.dart` already proves the service
/// raises an alert once per crossing, and `summary_scheduler_test.dart` already
/// proves `reschedule` registers the right two schedules. What neither can see
/// is whether anything ever connects them to a notification, which until now
/// nothing did.
void main() {
  const EnvelopeId groceriesId = EnvelopeId('env-groceries');
  const EnvelopeId fuelId = EnvelopeId('env-fuel');
  const EnvelopeId transportId = EnvelopeId('env-transport');
  const AccountId accountId = AccountId('acc-1');
  const BudgetPeriodId periodId = BudgetPeriodId('period-1');
  final DateTime fixedDate = DateTime(2026, 3, 15, 9);

  late _MockEnvelopeRepository envelopeRepo;
  late _MockTransactionRepository transactionRepo;
  late _CountingPreferencesRepository preferencesRepo;
  late _StrictFakeNotificationService notifications;

  /// Envelope rows, keyed by id. Writes through `updateSpentAmount` are visible
  /// to the next `getById`, so the evaluator sees the post-transaction figure.
  late Map<String, Envelope> envelopeRows;

  /// `envelopes.last_alert_level`, keyed by envelope id.
  late Map<String, int> alertLevels;

  /// Transactions assigned to each envelope.
  late Map<String, List<Transaction>> envelopeTransactions;

  Envelope envelopeRow({
    required EnvelopeId id,
    required String name,
    required int allocatedMinor,
  }) {
    return Envelope(
      id: id,
      name: name,
      icon: 'shopping_cart',
      budgetPeriodId: periodId,
      allocatedAmount: Money.egp(allocatedMinor),
      spentAmount: Money.zero(Currency.egp),
      rolloverMode: RolloverMode.positiveOnly,
      rolloverAmount: Money.zero(Currency.egp),
      createdAt: fixedDate,
      updatedAt: fixedDate,
    );
  }

  /// Seeds an envelope with a budget and a single purchase against it.
  void seedEnvelope({
    required EnvelopeId id,
    required String name,
    required int allocatedMinor,
    required int spentMinor,
  }) {
    envelopeRows[id.value] = envelopeRow(
      id: id,
      name: name,
      allocatedMinor: allocatedMinor,
    );
    envelopeTransactions[id.value] = <Transaction>[
      Transaction.expense(
        accountId: accountId,
        envelopeId: id,
        amount: Money.egp(spentMinor),
        merchantNormalized: 'Carrefour',
        transactionDate: fixedDate,
      ),
    ];
  }

  ProviderContainer buildContainer({
    UserPreferences? preferences,
    List<Override> extraOverrides = const <Override>[],
  }) {
    preferencesRepo = _CountingPreferencesRepository(
      preferences ?? UserPreferences(updatedAt: fixedDate),
    );

    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[
        notificationServiceProvider.overrideWithValue(notifications),
        userPreferencesRepositoryProvider.overrideWithValue(preferencesRepo),
        envelopeRepositoryProvider.overrideWithValue(envelopeRepo),
        transactionRepositoryProvider.overrideWithValue(transactionRepo),
        accountRepositoryProvider.overrideWithValue(
          const _NoAccountsRepository(),
        ),
        // `envelopeSpendSyncProvider` reads this now. Open-ended, so every row
        // counts whatever its date - this file is about alerts, not periods -
        // and overridable again below by the ingestion group, which needs one
        // that answers.
        budgetPeriodRepositoryProvider
            .overrideWithValue(FakeBudgetPeriods.openEnded()),
        ...extraOverrides,
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  setUpAll(() {
    registerFallbackValue(const EnvelopeId('fallback'));
    registerFallbackValue(const BudgetPeriodId('fallback-period'));
    registerFallbackValue(const AccountId('fallback-account'));
    registerFallbackValue(Money.zero(Currency.egp));
    registerFallbackValue(
      Transaction.expense(
        accountId: accountId,
        envelopeId: groceriesId,
        amount: Money.egp(1),
        transactionDate: DateTime(2026),
      ),
    );
  });

  setUp(() {
    envelopeRepo = _MockEnvelopeRepository();
    transactionRepo = _MockTransactionRepository();
    notifications = _StrictFakeNotificationService();

    envelopeRows = <String, Envelope>{};
    alertLevels = <String, int>{};
    envelopeTransactions = <String, List<Transaction>>{};

    String idOf(Invocation invocation) =>
        (invocation.positionalArguments[0] as EnvelopeId).value;

    when(() => envelopeRepo.getById(any()))
        .thenAnswer((invocation) async => envelopeRows[idOf(invocation)]);
    when(() => envelopeRepo.updateSpentAmount(any(), any()))
        .thenAnswer((invocation) async {
      final String id = idOf(invocation);
      final Money spent = invocation.positionalArguments[1] as Money;
      envelopeRows[id] = envelopeRows[id]!.copyWith(spentAmount: spent);
    });
    when(() => envelopeRepo.getAlertLevel(any()))
        .thenAnswer((invocation) async => alertLevels[idOf(invocation)] ?? 0);
    when(() => envelopeRepo.setAlertLevel(any(), any()))
        .thenAnswer((invocation) async {
      alertLevels[idOf(invocation)] =
          invocation.positionalArguments[1] as int;
    });
    when(() => transactionRepo.getByEnvelope(any())).thenAnswer(
      (invocation) async =>
          envelopeTransactions[idOf(invocation)] ?? <Transaction>[],
    );
  });

  group('envelope threshold alerts', () {
    test('a crossing is delivered on the budget alerts channel', () async {
      final ProviderContainer container = buildContainer();
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 85000,
      );

      await container.read(envelopeSpendSyncProvider).sync(groceriesId);

      final AppNotification alert = notifications.shown.single;
      expect(alert.channel, NotificationChannelId.budgetAlerts);
      // Derived, not reserved: each envelope owns its own slot.
      expect(alert.id, notificationIdForEnvelope('env-groceries'));
      expect(alert.deepLink, '/envelopes/env-groceries');
      expect(alert.title, 'Envelope nearing its budget');
      expect(alert.body, contains('Groceries'));
      expect(alert.body, contains('85%'));
      expect(alert.body, contains('E£ 850.00'));
      expect(alert.body, contains('E£ 1,000.00'));
      // The crossing is recorded whether or not it was announced.
      expect(alertLevels['env-groceries'], 80);
    });

    test('an overspend gets its own title and body', () async {
      final ProviderContainer container = buildContainer();
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 112000,
      );

      await container.read(envelopeSpendSyncProvider).sync(groceriesId);

      final AppNotification alert = notifications.shown.single;
      expect(alert.title, 'Envelope overspent');
      expect(alert.body, 'Groceries is over budget: E£ 1,120.00 spent of '
          'E£ 1,000.00.');
      expect(alertLevels['env-groceries'], 100);
    });

    test(
      'notifyEnvelopeThreshold off silences the alert but still records the '
      'level',
      () async {
        final ProviderContainer container = buildContainer(
          preferences: UserPreferences(
            updatedAt: fixedDate,
            notifyEnvelopeThreshold: false,
          ),
        );
        seedEnvelope(
          id: groceriesId,
          name: 'Groceries',
          allocatedMinor: 100000,
          spentMinor: 85000,
        );

        await container.read(envelopeSpendSyncProvider).sync(groceriesId);

        expect(notifications.shown, isEmpty);
        // The bookkeeping is what stops a re-enabled preference replaying a
        // crossing the user has already walked past, so it must run even
        // though nothing was delivered. This is why the preference gates the
        // callback rather than being expressed as `onAlert: null`.
        expect(alertLevels['env-groceries'], 80);
      },
    );

    test('re-enabling the preference does not replay the old crossing',
        () async {
      final ProviderContainer silent = buildContainer(
        preferences: UserPreferences(
          updatedAt: fixedDate,
          notifyEnvelopeThreshold: false,
        ),
      );
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 85000,
      );
      await silent.read(envelopeSpendSyncProvider).sync(groceriesId);
      expect(notifications.shown, isEmpty);

      // Same stored level, alerts back on, one more purchase inside the same
      // warning band.
      final ProviderContainer loud = buildContainer();
      envelopeTransactions['env-groceries']!.add(
        Transaction.expense(
          accountId: accountId,
          envelopeId: groceriesId,
          amount: Money.egp(2000),
          transactionDate: fixedDate,
        ),
      );

      await loud.read(envelopeSpendSyncProvider).sync(groceriesId);

      expect(notifications.shown, isEmpty);
    });

    test('genericNotifications strips the envelope name and every figure',
        () async {
      final ProviderContainer container = buildContainer(
        preferences: UserPreferences(
          updatedAt: fixedDate,
          genericNotifications: true,
        ),
      );
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 85000,
      );

      await container.read(envelopeSpendSyncProvider).sync(groceriesId);

      final AppNotification alert = notifications.shown.single;

      // Absence, asserted on the string itself. `contains(RegExp(...))` is a
      // trap here: the `contains` matcher compares a String against a String
      // and simply returns false for a RegExp, so `isNot(contains(digit))`
      // passes for *any* body and proves nothing.
      expect(
        alert.body.contains(RegExp(r'\d')),
        isFalse,
        reason: 'a generic body must name no amount, budget or percentage: '
            '"${alert.body}"',
      );
      expect(
        alert.body.toLowerCase().contains('groceries'),
        isFalse,
        reason: 'a generic body must not name the envelope: "${alert.body}"',
      );
      expect(alert.title.contains(RegExp(r'\d')), isFalse);
      expect(alert.title.toLowerCase().contains('groceries'), isFalse);
      // Still worth tapping, and still opens the right envelope.
      expect(alert.body, 'One of your envelopes is nearing its budget. '
          'Tap to see which.');
      expect(alert.deepLink, '/envelopes/env-groceries');
    });

    test('the detailed body would fail those same two assertions', () async {
      // The control for the test above: without it, both assertions there
      // would pass on a body that had simply been left empty.
      final ProviderContainer container = buildContainer();
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 85000,
      );

      await container.read(envelopeSpendSyncProvider).sync(groceriesId);

      final AppNotification alert = notifications.shown.single;
      expect(alert.body.contains(RegExp(r'\d')), isTrue);
      expect(alert.body.toLowerCase().contains('groceries'), isTrue);
    });

    test('two envelopes crossing produce two alerts with different ids',
        () async {
      final ProviderContainer container = buildContainer();
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 85000,
      );
      seedEnvelope(
        id: fuelId,
        name: 'Fuel',
        allocatedMinor: 50000,
        spentMinor: 60000,
      );

      await container.read(envelopeSpendSyncProvider).syncAll(
        <EnvelopeId>[groceriesId, fuelId],
      );

      expect(notifications.shown, hasLength(2));
      final Set<int> ids =
          notifications.shown.map((AppNotification a) => a.id).toSet();
      // Distinct, or Android would replace the Groceries warning with the Fuel
      // one and the user would only ever see the second.
      expect(ids, hasLength(2));
      expect(
        ids,
        <int>{
          notificationIdForEnvelope('env-groceries'),
          notificationIdForEnvelope('env-fuel'),
        },
      );
      expect(
        notifications.shown.map((AppNotification a) => a.channel).toSet(),
        <NotificationChannelId>{NotificationChannelId.budgetAlerts},
      );
    });
  });

  group('warn percent reading', () {
    test('a syncAll over three envelopes costs one preferences read', () async {
      final ProviderContainer container = buildContainer();
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 10000,
      );
      seedEnvelope(
        id: fuelId,
        name: 'Fuel',
        allocatedMinor: 100000,
        spentMinor: 10000,
      );
      seedEnvelope(
        id: transportId,
        name: 'Transport',
        allocatedMinor: 100000,
        spentMinor: 10000,
      );

      await container.read(envelopeSpendSyncProvider).syncAll(
        <EnvelopeId>[groceriesId, fuelId, transportId],
      );

      // `EnvelopeSpendSync` asks its `warnPercentReader` once per envelope --
      // three times here -- and its dartdoc makes caching the caller's job.
      // One read is the proof the cache is doing that job; three would be the
      // per-envelope round-trip the service warns about.
      expect(preferencesRepo.reads, 1);
    });

    test('the service really does ask once per envelope', () async {
      // The other half of the claim above. `EnvelopeSpendSync` invokes its
      // reader per envelope by design, so "one read" cannot come from the
      // service asking only once -- it has to come from the cache.
      final ProviderContainer container = buildContainer();
      for (final EnvelopeId id in <EnvelopeId>[
        groceriesId,
        fuelId,
        transportId,
      ]) {
        seedEnvelope(
          id: id,
          name: id.value,
          allocatedMinor: 100000,
          spentMinor: 10000,
        );
      }

      int readerCalls = 0;
      final NotificationDispatcher dispatcher = container.read(
        notificationDispatcherProvider,
      );
      final EnvelopeSpendSync sync = EnvelopeSpendSync(
        periodRepository: FakeBudgetPeriods.openEnded(),
        envelopeRepository: envelopeRepo,
        transactionRepository: transactionRepo,
        accountRepository: const _NoAccountsRepository(),
        onAlert: dispatcher.envelopeThresholdCrossed,
        warnPercentReader: () {
          readerCalls++;
          return dispatcher.envelopeWarnPercent();
        },
      );

      await sync.syncAll(<EnvelopeId>[groceriesId, fuelId, transportId]);

      expect(readerCalls, 3);
      expect(preferencesRepo.reads, 1);
    });

    test('a preference write is picked up by the next sync', () async {
      final ProviderContainer container = buildContainer();
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 60000,
      );

      // 60% is under the default 80% threshold: nothing to announce.
      await container.read(envelopeSpendSyncProvider).sync(groceriesId);
      expect(notifications.shown, isEmpty);

      await container
          .read(preferencesActionsProvider)
          .setEnvelopeWarnPercent(50);

      await container.read(envelopeSpendSyncProvider).sync(groceriesId);

      // Caching must not mean staleness: the threshold the user just moved is
      // the one this sync evaluated against.
      expect(notifications.shown, hasLength(1));
    });

    test('a legacy threshold below the settings range is passed through raw',
        () async {
      final ProviderContainer container = buildContainer(
        // Below `UserPreferences.minEnvelopeWarnPercent` (50). The settings UI
        // cannot write this, but `_fromRow` does not clamp on read, so an old
        // row arrives exactly like this.
        preferences: UserPreferences(
          updatedAt: fixedDate,
          envelopeWarnPercent: 20,
        ),
      );
      seedEnvelope(
        id: groceriesId,
        name: 'Groceries',
        allocatedMinor: 100000,
        spentMinor: 25000,
      );

      await container.read(envelopeSpendSyncProvider).sync(groceriesId);

      // The evaluator's `normalizeWarnPercent` clamps to 1-99 deliberately, so
      // this user keeps being warned at 20%. Pre-clamping to the UI's 50-95
      // here would have moved when they hear from the app.
      expect(notifications.shown, hasLength(1));
      expect(alertLevels['env-groceries'], 80);
    });
  });

  group('salary alerts', () {
    late _MockAccountRepository accountRepo;
    late _MockBudgetPeriodRepository periodRepo;
    late _MockCategorizationEngine categorizationEngine;
    late _MockEnvelopeSpendSync spendSync;

    // A real CIB salary SMS: the parser, not a stub, is what decides this
    // classifies as salary.
    final RawFinancialMessage salarySms = RawFinancialMessage.fromSms(
      body: 'CIB: Salary of EGP 35,000.00 has been credited to your account. '
          'Balance: EGP 40,000.00',
      sender: 'CIB',
      receivedAt: fixedDate,
    );
    final RawFinancialMessage purchaseSms = RawFinancialMessage.fromSms(
      body: 'Your card ending 1234 was charged EGP 250.50 at CARREFOUR MAADI '
          'on 15/03/2025.',
      sender: 'CIB',
      receivedAt: fixedDate,
    );

    ProviderContainer buildIngestionContainer({UserPreferences? preferences}) {
      return buildContainer(
        preferences: preferences,
        extraOverrides: <Override>[
          accountRepositoryProvider.overrideWithValue(accountRepo),
          cardRepositoryProvider.overrideWithValue(const _NoCardsRepository()),
          budgetPeriodRepositoryProvider.overrideWithValue(periodRepo),
          categorizationEngineProvider.overrideWithValue(categorizationEngine),
          // Mocked so the envelope alert path cannot add a second
          // notification: this group is only about the salary hook.
          envelopeSpendSyncProvider.overrideWithValue(spendSync),
        ],
      );
    }

    setUp(() {
      accountRepo = _MockAccountRepository();
      periodRepo = _MockBudgetPeriodRepository();
      categorizationEngine = _MockCategorizationEngine();
      spendSync = _MockEnvelopeSpendSync();

      final Map<String, Transaction> stored = <String, Transaction>{};
      when(() => transactionRepo.findByHash(any())).thenAnswer(
        (invocation) async => stored[invocation.positionalArguments[0]],
      );
      when(() => transactionRepo.create(any())).thenAnswer((invocation) async {
        final Transaction transaction =
            invocation.positionalArguments[0] as Transaction;
        final String? hash = transaction.sourceReferenceHash;
        if (hash != null) stored[hash] = transaction;
        return transaction;
      });
      // Ingestion derives the account balance after storing, so these are
      // reached on the salary path. This suite is about notifications, not
      // balances: the queries find nothing and the balance is left alone.
      when(() => transactionRepo.latestWithReportedBalance(any()))
          .thenAnswer((_) async => null);
      when(() => transactionRepo.getAffectingAccount(any()))
          .thenAnswer((_) async => <Transaction>[]);
      when(() => accountRepo.updateBalance(any(), any()))
          .thenAnswer((_) async {});
      final account = Account(
        id: accountId,
        name: 'CIB Current',
        type: AccountType.bank,
        accountClass: AccountClass.asset,
        currentBalance: Money.egp(4000000),
        openingBalance: Money.egp(4000000),
        currency: Currency.egp,
        maskedCardDigits: '1234',
        createdAt: fixedDate,
        updatedAt: fixedDate,
      );
      when(() => accountRepo.getActive())
          .thenAnswer((_) async => <Account>[account]);
      when(() => accountRepo.getById(any())).thenAnswer((_) async => account);
      // The period this fixture pretends is current, and it must contain the
      // ingested messages' dates: BudgetCycleService compares boundaries, so a
      // period that does not hold "now" would be treated as an ended cycle and
      // the sweep would run inside a notification test.
      final period = BudgetPeriod.containing(DateTime.now(), isCurrent: true);
      when(() => periodRepo.getCurrent(
              firstDayOfMonth: any(named: 'firstDayOfMonth')))
          .thenAnswer((_) async => period);
      when(() => periodRepo.getCurrent()).thenAnswer((_) async => period);
      when(() => periodRepo.getByDate(any())).thenAnswer((_) async => period);
      when(() => categorizationEngine.categorize(any(), any())).thenAnswer(
        (_) async => const CategorizationResult(
          envelopeId: groceriesId,
          confidence: 0.2,
          source: CategorizationSource.builtinRule,
        ),
      );
      when(() => spendSync.sync(any())).thenAnswer((_) async {});
    });

    test('an ingested salary is announced on the income channel', () async {
      final ProviderContainer container = buildIngestionContainer();

      await container
          .read(messageIngestionServiceProvider)
          .processMessage(salarySms);

      final AppNotification alert = notifications.shown.single;
      expect(alert.channel, NotificationChannelId.income);
      // Reserved, not derived: a second payday replaces an un-actioned first.
      expect(alert.id, salaryDetectedNotificationId);
      expect(alert.deepLink, '/envelopes');
      expect(alert.title, 'Salary received');
      expect(
        alert.body,
        'E£ 35,000.00 has landed. Tap to fund your envelopes.',
      );
    });

    test('notifySalary off silences it', () async {
      final ProviderContainer container = buildIngestionContainer(
        preferences: UserPreferences(
          updatedAt: fixedDate,
          notifySalary: false,
        ),
      );

      await container
          .read(messageIngestionServiceProvider)
          .processMessage(salarySms);

      expect(notifications.shown, isEmpty);
    });

    test('genericNotifications strips the amount', () async {
      final ProviderContainer container = buildIngestionContainer(
        preferences: UserPreferences(
          updatedAt: fixedDate,
          genericNotifications: true,
        ),
      );

      await container
          .read(messageIngestionServiceProvider)
          .processMessage(salarySms);

      final AppNotification alert = notifications.shown.single;
      expect(
        alert.body.contains(RegExp(r'\d')),
        isFalse,
        reason: 'a generic body must not name the amount: "${alert.body}"',
      );
      // Asserted as an exact string as well as by absence, so the digit check
      // above cannot pass merely because the body was left empty; the detailed
      // branch's own exact string, two tests up, carries the figure.
      expect(alert.body, 'Your salary has landed. Tap to fund your envelopes.');
    });

    test('a purchase is not announced as salary', () async {
      final ProviderContainer container = buildIngestionContainer();

      await container
          .read(messageIngestionServiceProvider)
          .processMessage(purchaseSms);

      expect(notifications.shown, isEmpty);
    });
  });

  group('summary schedules', () {
    test('startup registers both summaries with the OS', () async {
      final ProviderContainer container = buildContainer();

      await container.read(notificationStartupProvider.future);

      expect(notifications.initialized, isTrue);
      // Cancelled first, in both directions: that is what makes a second
      // launch leave two live alarms rather than four.
      expect(
        notifications.cancelled,
        <int>[weeklySummaryNotificationId, monthStartSummaryNotificationId],
      );
      expect(notifications.scheduleCalls, hasLength(2));
      expect(
        notifications.scheduleCalls.first,
        RecordedSchedule.weekly(
          notifications.scheduleCalls.first.notification,
          // Kept in step with SummaryScheduler._weeklyWeekday deliberately.
          // Spelling the day out here rather than importing the private
          // constant is what makes this a check on the delivered schedule
          // instead of a tautology, so a change to the weekday has to be
          // made in both places on purpose.
          weekday: DateTime.thursday,
          hour: 18,
        ),
      );
      expect(
        notifications.scheduleCalls.last,
        RecordedSchedule.monthly(
          notifications.scheduleCalls.last.notification,
          dayOfMonth: 1,
          hour: 9,
        ),
      );
      expect(
        notifications.scheduled.map((AppNotification a) => a.id),
        <int>[weeklySummaryNotificationId, monthStartSummaryNotificationId],
      );
    });

    test('nothing is registered when notifySummary is off', () async {
      final ProviderContainer container = buildContainer(
        preferences: UserPreferences(
          updatedAt: fixedDate,
          notifySummary: false,
        ),
      );

      await container.read(notificationStartupProvider.future);

      // The failure this guards is silence with no error anywhere: if
      // `reschedule` were never called the toggle would be decorative and
      // nothing would log it, so the cancels are the evidence it ran.
      expect(notifications.cancelled, hasLength(2));
      expect(notifications.scheduled, isEmpty);
    });

    test('a preference write re-registers them', () async {
      final ProviderContainer container = buildContainer();
      await container.read(notificationStartupProvider.future);
      expect(notifications.scheduleCalls, hasLength(2));

      // Any write, not just `notifySummary`: `reschedule` is idempotent, so the
      // listener does not diff which field changed.
      await container
          .read(preferencesActionsProvider)
          .setNotifyEnvelopeThreshold(enabled: false);
      await pumpEventQueue();

      expect(notifications.scheduleCalls, hasLength(4));
      expect(notifications.cancelled, hasLength(4));
    });

    test('turning summaries off cancels the live alarms', () async {
      final ProviderContainer container = buildContainer();
      await container.read(notificationStartupProvider.future);
      expect(notifications.scheduled, hasLength(2));

      await container
          .read(preferencesActionsProvider)
          .setNotifySummary(enabled: false);
      await pumpEventQueue();

      // Cancelled again, and nothing new registered: without this the two
      // alarms the user just opted out of would keep firing for days.
      expect(notifications.cancelled, hasLength(4));
      expect(notifications.scheduled, hasLength(2));
    });

    test('completing onboarding re-registers them', () async {
      final ProviderContainer container = buildContainer(
        preferences: UserPreferences(
          updatedAt: fixedDate,
          onboardingCompleted: false,
        ),
      );
      await container.read(notificationStartupProvider.future);
      expect(notifications.scheduleCalls, hasLength(2));

      // `completeOnboarding` invalidates `userPreferencesProvider`, which is
      // what the listener is watching, so the end of the first-run flow needs
      // no wiring of its own.
      await container.read(preferencesActionsProvider).completeOnboarding();
      await pumpEventQueue();

      expect(notifications.scheduleCalls, hasLength(4));
    });

    test('a failed init at launch does not disable summaries for the session',
        () async {
      final _FlakyInitNotificationService flaky =
          _FlakyInitNotificationService(failures: 1);
      final ProviderContainer container = buildContainer(
        extraOverrides: <Override>[
          notificationServiceProvider.overrideWithValue(flaky),
        ],
      );

      await container.read(notificationStartupProvider.future);
      // Startup found the subsystem dead and registered nothing, which is the
      // correct call: the channels may not exist and `tz.local` is still UTC.
      expect(flaky.scheduleCalls, isEmpty);
      expect(flaky.initAttempts, 1);

      // The part that used to be broken. `notificationStartupProvider` is a
      // plain FutureProvider that nothing invalidates, so it runs once per app
      // start; returning early on a failed init skipped not one reschedule but
      // every reschedule for the rest of the session. A user switching
      // summaries off would write the row and never reach the OS, and alarms
      // from a previous launch would keep firing for days.
      await container
          .read(preferencesActionsProvider)
          .setNotifyEnvelopeThreshold(enabled: false);
      await pumpEventQueue();

      expect(flaky.initAttempts, 2, reason: 'the write should retry init');
      expect(flaky.scheduleCalls, hasLength(2));
      expect(flaky.cancelled, hasLength(2));
    });

    test('summaries register when the preferences are already settled',
        () async {
      // Guards `fireImmediately: true`, which every other test here is blind
      // to. They all build preferences from an async repository, so the
      // provider goes AsyncLoading -> AsyncData *after* `ref.listen` attaches
      // and a plain listener catches that transition. Production never looks
      // like that: `main()` installs `preloadedUserPreferencesOverride`, which
      // returns synchronously, and `SpendoraApp` reads the preferences through
      // the onboarding gate before it reads this provider. The value is
      // therefore already settled when the listener attaches, and without
      // `fireImmediately` nothing would ever fire - silently, with nothing
      // logged, which is this file's stated worst case.
      final ProviderContainer container = buildContainer(
        extraOverrides: <Override>[
          preloadedUserPreferencesOverride(
            UserPreferences(updatedAt: fixedDate),
          ),
        ],
      );

      await container.read(notificationStartupProvider.future);

      expect(notifications.scheduleCalls, hasLength(2));
      expect(notifications.cancelled, hasLength(2));
    });
  });
}
