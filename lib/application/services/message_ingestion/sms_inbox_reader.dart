import 'dart:io';

import 'package:flutter/services.dart';

import '../../../domain/entities/raw_financial_message.dart';
import 'message_source.dart';
import 'sms_permission_service.dart';

/// Represents a raw SMS message from the device inbox.
class SmsMessage {
  /// The message ID in the SMS database.
  final int id;

  /// The sender address (phone number or alphanumeric ID).
  final String address;

  /// The message body text.
  final String body;

  /// When the message was received (milliseconds since epoch).
  final int dateReceived;

  /// Whether the message has been read.
  final bool isRead;

  /// SIM slot for multi-SIM devices (0 or 1).
  final int? simSlot;

  const SmsMessage({
    required this.id,
    required this.address,
    required this.body,
    required this.dateReceived,
    this.isRead = false,
    this.simSlot,
  });

  /// Creates from a map (used for platform channel communication).
  factory SmsMessage.fromMap(Map<dynamic, dynamic> map) {
    return SmsMessage(
      id: map['id'] as int? ?? 0,
      address: map['address'] as String? ?? '',
      body: map['body'] as String? ?? '',
      dateReceived: map['dateReceived'] as int? ?? 0,
      isRead: map['isRead'] as bool? ?? false,
      simSlot: map['simSlot'] as int?,
    );
  }

  /// Converts to a RawFinancialMessage for parsing.
  RawFinancialMessage toRawMessage() {
    return RawFinancialMessage.fromSms(
      body: body,
      sender: address,
      receivedAt: DateTime.fromMillisecondsSinceEpoch(dateReceived),
      simSlot: simSlot,
    );
  }

  /// The received timestamp as DateTime.
  DateTime get receivedAt => DateTime.fromMillisecondsSinceEpoch(dateReceived);

  @override
  String toString() => 'SmsMessage(id: $id, address: $address, date: $receivedAt)';
}

/// Query parameters for reading SMS messages.
class SmsQuery {
  /// Filter by sender addresses (e.g., 'CIB', 'CIBBank').
  /// If empty, all messages are returned.
  final List<String> senders;

  /// Only return messages after this date.
  final DateTime? after;

  /// Only return messages before this date.
  final DateTime? before;

  /// Maximum number of messages to return.
  final int limit;

  /// Offset for pagination.
  final int offset;

  /// Only return unread messages.
  final bool unreadOnly;

  const SmsQuery({
    this.senders = const [],
    this.after,
    this.before,
    this.limit = 100,
    this.offset = 0,
    this.unreadOnly = false,
  });

  Map<String, dynamic> toMap() {
    return {
      'senders': senders,
      'afterMillis': after?.millisecondsSinceEpoch,
      'beforeMillis': before?.millisecondsSinceEpoch,
      'limit': limit,
      'offset': offset,
      'unreadOnly': unreadOnly,
    };
  }
}

/// Service for reading SMS messages from the Android inbox.
///
/// This service requires READ_SMS permission to function.
/// Use [SmsPermissionService] to request permission before using this service.
class SmsInboxReader implements MessageSource {
  static const _channel = MethodChannel('com.spendora/sms');

  final SmsPermissionService _permissionService;

  /// Known bank sender IDs to filter SMS.
  static const defaultBankSenders = ['CIB', 'CIBBank', 'CIB Bank', 'CIB-Bank'];

  SmsInboxReader({SmsPermissionService? permissionService})
      : _permissionService = permissionService ?? SmsPermissionService();

  @override
  String get sourceId => 'android_sms';

  @override
  String get displayName => 'SMS Inbox';

  @override
  bool get isAvailable => Platform.isAndroid;

  @override
  Future<bool> get isEnabled async {
    if (!isAvailable) return false;
    final status = await _permissionService.checkPermission();
    return status == SmsPermissionStatus.granted;
  }

  @override
  Future<bool> requestPermission() async {
    final status = await _permissionService.requestPermission();
    return status == SmsPermissionStatus.granted;
  }

  @override
  Future<void> openSettings() async {
    await _permissionService.openAppSettings();
  }

  /// Reads SMS messages matching the query.
  ///
  /// Requires READ_SMS permission. Check [isEnabled] before calling.
  Future<List<SmsMessage>> readMessages(SmsQuery query) async {
    if (!isAvailable) {
      return [];
    }

    try {
      final result = await _channel.invokeMethod<List<dynamic>>(
        'readMessages',
        query.toMap(),
      );

      if (result == null) return [];

      return result
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => SmsMessage.fromMap(m))
          .toList();
    } on PlatformException catch (e) {
      throw SmsReadException('Failed to read SMS: ${e.message}');
    } on MissingPluginException catch (_) {
      // Method channel not implemented
      return [];
    }
  }

  /// Reads bank SMS messages using default filters.
  ///
  /// Filters by known bank senders and within the lookback period.
  ///
  /// [lookback] is required. It used to default to 90 days, which was a fourth
  /// copy of a number the user now chooses: callers build it from
  /// `SmsScanConfig`, which builds it from `UserPreferences.scanLookbackDays`.
  /// A default here could only ever be reached by a caller that forgot to pass
  /// the setting, and it would read a window the user did not ask for without
  /// saying so.
  Future<List<SmsMessage>> readBankMessages({
    required Duration lookback,
    List<String> senders = defaultBankSenders,
    int limit = 500,
  }) async {
    final query = SmsQuery(
      senders: senders,
      after: DateTime.now().subtract(lookback),
      limit: limit,
    );

    return readMessages(query);
  }

  /// Gets the count of messages matching the query.
  Future<int> countMessages(SmsQuery query) async {
    if (!isAvailable) return 0;

    try {
      final result = await _channel.invokeMethod<int>(
        'countMessages',
        query.toMap(),
      );
      return result ?? 0;
    } on PlatformException catch (_) {
      return 0;
    } on MissingPluginException catch (_) {
      return 0;
    }
  }

  /// Gets the timestamp of the most recent message from bank senders.
  Future<DateTime?> getLastBankMessageDate({
    List<String> senders = defaultBankSenders,
  }) async {
    final messages = await readMessages(SmsQuery(
      senders: senders,
      limit: 1,
    ));

    if (messages.isEmpty) return null;
    return messages.first.receivedAt;
  }
}

/// Exception thrown when SMS reading fails.
class SmsReadException implements Exception {
  final String message;

  const SmsReadException(this.message);

  @override
  String toString() => 'SmsReadException: $message';
}
