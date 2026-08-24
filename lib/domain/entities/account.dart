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
  final Money? creditLimit;

  /// What the account held before any transaction was recorded against it.
  ///
  /// The starting point [currentBalance] is derived from - see
  /// `AccountBalanceSync`. Kept separately because [currentBalance] is
  /// overwritten: reconciliation replaces it with whatever balance the bank last
  /// quoted, so the figure typed into the add-account form used to survive only
  /// until the first import, and there was then nothing left to derive from.
  ///
  /// Set once, at creation, and never written again. Editing an account through
  /// `AccountActions.update` deliberately leaves it alone: it is a fact about
  /// the past, and changing it would silently move every balance derived since.
  final Money openingBalance;

  /// The date [openingBalance] describes, or null for "beginning of time".
  ///
  /// Transactions dated before this are not applied to the balance: the
  /// opening figure already accounts for them. Null preserves the pre-v8
  /// behaviour of applying every transaction, so upgrading changes no figure
  /// the user already trusts.
  ///
  /// Absent from [copyWith] for the same reason [openingBalance] is. The two
  /// are one fact about the past stated in two columns, and moving the date
  /// would silently move every balance derived since just as surely as moving
  /// the amount would.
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

  const Account({
    required this.id,
    required this.name,
    required this.type,
    this.institution,
    required this.currentBalance,
    this.accountClass = AccountClass.asset,
    this.creditLimit,
    required this.openingBalance,
    this.openingBalanceDate,
    required this.currency,
    this.maskedCardDigits,
    this.isActive = true,
    this.displayOrder = 0,
    required this.createdAt,
    required this.updatedAt,
  });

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
      openingBalanceDate: openingBalanceDate,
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
  /// Clamped at zero: a positive balance on a credit card is an overpayment —
  /// credit sitting in hand — not debt below zero.
  Money? get outstandingBalance {
    if (!accountClass.isLiability) return null;
    final owed = -currentBalance.minorUnits;
    return Money.fromMinor(owed > 0 ? owed : 0, currency);
  }

  /// Credit still available to spend, or null when there is no limit on record.
  Money? get availableCredit {
    final limit = creditLimit;
    final owed = outstandingBalance;
    if (limit == null || owed == null) return null;
    return limit - owed;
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
    return Account(
      id: id,
      name: name ?? this.name,
      type: type ?? this.type,
      institution: institution ?? this.institution,
      currentBalance: currentBalance ?? this.currentBalance,
      accountClass: accountClass ?? this.accountClass,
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
