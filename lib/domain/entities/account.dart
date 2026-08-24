import 'package:equatable/equatable.dart';
import '../enums/enums.dart';
import '../value_objects/value_objects.dart';

/// Represents a financial account (bank, card, cash, etc.).
///
/// Accounts hold money and are the source/destination for transactions.
/// The current balance is derived from transactions, not stored directly
/// (though a cached balance may be maintained for performance).
class Account extends Equatable {
  /// Unique identifier
  final AccountId id;

  /// User-defined name for the account
  final String name;

  /// Type of account
  final AccountType type;

  /// Financial institution name (e.g., "CIB", "HSBC")
  final String? institution;

  /// Current balance (cached, updated when transactions change)
  ///
  /// Always signed from the account holder's point of view, whichever
  /// [accountClass] this is - a card owing E£1,000 holds −100000. See
  /// [AccountClass] for the sign convention and what it means downstream.
  final Money currentBalance;

  /// Whether this account holds the user's money or records money they owe.
  ///
  /// See [AccountClass] for the sign convention this implies.
  final AccountClass accountClass;

  /// The card's credit limit, or null for an asset account — and also null for
  /// a credit card whose limit the user has not told us.
  ///
  /// Null is deliberately not zero: zero is a real limit, and a card migrated
  /// from before v8 has no limit on record. [availableCredit] returns null
  /// rather than a guess so the UI can omit the figure instead of showing a
  /// wrong one.
  ///
  /// Always in [currency], and the constructor asserts it. Not a tidiness
  /// rule: `accounts.credit_limit_minor` is a currency-less INTEGER, so a
  /// limit is written as a bare number and rebuilt on the way out in whatever
  /// currency the account holds. A limit of E£50,000 on a USD account is
  /// therefore not an error waiting to be thrown - it is 50,000 dollars after
  /// one round trip through SQLite, silently. The assert is what makes the
  /// currency-less column correct by construction instead of by luck.
  ///
  /// Screening the mismatch out inside [availableCredit] - returning null on
  /// disagreement - would be the wrong fix. It hides the one symptom while
  /// leaving the wrong figure in the database.
  final Money? creditLimit;

  /// What the account held before any transaction was recorded against it.
  ///
  /// The starting point [currentBalance] is derived from - see
  /// `AccountBalanceSync`. Kept separately because [currentBalance] is
  /// overwritten: reconciliation replaces it with whatever balance the bank last
  /// quoted, so the figure typed into the add-account form used to survive only
  /// until the first import, and there was then nothing left to derive from.
  ///
  /// Set at creation, and never written by an ordinary edit. Editing an account
  /// through `AccountActions.update` deliberately leaves it alone: it is a fact
  /// about the past, and changing it would silently move every balance derived
  /// since.
  ///
  /// The one exception is [withRestatedOpeningBalance], which exists because an
  /// account migrated into v8 never stated this figure at all - it inherited
  /// whatever `current_balance_minor` happened to hold - and on a liability
  /// that figure is the entire basis of the reported debt, since a liability is
  /// never anchored by a bank-quoted balance. That method is a separate,
  /// confirmed operation and not a relaxation of this rule; see its own doc.
  final Money openingBalance;

  /// The date [openingBalance] describes, or null for "beginning of time".
  ///
  /// Transactions dated before this are not applied to the balance: the
  /// opening figure already accounts for them. Null preserves the pre-v8
  /// behaviour of applying every transaction, so upgrading changes no figure
  /// the user already trusts. That is the right reading for an account
  /// migrated into v8, and the wrong one for an account created in it - see
  /// [Account.create], which dates the balance the user typed rather than
  /// leaving it open to be double-counted.
  ///
  /// Absent from [copyWith] for the same reason [openingBalance] is. The two
  /// are one fact about the past stated in two columns, and moving the date
  /// would silently move every balance derived since just as surely as moving
  /// the amount would. [withRestatedOpeningBalance] moves both together, which
  /// is the only way either may move: a restated amount left on the old date
  /// is the double-count `deriveAccountBalance`'s date guard exists to kill.
  final DateTime? openingBalanceDate;

  /// Currency for this account
  final Currency currency;

  /// Last 4 digits of card number (for cards only)
  final String? maskedCardDigits;

  /// Whether this account is active
  final bool isActive;

  /// Display order in lists
  final int displayOrder;

  /// When the account was created
  final DateTime createdAt;

  /// When the account was last modified
  final DateTime updatedAt;

  /// Not `const`: the assert below reads a field off [creditLimit], which a
  /// const constructor may not do. Nothing is lost — [createdAt] is a
  /// `DateTime`, so no `Account` was ever constructible in a const context.
  Account({
    required this.id,
    required this.name,
    required this.type,
    this.institution,
    required this.currentBalance,
    required this.accountClass,
    this.creditLimit,
    required this.openingBalance,
    this.openingBalanceDate,
    required this.currency,
    this.maskedCardDigits,
    this.isActive = true,
    this.displayOrder = 0,
    required this.createdAt,
    required this.updatedAt,
  }) : assert(
          creditLimit == null || creditLimit.currency == currency,
          'A credit limit is denominated in the account currency and nothing '
          'else. See [creditLimit].',
        );

  /// Creates a new account with default values.
  factory Account.create({
    required String name,
    required AccountType type,
    String? institution,
    Money? initialBalance,
    AccountClass? accountClass,
    Money? creditLimit,
    DateTime? openingBalanceDate,
    Currency currency = Currency.egp,
    String? maskedCardDigits,
    int displayOrder = 0,
  }) {
    final now = DateTime.now();
    // One figure, stored in two columns, and that is the point: the balance
    // starts where the user says it does, and only `currentBalance` moves from
    // there.
    final opening = initialBalance ?? Money.zero(currency);
    // Dated only when the user actually stated a figure, and the asymmetry is
    // the whole rule. A typed opening balance is a statement about *today*:
    // whatever happened before it is already inside it, so an SMS backfill
    // reaching further back must not be applied on top - which is exactly what
    // a null date, meaning "beginning of time", makes it do.
    //
    // Someone who typed nothing has stated nothing, and may well be about to
    // import their whole history. Dating that at now would exclude every one
    // of those transactions and leave them looking at zero, so the date stays
    // open. "Default it to now" is the tempting shorter rule and causes
    // precisely that.
    final openingDate =
        openingBalanceDate ?? (initialBalance != null ? now : null);
    return Account(
      id: AccountId.generate(),
      name: name,
      type: type,
      institution: institution,
      currentBalance: opening,
      // The type picks the class unless the caller says otherwise, so a card
      // added through any screen is a liability without every call site having
      // to remember to say so.
      accountClass: accountClass ?? AccountClass.defaultFor(type),
      creditLimit: creditLimit,
      openingBalance: opening,
      openingBalanceDate: openingDate,
      currency: currency,
      maskedCardDigits: maskedCardDigits,
      isActive: true,
      displayOrder: displayOrder,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Creates a default Cash account.
  factory Account.cash({Currency currency = Currency.egp}) {
    return Account.create(
      name: 'Cash',
      type: AccountType.cash,
      currency: currency,
    );
  }

  /// Whether this is a cash account
  bool get isCash => type == AccountType.cash;

  /// Whether this is a card-based account
  bool get isCard => type.isCard;

  /// Money owed on this account, or null if it is not a liability.
  ///
  /// Non-null exactly when [accountClass] is [AccountClass.liability], and
  /// callers rely on that: `deriveNetPosition` force-unwraps it inside its
  /// `isLiability` branch. Weakening that condition here without looking there
  /// turns a projection into a crash.
  ///
  /// ## Why null and not `Money.zero`
  ///
  /// The case that settles it is the overdrawn current account. At −5,000 it
  /// genuinely does owe the bank money, so answering `Money.zero` would state
  /// "you owe nothing" — false, and then summed into a debt total as if it
  /// were true. Null makes no claim at all: this projection does not describe
  /// this account. The overdraft is a real debt, but it is not *this* number,
  /// and what it is belongs somewhere that knows about overdraft limits.
  ///
  /// Clamped at zero: a positive balance on a credit card is an overpayment —
  /// credit sitting in hand — not debt below zero. The clamp has a cost worth
  /// stating: an overpayment then appears in no total anywhere. It is not
  /// debt, and because a liability's balance never joins the cash pool it is
  /// not cash either. Money the user has is invisible until they spend back
  /// down into it.
  Money? get outstandingBalance {
    if (!accountClass.isLiability) return null;
    final owed = -currentBalance.minorUnits;
    return Money.fromMinor(owed > 0 ? owed : 0, currency);
  }

  /// Credit still available to spend, or null when there is no limit on record.
  ///
  /// Null here carries two causes that the result cannot tell apart: this is
  /// not a liability at all, or it is one whose limit nobody has entered. A
  /// screen must therefore consult [accountClass] separately, because the two
  /// want different things — "no credit section" versus "a credit section with
  /// the available row left out" — and reading null as either one alone gets
  /// the other case wrong.
  ///
  /// Null rather than a guess for the reason [creditLimit] gives: substituting
  /// zero, or the whole limit, prints a figure nobody supplied onto a card
  /// screen where it reads as fact. See [outstandingBalance] on why an absent
  /// projection is null rather than zero.
  ///
  /// ## Clamped at zero, per account
  ///
  /// A card spent past its limit has nothing available, not a negative amount
  /// available: "you can still borrow −E£10,000" is not a quantity anybody can
  /// act on. The clamp is here, on the account, and not at the sum in
  /// `deriveNetPosition`, for the reason [outstandingBalance] is clamped here:
  /// unclamped, one card 10,000 over its limit subtracts 10,000 from a
  /// *different* card's genuine headroom, and can drive
  /// `NetPosition.totalAvailableCredit` negative outright. A total that is
  /// wrong about a card that is fine is worse than no total. Clamping per
  /// account also keeps the two projections symmetric, and means a screen
  /// showing one card's headroom reads the same figure the total was built
  /// from.
  ///
  /// The cost, stated as plainly as the one on [outstandingBalance]: how far
  /// past the limit the card is appears in *no* figure this getter returns.
  /// It is recoverable as `outstandingBalance > creditLimit`, and that is
  /// where the warning belongs - on the card, next to its limit, as its own
  /// labelled fact. It must never be smuggled back into a total as a negative,
  /// which is the arrangement this clamp exists to end.
  Money? get availableCredit {
    final limit = creditLimit;
    final owed = outstandingBalance;
    if (limit == null || owed == null) return null;
    final remaining = limit.minorUnits - owed.minorUnits;
    return Money.fromMinor(remaining > 0 ? remaining : 0, currency);
  }

  /// Display name with institution if available
  String get displayName {
    if (institution != null && institution!.isNotEmpty) {
      return '$name ($institution)';
    }
    return name;
  }

  /// Short display for cards (e.g., "•••• 1234")
  String? get cardDisplay {
    if (maskedCardDigits != null && maskedCardDigits!.isNotEmpty) {
      return '•••• $maskedCardDigits';
    }
    return null;
  }

  /// Creates a copy with updated fields.
  ///
  /// [openingBalance] and [openingBalanceDate] are deliberately absent: see
  /// those fields. [accountClass] and [creditLimit] are deliberately present -
  /// a limit is raised or lowered in real life, and an account filed under the
  /// wrong class has to be correctable without deleting and re-adding it.
  ///
  /// ## Re-typing an account re-seeds its class
  ///
  /// `AccountActions.update` edits the type and passes no class, so without
  /// this rule the edit screen produced `type: creditCard, accountClass:
  /// asset` — a card still counted as a pool of cash, reached through the
  /// front door, with the user having done nothing wrong. `Account.create`
  /// composes [AccountClass.defaultFor]; this has to as well.
  ///
  /// It re-seeds only when the current class *is* the default for the current
  /// type, i.e. when nothing has ever overruled it. If the class has been
  /// moved off its default, somebody chose it deliberately — a bank account
  /// filed as a liability is somebody tracking a loan — and a change of type
  /// is no licence to overrule them. Passing [accountClass] explicitly always
  /// wins over both.
  Account copyWith({
    String? name,
    AccountType? type,
    String? institution,
    Money? currentBalance,
    AccountClass? accountClass,
    Money? creditLimit,
    Currency? currency,
    String? maskedCardDigits,
    bool? isActive,
    int? displayOrder,
    DateTime? updatedAt,
  }) {
    final newType = type ?? this.type;
    final classWasNeverOverruled =
        this.accountClass == AccountClass.defaultFor(this.type);
    return Account(
      id: id,
      name: name ?? this.name,
      type: newType,
      institution: institution ?? this.institution,
      currentBalance: currentBalance ?? this.currentBalance,
      accountClass: accountClass ??
          (type != null && classWasNeverOverruled
              ? AccountClass.defaultFor(newType)
              : this.accountClass),
      creditLimit: creditLimit ?? this.creditLimit,
      openingBalance: openingBalance,
      openingBalanceDate: openingBalanceDate,
      currency: currency ?? this.currency,
      maskedCardDigits: maskedCardDigits ?? this.maskedCardDigits,
      isActive: isActive ?? this.isActive,
      displayOrder: displayOrder ?? this.displayOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }

  /// This account with its opening figure restated, amount and date together.
  ///
  /// Deliberately not a parameter on [copyWith], and the distinction is the
  /// whole design. [copyWith] runs on every ordinary edit - a rename, a
  /// re-type, a credit limit - and an opening balance reachable from there
  /// would move *silently*, taking every balance derived since with it. This
  /// method is reachable only from `AccountActions.restateOpeningBalance`,
  /// which is named for what it does, confirmed in front of the user, and
  /// followed by a re-derivation so the new figure is on screen rather than
  /// waiting to surprise them.
  ///
  /// It exists because an account migrated into v8 never stated an opening
  /// figure. It inherited whatever `current_balance_minor` held at backfill
  /// time and a null date, and on a credit card that inherited number is the
  /// entire basis of the reported debt: a liability is never anchored by a
  /// bank-quoted balance, so nothing later in the sum can correct it. Before
  /// this the only route was delete-and-recreate, which takes the account's
  /// transaction history with it.
  ///
  /// [openingBalance] is signed from the holder's point of view, exactly as
  /// [currentBalance] and `AccountActions.create` are: a card owing E£25,000
  /// is passed −2500000. Passed +2500000 the card reads as a pool of money the
  /// user can spend, which is the bug [AccountClass] was added to fix.
  ///
  /// [asOf] is an instant, not a day - `openingBalanceInstant` in
  /// `accounts_screen.dart` is what turns a picked day into one, and there must
  /// not be a second implementation of that rule. Midnight on today is wrong:
  /// `deriveAccountBalance` applies a row dated at or after this instant, so a
  /// purchase made this morning would be added on top of a figure the user read
  /// this afternoon that already contains it.
  ///
  /// [currentBalance] is deliberately carried over untouched rather than set to
  /// [openingBalance]. It is derived, not stated - `AccountBalanceSync.sync`
  /// recomputes it from the rows straight afterwards, and writing a guess here
  /// would be visible for exactly as long as it took to be overwritten, while
  /// being wrong for any account with movements since [asOf].
  Account withRestatedOpeningBalance({
    required Money openingBalance,
    required DateTime asOf,
    DateTime? updatedAt,
  }) {
    return Account(
      id: id,
      name: name,
      type: type,
      institution: institution,
      currentBalance: currentBalance,
      accountClass: accountClass,
      creditLimit: creditLimit,
      openingBalance: openingBalance,
      openingBalanceDate: asOf,
      currency: currency,
      maskedCardDigits: maskedCardDigits,
      isActive: isActive,
      displayOrder: displayOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }

  @override
  List<Object?> get props => [
        id,
        name,
        type,
        institution,
        currentBalance,
        accountClass,
        creditLimit,
        openingBalance,
        openingBalanceDate,
        currency,
        maskedCardDigits,
        isActive,
        displayOrder,
        createdAt,
        updatedAt,
      ];
}
