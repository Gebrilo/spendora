import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/enums/transaction_source.dart';
import 'message_source.dart';

/// Handles text shared to the app via Android's share intent system.
///
/// When a user shares text from another app (e.g., SMS app), this handler
/// receives and processes that text.
class ShareIntentHandler implements MessageSource {
  static const _channel = MethodChannel('com.spendora/share');

  final _pendingTextController = StreamController<String>.broadcast();

  /// Stream of text shared to the app.
  Stream<String> get onTextShared => _pendingTextController.stream;

  /// Text that was shared when the app was launched.
  String? _initialText;

  ShareIntentHandler() {
    _setupMethodChannel();
  }

  void _setupMethodChannel() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onTextShared':
          final text = call.arguments as String?;
          if (text != null && text.isNotEmpty) {
            _pendingTextController.add(text);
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
  String get sourceId => 'share_intent';

  @override
  String get displayName => 'Share to App';

  @override
  bool get isAvailable => Platform.isAndroid || Platform.isIOS;

  @override
  Future<bool> get isEnabled async => isAvailable;

  @override
  Future<bool> requestPermission() async => true; // No permission needed

  @override
  Future<void> openSettings() async {
    // No settings needed for share intent
  }

  /// Gets any text that was shared when the app launched.
  ///
  /// Call this during app initialization to handle cold-start shares.
  /// Returns null if no text was shared or already consumed.
  Future<String?> getInitialText() async {
    if (!isAvailable) return null;

    if (_initialText != null) {
      final text = _initialText;
      _initialText = null;
      return text;
    }

    try {
      final result = await _channel.invokeMethod<String>('getInitialText');
      return result;
    } on PlatformException catch (_) {
      return null;
    } on MissingPluginException catch (_) {
      return null;
    }
  }

  /// Clears any pending shared text.
  Future<void> clearPendingText() async {
    _initialText = null;
    try {
      await _channel.invokeMethod<void>('clearPendingText');
    } on PlatformException catch (_) {
      // Ignore
    } on MissingPluginException catch (_) {
      // Ignore
    }
  }

  /// Creates a RawFinancialMessage from shared text.
  RawFinancialMessage createMessage(String text) {
    return RawFinancialMessage(
      body: text.trim(),
      sender: null, // Unknown sender from share intent
      receivedAt: DateTime.now(),
      source: TransactionSource.sharedText,
    );
  }

  /// Disposes resources.
  void dispose() {
    _pendingTextController.close();
  }
}

/// Configuration for the share intent UI prompt.
class ShareIntentConfig {
  /// Title shown in the share sheet.
  static const shareTargetLabel = 'Import to Spendora';

  /// Icon resource for the share target (optional).
  static const shareTargetIcon = 'ic_launcher';

  /// Instructions shown when text is shared.
  static const importPromptTitle = 'Import Bank Message';

  static const importPromptMessage =
      'Do you want to import this bank message as a transaction?';
}
