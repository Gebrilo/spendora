/// Types of financial transactions.
enum TransactionType {
  /// Purchase/expense transaction
  purchase('Purchase', 'shopping_cart', TransactionDirection.outflow),

  /// Income received (salary, payment, etc.)
  income('Income', 'payments', TransactionDirection.inflow),

  /// ATM cash withdrawal - special handling required
  atmWithdrawal('ATM Withdrawal', 'local_atm', TransactionDirection.transfer),

  /// Transfer between accounts
  transfer('Transfer', 'swap_horiz', TransactionDirection.transfer),

  /// Refund received
  refund('Refund', 'replay', TransactionDirection.inflow),

  /// Bank fee or charge
  bankFee('Bank Fee', 'receipt_long', TransactionDirection.outflow),

  /// Cash expense (manual entry from physical wallet)
  cashExpense('Cash Expense', 'money_off', TransactionDirection.outflow),

  /// Manual balance adjustment: the correction a user types when the ledger
  /// and the bank disagree and no transaction explains the gap.
  ///
  /// The only type declared `neutral`, other than `unknown`, and the only one
  /// that has to be. Every other type's direction follows from its kind - a
  /// purchase always leaves, income always arrives - but an adjustment can go
  /// either way and nothing about "adjustment" says which. So the direction
  /// lives in the *sign of the amount* instead: `Transaction.signedAmount`
  /// returns a neutral row's amount untouched, and a downward correction is
  /// stored as a negative `Transaction.amount`.
  ///
  /// Giving this a declared direction, or forcing its amount positive, would
  /// leave downward corrections with nowhere to live and flip every one of
  /// them upward. See `Transaction.amount`.
  adjustment('Adjustment', 'tune', TransactionDirection.neutral),

  /// Unclassified transaction.
  ///
  /// The display name says "Unclassified" rather than a bare "Unknown"
  /// because this string is shown on the same line as an envelope and a review
  /// state, and read there a lone "Unknown" looks like the name of a category
  /// the user has been filed under. Only the *kind* of transaction is unknown
  /// here; see `TransactionLabels` for the words used when the merchant or the
  /// envelope is the missing part.
  unknown('Unclassified', 'help_outline', TransactionDirection.neutral);

  const TransactionType(this.displayName, this.iconName, this.direction);

  /// Human-readable name for display
  final String displayName;

  /// Material icon name
  final String iconName;

  /// Default direction for this transaction type
  final TransactionDirection direction;

  /// Whether this type represents money leaving an account
  bool get isExpense =>
      direction == TransactionDirection.outflow ||
      this == atmWithdrawal ||
      this == cashExpense;

  /// Whether this type represents money entering an account
  bool get isIncome => direction == TransactionDirection.inflow;

  /// Whether this is a transfer between accounts
  bool get isTransfer => this == transfer || this == atmWithdrawal;

  /// Whether this affects envelope spending
  bool get affectsEnvelopeSpending =>
      this == purchase || this == cashExpense || this == bankFee;
}

/// Direction of money flow.
enum TransactionDirection {
  /// Money coming in
  inflow,

  /// Money going out
  outflow,

  /// Money moving between accounts (no net change)
  transfer,

  /// Direction not implied by the type: `adjustment` and `unknown`.
  ///
  /// Not "no movement" - an adjustment moves a balance. It means the *type*
  /// carries no direction, so the sign of `Transaction.amount` carries it
  /// instead and `Transaction.signedAmount` passes that sign straight through.
  neutral,
}
