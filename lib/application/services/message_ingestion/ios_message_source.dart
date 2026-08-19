import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/enums/transaction_source.dart';
import 'message_source.dart';

/// Handles messages received via iOS Share Extension and Shortcuts.
///
/// On iOS, SMS cannot be read directly. Instead, users can:
/// 1. Share messages from the Messages app using the Share Extension
/// 2. Set up Shortcuts automations to forward bank SMS to Spendora
class IosMessageSource implements MessageSource {
  static const _channel = MethodChannel('com.spendora/ios_messages');

  final _pendingMessagesController = StreamController<String>.broadcast();

  /// Stream of messages received from iOS.
  Stream<String> get onMessageReceived => _pendingMessagesController.stream;

  /// Pending message from cold start.
  String? _initialMessage;

  IosMessageSource() {
    _setupMethodChannel();
  }

  void _setupMethodChannel() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onMessageReceived':
          final text = call.arguments as String?;
          if (text != null && text.isNotEmpty) {
            _pendingMessagesController.add(text);
          }
          return null;
        default:
          throw PlatformException(
            code: 'UNIMPLEMENTED',
            message: 'Method ${call.method} not implemented',
          );
      }
    });
  }

  @override
  String get sourceId => 'ios_share';

  @override
  String get displayName => 'iOS Share/Shortcuts';

  @override
  bool get isAvailable => Platform.isIOS;

  @override
  Future<bool> get isEnabled async => isAvailable;

  @override
  Future<bool> requestPermission() async => true; // No permission needed

  @override
  Future<void> openSettings() async {
    // Could open Shortcuts app or Settings
    try {
      await _channel.invokeMethod<void>('openShortcutsApp');
    } catch (_) {
      // Ignore if not implemented
    }
  }

  /// Gets any message that was shared when the app launched.
  Future<String?> getInitialMessage() async {
    if (!isAvailable) return null;

    if (_initialMessage != null) {
      final msg = _initialMessage;
      _initialMessage = null;
      return msg;
    }

    try {
      final result = await _channel.invokeMethod<String>('getInitialMessage');
      return result;
    } on PlatformException catch (_) {
      return null;
    } on MissingPluginException catch (_) {
      return null;
    }
  }

  /// Checks if there are pending messages from the Share Extension.
  Future<List<String>> getPendingMessages() async {
    if (!isAvailable) return [];

    try {
      final result = await _channel.invokeMethod<List<dynamic>>('getPendingMessages');
      if (result == null) return [];
      return result.whereType<String>().toList();
    } on PlatformException catch (_) {
      return [];
    } on MissingPluginException catch (_) {
      return [];
    }
  }

  /// Clears pending messages after processing.
  Future<void> clearPendingMessages() async {
    if (!isAvailable) return;

    try {
      await _channel.invokeMethod<void>('clearPendingMessages');
    } catch (_) {
      // Ignore
    }
  }

  /// Creates a RawFinancialMessage from text received via iOS.
  RawFinancialMessage createMessage(String text, {String? sender}) {
    return RawFinancialMessage(
      body: text.trim(),
      sender: sender,
      receivedAt: DateTime.now(),
      source: TransactionSource.iosShortcut,
    );
  }

  /// Disposes resources.
  void dispose() {
    _pendingMessagesController.close();
  }
}

/// Information about iOS Shortcuts setup.
class IosShortcutsInfo {
  /// Name of the shortcut to create.
  static const shortcutName = 'Import to Spendora';

  /// Instructions for setting up the automation.
  static const setupInstructions = '''
To automatically import bank messages:

1. Open the Shortcuts app
2. Go to Automation tab
3. Tap + to create new automation
4. Select "Message"
5. Choose "Sender Contains" and enter your bank name (e.g., "CIB")
6. Tap "Next"
7. Add action "Open App" → Spendora
8. Add action "Get Text from Input"
9. Tap "Done"

Now when you receive a bank SMS, it will automatically open Spendora for import.
''';

  /// Alternative manual import instructions.
  static const manualInstructions = '''
To manually import a bank message:

1. Open the Messages app
2. Find the bank message
3. Long-press and select the message text
4. Tap "Share"
5. Select "Spendora" from the share sheet
''';
}

/// Configuration for the iOS Share Extension.
class IosShareExtensionConfig {
  /// App Group identifier for sharing data.
  static const appGroupId = 'group.com.spendora.shared';

  /// Key for pending messages in UserDefaults.
  static const pendingMessagesKey = 'pendingBankMessages';

  /// Key for the last processed timestamp.
  static const lastProcessedKey = 'lastProcessedTimestamp';
}
