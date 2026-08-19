import '../../../domain/entities/parsed_transaction.dart';
import '../../../domain/entities/raw_financial_message.dart';
import 'bank_message_parser.dart';
import 'cib/cib_message_parser.dart';

/// Registry of all supported bank message parsers.
///
/// Manages parser selection and delegates parsing to the appropriate
/// bank-specific parser.
class MessageParserRegistry {
  final List<BankMessageParser> _parsers;

  MessageParserRegistry({List<BankMessageParser>? parsers})
      : _parsers = parsers ?? _defaultParsers();

  /// Creates registry with default parsers.
  static List<BankMessageParser> _defaultParsers() {
    return [
      CibMessageParser(),
      // Add more bank parsers here as they are implemented
    ];
  }

  /// All registered parsers.
  List<BankMessageParser> get parsers => List.unmodifiable(_parsers);

  /// Finds the best parser for a message.
  ///
  /// Returns null if no parser supports this message with sufficient confidence.
  BankMessageParser? findParser(RawFinancialMessage message) {
    BankMessageParser? bestParser;
    double bestScore = 0;

    for (final parser in _parsers) {
      final score = parser.supports(message);
      if (score > bestScore && score >= 0.5) {
        bestScore = score;
        bestParser = parser;
      }
    }

    return bestParser;
  }

  /// Parses a message using the best available parser.
  ///
  /// Returns [ParseSkipped] if no suitable parser is found.
  ParseResult parseMessage(RawFinancialMessage message) {
    final parser = findParser(message);

    if (parser == null) {
      return ParseSkipped(const ParseFailure(
        reason: ParseFailureReason.unsupportedBank,
        message: 'No parser found for this message',
      ));
    }

    return parser.parse(message);
  }

  /// Classifies a message without full parsing.
  MessageClassification? classifyMessage(RawFinancialMessage message) {
    final parser = findParser(message);
    if (parser == null) return null;
    return parser.classify(message);
  }

  /// Checks if a message appears to be from a supported bank.
  bool isSupported(RawFinancialMessage message) {
    return findParser(message) != null;
  }

  /// Gets parser for a specific bank ID.
  BankMessageParser? getParserByBankId(String bankId) {
    for (final parser in _parsers) {
      if (parser.bankId == bankId) return parser;
    }
    return null;
  }
}
