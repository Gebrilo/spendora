import 'package:equatable/equatable.dart';

import '../enums/transaction_source.dart';

/// Represents a raw financial message before parsing.
///
/// This is the input to the bank message parsing system.
/// After parsing, it becomes a ParsedTransaction.
class RawFinancialMessage extends Equatable {
  /// The raw text content of the message.
  final String body;

  /// The sender identifier (e.g., "CIB", phone number).
  final String? sender;

  /// When the message was received.
  final DateTime receivedAt;

  /// Source of this message.
  final TransactionSource source;

  /// Optional: SIM slot for multi-SIM devices.
  final int? simSlot;

  const RawFinancialMessage({
    required this.body,
    this.sender,
    required this.receivedAt,
    required this.source,
    this.simSlot,
  });

  /// Creates from an SMS message.
  factory RawFinancialMessage.fromSms({
    required String body,
    required String sender,
    required DateTime receivedAt,
    int? simSlot,
  }) {
    return RawFinancialMessage(
      body: body,
      sender: sender,
      receivedAt: receivedAt,
      source: TransactionSource.androidSms,
      simSlot: simSlot,
    );
  }

  /// Creates from shared text.
  factory RawFinancialMessage.fromSharedText({
    required String text,
  }) {
    return RawFinancialMessage(
      body: text,
      sender: null,
      receivedAt: DateTime.now(),
      source: TransactionSource.sharedText,
    );
  }

  /// Creates from iOS shortcut.
  factory RawFinancialMessage.fromShortcut({
    required String text,
    String? sender,
  }) {
    return RawFinancialMessage(
      body: text,
      sender: sender,
      receivedAt: DateTime.now(),
      source: TransactionSource.iosShortcut,
    );
  }

  /// Normalized body text for comparison.
  String get normalizedBody => body.toLowerCase().trim();

  @override
  List<Object?> get props => [body, sender, receivedAt, source, simSlot];
}
