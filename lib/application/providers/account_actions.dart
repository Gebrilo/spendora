import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/account.dart';
import '../../domain/enums/account_class.dart';
import '../../domain/enums/account_type.dart';
import '../../domain/enums/currency.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import 'account_providers.dart';
import 'budget_providers.dart';
import 'insights_providers.dart';
import 'repository_providers.dart';
import 'transaction_providers.dart';

/// Write operations on accounts.
class AccountActions {
  final Ref _ref;

  AccountActions(this._ref);

  /// Creates an account.
  ///
  /// [openingBalance] is what the account holds *now*, and for a liability it
  /// is negative - a card owing E£25,000 is passed −2500000, not 2500000. See
  /// [AccountClass] for the sign convention; passing the debt positive makes a
  /// card read as a pool of money the user can spend.
  ///
  /// [openingBalanceDate] is an instant, not a day. A picker hands back
  /// midnight, and a balance the user read off their banking app at noon
  /// already includes that morning's purchases; dating it midnight applies
  /// them again on top. `deriveAccountBalance` explains the window in full.
  /// Callers pass the submission time when the balance describes today.
  ///
  /// Left null, [Account.create] dates a stated balance at now and leaves an
  /// unstated one open - see its own reasoning before relying on either.
  Future<Account> create({
    required String name,
    required AccountType type,
    String? institution,
    String? maskedCardDigits,
    Money? openingBalance,
    AccountClass? accountClass,
    Money? creditLimit,
    DateTime? openingBalanceDate,
    Currency currency = Currency.egp,
  }) async {
    _requireCurrency(creditLimit, currency, 'creditLimit');
    _requireCurrency(openingBalance, currency, 'openingBalance');

    final account = await _ref.read(accountRepositoryProvider).create(
          Account.create(
            name: name.trim(),
            type: type,
            institution: institution?.trim().isEmpty ?? true
                ? null
                : institution!.trim(),
            maskedCardDigits: maskedCardDigits?.trim().isEmpty ?? true
                ? null
                : maskedCardDigits!.trim(),
            initialBalance: openingBalance,
            accountClass: accountClass,
            creditLimit: creditLimit,
            openingBalanceDate: openingBalanceDate,
            currency: currency,
          ),
        );

    _invalidate();
    return account;
  }

  /// Renames, re-types, re-classes or re-limits an existing account.
  ///
  /// [accountClass] is editable on purpose, and that is not a convenience. The
  /// v8 backfill re-filed every credit card as a liability, which correctly
  /// takes that money out of the pool the user budgets from - but an account
  /// it caught wrongly, or one the user files unusually, had no way back. The
  /// balance simply left the cash figure. [Account.copyWith] already says a
  /// misfiled account "has to be correctable without deleting and re-adding
  /// it"; this is the parameter that makes that true rather than intended.
  ///
  /// [openingBalance] and [openingBalanceDate] stay absent, matching
  /// [Account.copyWith], which does not accept them either. They are one fact
  /// about the past stated in two columns, and editing either would silently
  /// move every balance derived since - see [Account.openingBalance].
  Future<Account> update(
    Account account, {
    String? name,
    AccountType? type,
    String? institution,
    String? maskedCardDigits,
    AccountClass? accountClass,
    Money? creditLimit,
  }) async {
    _requireCurrency(creditLimit, account.currency, 'creditLimit');

    final updated = await _ref.read(accountRepositoryProvider).update(
          account.copyWith(
            name: name?.trim(),
            type: type,
            institution: institution,
            maskedCardDigits: maskedCardDigits,
            accountClass: accountClass,
            creditLimit: creditLimit,
            updatedAt: DateTime.now(),
          ),
        );

    _invalidate();
    return updated;
  }

  /// Throws unless [amount] is denominated in [currency].
  ///
  /// [Account]'s constructor already asserts this, and an assert is compiled
  /// out of a release build - so until now the rule held only where it was
  /// cheapest to break. `accounts.credit_limit_minor` is a currency-less
  /// INTEGER: a limit built in the wrong currency is not rejected on the way
  /// down, it is written as a bare number and read back as that many units of
  /// whatever the account holds. A limit of E£50,000 on a USD account becomes
  /// USD 50,000 after one round trip, silently.
  ///
  /// Nothing constructed a limit before the add-account form, so this was a
  /// latent hole rather than a live bug. The form closes it by construction -
  /// it builds every amount from the one currency the user picked - and this
  /// makes that guarantee survive the next caller, in release as well as
  /// debug.
  static void _requireCurrency(Money? amount, Currency currency, String name) {
    if (amount == null || amount.currency == currency) return;
    throw ArgumentError.value(
      amount,
      name,
      'must be in the account currency (${currency.code}), not '
      '${amount.currency.code}',
    );
  }

  /// Makes [id] the default account: the one Home opens on, and the one a
  /// hand-typed transaction is recorded against.
  ///
  /// Implemented as a reorder rather than a flag because "default" *is* first
  /// in display order — see [defaultAccountProvider]. Every account is passed
  /// through, not just the chosen one, so the rest keep a stable relative order
  /// instead of collapsing onto whatever `display_order` they already held.
  ///
  /// Ordering the full list from `getAll()` rather than only the active ones
  /// matters: leaving an inactive account out would hand it index 0 by
  /// omission, and reactivating it later would silently steal the default back.
  Future<void> setDefault(AccountId id) async {
    final repository = _ref.read(accountRepositoryProvider);
    final accounts = await repository.getAll();

    await repository.reorder([
      id,
      for (final account in accounts)
        if (account.id != id) account.id,
    ]);

    _invalidate();
  }

  /// How many transactions deleting [id] would destroy.
  ///
  /// Offered so the confirmation dialog can name the figure. Deleting an account
  /// takes its transactions with it - `AccountRepository.delete` explains why
  /// there is no other option - and that is not something to do to months of
  /// imported history without saying so first.
  Future<int> transactionCount(AccountId id) {
    return _ref.read(transactionRepositoryProvider).countByAccount(id);
  }

  /// Deletes an account and everything recorded against it.
  ///
  /// The two syncs afterwards are not housekeeping. The deleted transactions
  /// were counted in their envelopes' spent totals and, where they were
  /// transfers, in another account's balance; leaving those figures behind would
  /// show an envelope as spent down by money that no longer exists anywhere.
  Future<void> delete(AccountId id) async {
    // Read before the rows go, because afterwards there is nothing left to say
    // which envelopes were involved.
    final transactions =
        await _ref.read(transactionRepositoryProvider).getByAccount(id);
    final touchedEnvelopes = <EnvelopeId>{
      for (final transaction in transactions)
        if (transaction.envelopeId != null) transaction.envelopeId!,
    };

    await _ref.read(accountRepositoryProvider).delete(id);

    await _ref.read(envelopeSpendSyncProvider).syncAll(touchedEnvelopes);
    await _ref.read(accountBalanceSyncProvider).syncEvery();

    _invalidateAfterDelete();
  }

  void _invalidate() {
    _ref.invalidate(accountsProvider);
    _ref.invalidate(activeAccountsProvider);
  }

  /// Refreshes everything a delete can move, which is very nearly everything.
  ///
  /// Separate from [_invalidate] so that creating or renaming an account - which
  /// touches no transaction and no envelope - does not tear down the budget
  /// screens as well.
  void _invalidateAfterDelete() {
    _invalidate();
    _ref.invalidate(currentEnvelopesProvider);
    _ref.invalidate(recentTransactionsProvider);
    _ref.invalidate(needsReviewCountProvider);
    _ref.invalidate(currentMonthSummaryProvider);
    _ref.invalidate(periodSummaryProvider);
  }
}

/// Provider for account write operations.
final accountActionsProvider = Provider<AccountActions>(AccountActions.new);
