import '../../../domain/entities/raw_financial_message.dart';

/// Result of a message ingestion operation.
sealed class IngestionResult {
  const IngestionResult();
}

/// Message was successfully parsed and processed.
class IngestionSuccess extends IngestionResult {
  final String transactionId;
  final String description;
  final bool needsReview;

  const IngestionSuccess({
    required this.transactionId,
    required this.description,
    this.needsReview = false,
  });
}

/// Message was skipped (not financial, promotional, etc.).
class IngestionSkipped extends IngestionResult {
  final String reason;

  const IngestionSkipped(this.reason);
}

/// Message was already processed (duplicate).
class IngestionDuplicate extends IngestionResult {
  final String existingTransactionId;

  const IngestionDuplicate(this.existingTransactionId);
}

/// Message could not be parsed.
class IngestionFailed extends IngestionResult {
  final String error;

  const IngestionFailed(this.error);
}

/// Abstraction for message sources (SMS, Share Intent, Paste, etc.).
abstract class MessageSource {
  /// Unique identifier for this source.
  String get sourceId;

  /// Display name for this source.
  String get displayName;

  /// Whether this source is available on the current platform.
  bool get isAvailable;

  /// Whether the source is currently enabled/has permission.
  Future<bool> get isEnabled;

  /// Request permission to use this source.
  /// Returns true if permission was granted.
  Future<bool> requestPermission();

  /// Opens system settings for this source's permission.
  Future<void> openSettings();
}

/// Statistics about message ingestion.
class IngestionStats {
  final int totalProcessed;
  final int successful;
  final int skipped;
  final int duplicates;
  final int failed;
  final DateTime? lastProcessedAt;

  const IngestionStats({
    this.totalProcessed = 0,
    this.successful = 0,
    this.skipped = 0,
    this.duplicates = 0,
    this.failed = 0,
    this.lastProcessedAt,
  });

  IngestionStats copyWith({
    int? totalProcessed,
    int? successful,
    int? skipped,
    int? duplicates,
    int? failed,
    DateTime? lastProcessedAt,
  }) {
    return IngestionStats(
      totalProcessed: totalProcessed ?? this.totalProcessed,
      successful: successful ?? this.successful,
      skipped: skipped ?? this.skipped,
      duplicates: duplicates ?? this.duplicates,
      failed: failed ?? this.failed,
      lastProcessedAt: lastProcessedAt ?? this.lastProcessedAt,
    );
  }
}

/// Configuration for SMS scanning.
class SmsScanConfig {
  /// How far back to scan for messages.
  final Duration lookbackPeriod;

  /// Maximum number of messages to scan.
  final int maxMessages;

  /// Known bank sender IDs to filter by (if empty, scans all).
  final List<String> bankSenders;

  const SmsScanConfig({
    this.lookbackPeriod = const Duration(days: 90),
    this.maxMessages = 500,
    this.bankSenders = const ['CIB', 'CIBBank', 'CIB Bank'],
  });
}

/// Result of an SMS scan operation.
class SmsScanResult {
  final int totalScanned;
  final int matched;
  final int processed;
  final int skipped;
  final int duplicates;
  final int failed;

  /// How many of the [processed] transactions were stored as needing review.
  ///
  /// The signal for the single aggregate "N transactions need review"
  /// notification a scan may raise in place of one alert per transaction. A
  /// per-scan delta: use it to decide *whether* to notify, and
  /// `TransactionRepository.getNeedsReviewCount()` for the figure actually
  /// shown, since that notification replaces rather than stacks. See
  /// `BatchIngestionResult.needsReview` for the full reasoning.
  final int needsReview;

  final List<String> errors;
  final Duration duration;

  const SmsScanResult({
    required this.totalScanned,
    required this.matched,
    required this.processed,
    required this.skipped,
    required this.duplicates,
    required this.failed,
    this.needsReview = 0,
    required this.errors,
    required this.duration,
  });

  @override
  String toString() {
    return 'SmsScanResult('
        'scanned: $totalScanned, '
        'matched: $matched, '
        'processed: $processed, '
        'skipped: $skipped, '
        'duplicates: $duplicates, '
        'failed: $failed, '
        'needsReview: $needsReview)';
  }
}
