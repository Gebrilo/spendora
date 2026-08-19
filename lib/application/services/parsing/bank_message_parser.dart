import '../../../domain/entities/parsed_transaction.dart';
import '../../../domain/entities/raw_financial_message.dart';

/// Interface for bank message parsers.
///
/// Each supported bank should have its own parser implementation.
abstract class BankMessageParser {
  /// Unique identifier for this bank.
  String get bankId;

  /// Display name for this bank.
  String get bankName;

  /// Known sender identifiers for this bank (e.g., "CIB", "CIB Bank").
  List<String> get knownSenders;

  /// Tests if this parser supports the given message.
  ///
  /// Returns a confidence score (0.0 to 1.0) indicating how likely
  /// this message is from this bank. Returns 0 if definitely not supported.
  double supports(RawFinancialMessage message);

  /// Attempts to parse the message into a transaction.
  ///
  /// Returns a [ParseResult] which is either:
  /// - [ParseSuccess] with the parsed transaction
  /// - [ParseSkipped] with the reason for skipping
  ParseResult parse(RawFinancialMessage message);

  /// Classifies the message type before full parsing.
  ///
  /// Returns null if the message type cannot be determined.
  MessageClassification? classify(RawFinancialMessage message);
}

/// Classification of a bank message before full parsing.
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
