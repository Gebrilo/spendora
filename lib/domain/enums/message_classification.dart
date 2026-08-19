/// Classification of a bank message before full parsing.
///
/// Lives in the domain layer rather than beside `BankMessageParser` because
/// `ParseSuccess` carries it: the parsers decide the value, but the parse
/// result - a domain entity - is what hands it to the rest of the app.
enum MessageClassification {
  /// Card purchase/POS transaction
  purchase,

  /// ATM withdrawal
  atmWithdrawal,

  /// Incoming transfer/deposit
  incomingTransfer,

  /// Outgoing transfer
  outgoingTransfer,

  /// Salary credit
  salary,

  /// Refund
  refund,

  /// Bank fee/charge
  fee,

  /// Balance inquiry (not a transaction)
  balanceInquiry,

  /// Promotional/marketing message
  promotional,

  /// OTP/security code
  securityCode,

  /// Service notification (not financial)
  serviceNotification,

  /// Unknown message type
  unknown,
}

/// Extension to check if classification represents a financial transaction.
extension MessageClassificationX on MessageClassification {
  bool get isFinancial {
    switch (this) {
      case MessageClassification.purchase:
      case MessageClassification.atmWithdrawal:
      case MessageClassification.incomingTransfer:
      case MessageClassification.outgoingTransfer:
      case MessageClassification.salary:
      case MessageClassification.refund:
      case MessageClassification.fee:
        return true;
      case MessageClassification.balanceInquiry:
      case MessageClassification.promotional:
      case MessageClassification.securityCode:
      case MessageClassification.serviceNotification:
      case MessageClassification.unknown:
        return false;
    }
  }
}
