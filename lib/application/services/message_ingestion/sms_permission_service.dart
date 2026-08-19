import 'dart:io';

import 'package:flutter/services.dart';

/// Status of SMS permission.
enum SmsPermissionStatus {
  /// Permission has been granted.
  granted,

  /// Permission has been denied (can request again).
  denied,

  /// Permission permanently denied (must go to settings).
  permanentlyDenied,

  /// SMS reading is not supported on this platform.
  notSupported,

  /// Permission status is unknown.
  unknown,
}

/// Service for managing SMS read permissions on Android.
///
/// On iOS, this is not supported as iOS doesn't allow direct SMS access.
/// iOS users must use the Share Extension or Shortcuts integration instead.
class SmsPermissionService {
  static const _channel = MethodChannel('com.spendora/sms');

  /// Checks if SMS reading is supported on this platform.
  bool get isSupported => Platform.isAndroid;

  /// Gets the current SMS permission status.
  Future<SmsPermissionStatus> checkPermission() async {
    if (!isSupported) {
      return SmsPermissionStatus.notSupported;
    }

    try {
      final result = await _channel.invokeMethod<String>('checkPermission');
      return _parseStatus(result);
    } on PlatformException catch (_) {
      return SmsPermissionStatus.unknown;
    } on MissingPluginException catch (_) {
      // Method channel not implemented yet
      return SmsPermissionStatus.unknown;
    }
  }

  /// Requests SMS read permission.
  ///
  /// Returns the new permission status after the request.
  Future<SmsPermissionStatus> requestPermission() async {
    if (!isSupported) {
      return SmsPermissionStatus.notSupported;
    }

    try {
      final result = await _channel.invokeMethod<String>('requestPermission');
      return _parseStatus(result);
    } on PlatformException catch (_) {
      return SmsPermissionStatus.denied;
    } on MissingPluginException catch (_) {
      return SmsPermissionStatus.unknown;
    }
  }

  /// Opens app settings where user can manage permissions.
  Future<bool> openAppSettings() async {
    if (!isSupported) return false;

    try {
      final result = await _channel.invokeMethod<bool>('openAppSettings');
      return result ?? false;
    } on PlatformException catch (_) {
      return false;
    } on MissingPluginException catch (_) {
      return false;
    }
  }

  /// Checks if READ_SMS permission should show rationale.
  ///
  /// Returns true if we should explain why we need the permission
  /// before requesting it.
  Future<bool> shouldShowRationale() async {
    if (!isSupported) return false;

    try {
      final result = await _channel.invokeMethod<bool>('shouldShowRationale');
      return result ?? false;
    } on PlatformException catch (_) {
      return false;
    } on MissingPluginException catch (_) {
      return false;
    }
  }

  SmsPermissionStatus _parseStatus(String? status) {
    switch (status) {
      case 'granted':
        return SmsPermissionStatus.granted;
      case 'denied':
        return SmsPermissionStatus.denied;
      case 'permanentlyDenied':
        return SmsPermissionStatus.permanentlyDenied;
      default:
        return SmsPermissionStatus.unknown;
    }
  }
}

/// Explanation for why SMS permission is needed.
class SmsPermissionRationale {
  static const title = 'SMS Access';

  static const description = '''
Spendora can automatically read bank SMS messages to track your transactions.

This permission is used to:
• Automatically import CIB bank transaction notifications
• Save you time entering transactions manually
• Keep your budget up to date

Your SMS messages:
• Are processed entirely on your device
• Are never sent to any server
• Original message text is not stored
• Only transaction data (amount, merchant, date) is kept

You can still use Spendora without this permission by:
• Sharing bank messages from your SMS app
• Pasting message text manually
''';

  static const shortDescription =
      'Read bank SMS to automatically track transactions. '
      'All processing happens on your device.';
}
