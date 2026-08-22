import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/value_objects/money.dart';

/// The fingerprint that decides whether a bank message has already been
/// imported.
///
/// Lifted out of `CibMessageParser._generateHash`, which is still its only
/// producer, because it now has a second *consumer*: `MisparsedAmountRepair`
/// recomputes it for candidate amounts to prove which stored row came from which
/// message. Two copies of this rule would put that proof at the mercy of them
/// staying identical, and a drifted copy would report "nothing to repair" rather
/// than failing loudly.
abstract final class MessageSourceHash {
  /// The hash for [message] read as [amount] on [transactionDate].
  ///
  /// [amount] is a parameter rather than being taken from a parse result
  /// precisely so a caller can ask "what would this message have hashed to if it
  /// had been read as *this* figure?" - see [MisparsedAmountRepair].
  static String of({
    required String bankId,
    required RawFinancialMessage message,
    required Money? amount,
    required DateTime transactionDate,
  }) {
    final components = [
      bankId,
      message.sender ?? '',
      amount?.minorUnits.toString() ?? '',
      // The transaction's own date, not the message's arrival date. Those are
      // the same thing for an SMS read out of the inbox, but a pasted or shared
      // message arrives with DateTime.now(), so hashing arrival made one message
      // hash differently on Monday and Tuesday and import twice. A date belongs
      // in the hash - without one, a subscription charging the same amount at
      // the same merchant every month would collapse into a single transaction -
      // but it has to be the date the transaction happened.
      transactionDate.toIso8601String().substring(0, 10),
      // The message content itself, not merely its length: two distinct
      // transactions on the same day for the same amount routinely produce
      // equal-length bodies, and hashing the length collapsed them into one,
      // silently discarding the second as a duplicate. normalizedBody is used
      // so that case and surrounding whitespace still dedupe correctly.
      message.normalizedBody,
    ];

    final input = components.join('|');
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    return digest.toString().substring(0, 32);
  }
}
