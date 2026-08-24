/// Types of financial accounts supported by the application.
///
/// Presentation only: a type carries the name and icon an account is shown
/// with. Which way its balance signs is `AccountClass`'s question, not this
/// one — see `AccountClass.defaultFor` for how the two are paired.
enum AccountType {
  /// Traditional bank account (checking/current)
  bank('Bank Account', 'account_balance'),

  /// Debit card linked to bank account
  debitCard('Debit Card', 'credit_card'),

  /// Credit card with credit limit
  creditCard('Credit Card', 'credit_card'),

  /// Physical cash wallet
  cash('Cash', 'payments'),

  /// Savings account (interest-bearing)
  savings('Savings', 'savings'),

  /// Other/miscellaneous account type
  other('Other', 'account_balance_wallet');

  const AccountType(this.displayName, this.iconName);

  /// Human-readable name for display
  final String displayName;

  /// Material icon name for this account type
  final String iconName;

  /// Whether this is a card-based account
  bool get isCard => this == debitCard || this == creditCard;

  /// Whether this is a bank-related account
  bool get isBankAccount => this == bank || this == debitCard || this == savings;

  /// Whether this represents physical cash
  bool get isCash => this == cash;
}
