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
  final Money currentBalance;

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
    required this.openingBalance,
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
      openingBalance: opening,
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
  /// [openingBalance] is deliberately absent: see the field.
  Account copyWith({
    String? name,
    AccountType? type,
    String? institution,
    Money? currentBalance,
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
      openingBalance: openingBalance,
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
        openingBalance,
        currency,
        maskedCardDigits,
        isActive,
        displayOrder,
        createdAt,
        updatedAt,
      ];
}
