import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Service for managing app security features.
///
/// Handles:
/// - Screenshot protection (app switcher blur)
/// - Secure window flags
/// - Log sanitization
/// - Security-related settings
class SecurityService {
  static const _channel = MethodChannel('com.spendora/security');

  /// Whether screenshot protection is currently enabled.
  bool _screenshotProtectionEnabled = false;

  /// Gets whether screenshot protection is enabled.
  bool get isScreenshotProtectionEnabled => _screenshotProtectionEnabled;

  /// Enables screenshot protection (hides app content in app switcher).
  ///
  /// On Android: Sets FLAG_SECURE on the window.
  /// On iOS: Adds a blur view when app enters background.
  Future<bool> enableScreenshotProtection() async {
    if (!_supportsScreenshotProtection) return false;

    try {
      final result = await _channel.invokeMethod<bool>('enableSecureMode');
      _screenshotProtectionEnabled = result ?? false;
      return _screenshotProtectionEnabled;
    } on PlatformException catch (_) {
      return false;
    } on MissingPluginException catch (_) {
      return false;
    }
  }

  /// Disables screenshot protection.
  Future<bool> disableScreenshotProtection() async {
    if (!_supportsScreenshotProtection) return true;

    try {
      final result = await _channel.invokeMethod<bool>('disableSecureMode');
      _screenshotProtectionEnabled = !(result ?? true);
      return !_screenshotProtectionEnabled;
    } on PlatformException catch (_) {
      return false;
    } on MissingPluginException catch (_) {
      return false;
    }
  }

  /// Toggles screenshot protection.
  Future<bool> toggleScreenshotProtection() async {
    if (_screenshotProtectionEnabled) {
      return disableScreenshotProtection();
    } else {
      return enableScreenshotProtection();
    }
  }

  bool get _supportsScreenshotProtection =>
      Platform.isAndroid || Platform.isIOS;
}

/// Utility class for sanitizing sensitive data in logs.
///
/// In production builds, this ensures no sensitive financial data
/// is ever written to logs.
class LogSanitizer {
  /// Whether logging is enabled (disabled in release mode).
  static bool get isLoggingEnabled => kDebugMode;

  /// Logs a message only in debug mode.
  static void debug(String message) {
    if (kDebugMode) {
      debugPrint('[Spendora] $message');
    }
  }

  /// Logs an error (always, but sanitized in release).
  static void error(String message, [Object? error, StackTrace? stackTrace]) {
    if (kDebugMode) {
      debugPrint('[Spendora ERROR] $message');
      if (error != null) debugPrint('Error: $error');
      if (stackTrace != null) debugPrint('Stack: $stackTrace');
    } else {
      // In release, log only non-sensitive error info
      debugPrint('[Spendora] Error occurred');
    }
  }

  /// Sanitizes a monetary amount for logging.
  ///
  /// In debug mode, returns the actual amount.
  /// In release mode, returns "***" to hide the value.
  static String sanitizeAmount(dynamic amount) {
    if (kDebugMode) {
      return amount.toString();
    }
    return '***';
  }

  /// Sanitizes merchant name for logging.
  static String sanitizeMerchant(String? merchant) {
    if (kDebugMode) {
      return merchant ?? 'unknown';
    }
    if (merchant == null || merchant.isEmpty) return '***';
    // Show only first 3 chars in release
    return '${merchant.substring(0, merchant.length.clamp(0, 3))}***';
  }

  /// Sanitizes card number/suffix for logging.
  static String sanitizeCardNumber(String? cardSuffix) {
    if (kDebugMode) {
      return cardSuffix ?? '';
    }
    return '****';
  }

  /// Sanitizes an account balance for logging.
  static String sanitizeBalance(dynamic balance) {
    return sanitizeAmount(balance);
  }

  /// Sanitizes a transaction description for logging.
  static String sanitizeTransaction(String description) {
    if (kDebugMode) {
      return description;
    }
    // In release, just indicate a transaction occurred
    return 'Transaction';
  }

  /// Sanitizes an SMS message body for logging.
  ///
  /// SMS bodies should NEVER be logged, even in debug mode,
  /// as they may contain sensitive OTPs or full account numbers.
  static String sanitizeSmsBody(String? body) {
    return '[SMS body hidden]';
  }
}

/// Security configuration constants.
class SecurityConfig {
  /// Whether to enable screenshot protection by default.
  static const defaultScreenshotProtection = true;

  /// Maximum idle time before requiring re-authentication (minutes).
  static const maxIdleTimeMinutes = 5;

  /// Whether to clear clipboard on app pause.
  static const clearClipboardOnPause = true;

  /// Maximum number of failed auth attempts before lockout.
  static const maxFailedAuthAttempts = 5;

  /// Lockout duration after max failed attempts (minutes).
  static const lockoutDurationMinutes = 15;
}

/// Extension to hide sensitive values in toString() methods.
extension SensitiveString on String {
  /// Returns a masked version of the string for logging.
  String get masked {
    if (length <= 4) return '****';
    return '${substring(0, 2)}${'*' * (length - 4)}${substring(length - 2)}';
  }

  /// Returns first few chars only.
  String get truncated {
    if (length <= 3) return this;
    return '${substring(0, 3)}...';
  }
}
