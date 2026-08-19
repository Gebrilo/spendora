import '../../../domain/entities/parsed_transaction.dart';
import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/enums/message_classification.dart';

// Re-exported so the parsing layer stays the obvious place to look for the
// classification, even though the enum itself now lives in the domain layer
// alongside the ParseSuccess that carries it.
export '../../../domain/enums/message_classification.dart';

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
