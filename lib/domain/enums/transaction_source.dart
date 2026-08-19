/// Source of how a transaction was created.
enum TransactionSource {
  /// Automatically parsed from Android SMS
  androidSms('SMS (Android)', 'sms'),

  /// iOS Shortcuts automation
  iosShortcut('Shortcut (iOS)', 'bolt'),

  /// Shared text from another app
  sharedText('Shared Text', 'share'),

  /// Manually entered by user
  manual('Manual Entry', 'edit'),

  /// Imported from file (CSV, etc.)
  importedFile('File Import', 'upload_file'),

  /// Future bank API integration
  bankApi('Bank API', 'account_balance');

  const TransactionSource(this.displayName, this.iconName);

  /// Human-readable name for display
  final String displayName;

  /// Material icon name
  final String iconName;

  /// Whether this source is automatic (vs manual)
  bool get isAutomatic =>
      this == androidSms || this == iosShortcut || this == bankApi;

  /// Whether this source requires user confirmation
  bool get requiresConfirmation => isAutomatic;
}
