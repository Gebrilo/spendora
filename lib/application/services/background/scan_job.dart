/// The body of the periodic background ingestion sweep, as a plain function.
///
/// Extracted from the scheduler on purpose. `workmanager` runs its callback in
/// a background isolate with no plugin registration, no Riverpod container and
/// no widget binding, which is not a place a unit test can go. Keeping the
/// decision here — as a function that takes its collaborators as parameters and
/// *returns* the alert instead of delivering it — means every branch below is
/// exercised with two mocks, no isolate, no database and no notification
/// plugin. The scheduler task owns registration, dependency construction and
/// delivery; this file owns "did the sweep find anything worth saying, and what
/// should it say".
library;

import '../message_ingestion/message_ingestion_service.dart';
import '../message_ingestion/message_source.dart';
import '../message_ingestion/sms_inbox_reader.dart';
import '../notifications/app_notification.dart';

/// Runs one background ingestion sweep and returns the alert to show, if any.
///
/// Returns null when there is nothing to announce, which is the common case:
/// most hourly sweeps find no new bank SMS at all.
///
/// ## At most one notification, ever
///
/// A sweep that ingests thirty transactions returns *one* alert saying so, on
/// [NotificationChannelId.review] with the fixed [needsReviewNotificationId].
/// One alert per transaction would bury the notification shade after a bulk
/// import, which is exactly the failure [needsReviewNotificationId] exists to
/// prevent.
///
/// ## Trigger on the delta, count from the backlog
///
/// [SmsScanResult.needsReview] — the per-sweep delta — decides *whether* to
/// speak; [backlogCount] supplies the number the body shows. The two are
/// different questions and need different numbers:
///
/// * The delta must be the trigger, or a sweep that found nothing new would
///   re-announce a standing backlog every hour.
/// * The backlog must be the figure shown, because
///   [needsReviewNotificationId] is *fixed*, so Android **replaces** rather
///   than stacks. Two sweeps an hour apart each finding one item would
///   otherwise post "1 transaction needs review" twice, the second silently
///   overwriting the first, and the user's actual queue of 13 would never be
///   mentioned. A re-read backlog is also self-correcting: it stays true if
///   the user reviews some items before tapping, whereas a delta goes stale
///   the moment it is delivered.
///
/// Hence the shape "1 new, 13 waiting in total". The caller reads the backlog
/// with `TransactionRepository.getNeedsReviewCount()`.
///
/// ## Parameters
///
/// [reader] and [ingestion] arrive as parameters rather than being resolved
/// from a provider so that a test can pass mocks; see the note on the library
/// above. [config] arrives the same way, and for the further reason given on
/// the parameter itself: the window is the user's to choose, so this function
/// must not be able to fall back to a built-in one.
///
/// [notifyNeedsReview] is the user's notification preference for this
/// category. [genericContent] is the `genericNotifications` privacy
/// preference. [backlogCount] is the total number of transactions currently
/// awaiting review, including the ones this sweep just added.
Future<AppNotification?> runScanJob({
  required SmsInboxReader reader,
  required MessageIngestionService ingestion,

  /// The window and cap this sweep reads with, built from the user's
  /// preferences by [runBackgroundSweep]. Required rather than defaulted: this
  /// call site took `SmsScanConfig`'s const default 90 days, so a defaulted
  /// parameter here is exactly how a changed setting would silently fail to
  /// reach the background sweep.
  required SmsScanConfig config,
  required bool notifyNeedsReview,
  required bool genericContent,
  required int backlogCount,
}) async {
  // Nothing to read: SMS is unavailable on this platform, or READ_SMS was
  // never granted. Return before touching the ingestion pipeline — a scan
  // would only read an empty inbox and spend battery doing it.
  //
  // isEnabled goes through the permission plugin, so in a background isolate
  // it is as capable of failing as the read itself, and it is guarded the same
  // way.
  bool enabled;
  try {
    enabled = await reader.isEnabled;
  } on SmsReadException {
    return null;
  }
  if (!enabled) return null;

  final SmsScanResult result;
  try {
    result = await ingestion.scanSmsInbox(reader, config: config);
  } on SmsReadException {
    // Permission revoked between scheduling and running, or the platform
    // channel refused the query. Swallowed rather than rethrown: a background
    // task that throws is retried and re-logged by the scheduler, and neither
    // helps — the permission will not come back because we tried again, and
    // the next sweep re-reads the same inbox anyway. Failing quietly is the
    // whole benefit.
    return null;
  }

  // Deliberately *after* the scan. Ingesting the messages is valuable on its
  // own — the transactions land in the review queue and the Home banner shows
  // them next time the app opens — so an opted-out user still gets their inbox
  // swept. The preference governs the announcement, not the work.
  if (!notifyNeedsReview) return null;

  final delta = result.needsReview;
  if (delta <= 0) return null;

  // The backlog is read separately from the scan and can therefore disagree
  // with the delta: the user may review items on another screen while the
  // sweep runs, or a caller may pass a stale figure. A total below the delta
  // would produce "3 new, 1 waiting in total", so the delta wins as a floor.
  final total = backlogCount < delta ? delta : backlogCount;

  return AppNotification(
    id: needsReviewNotificationId,
    channel: NotificationChannelId.review,
    title: genericContent ? _genericTitle : _detailedTitle,
    body: _body(delta: delta, total: total, generic: genericContent),
    deepLink: reviewInboxDeepLink,
  );
}

/// Route the review alert opens, matching `AppRoutes.reviewInbox`.
///
/// Spelled out rather than imported: this file is reachable from a background
/// isolate and must stay clear of `lib/presentation`, which pulls in Flutter
/// widgets and the router.
const String reviewInboxDeepLink = '/transactions/review';

/// Title used when [genericContent] is set. Names a category, not a figure.
const String _genericTitle = 'Transactions to review';

/// Title used for the richer body. Also free of amounts and merchants — a
/// title shows on the lock screen just as a body does, so there is no reason
/// to put anything in it that the generic branch would strip.
const String _detailedTitle = 'New transactions to categorize';

/// Composes the alert body.
///
/// ## What `generic` actually changes here
///
/// Little, and that is expected. The sweep hands back counts, not
/// transactions — [SmsScanResult] carries no amount and no merchant — so
/// there is nothing sensitive available to leak even in the detailed branch,
/// and the two bodies differ in tone rather than in redaction. Counts stay in
/// both: the `genericNotifications` preference is about amounts and merchant
/// names on a lock screen, and "3 transactions" reveals neither.
///
/// The branch still exists rather than collapsing to one string, because a
/// later change that enriches the detailed copy — "EGP 450 at Carrefour and 2
/// more" — would then leak on a lock screen with no reminder that a privacy
/// preference applied. Anything naming an amount or a merchant belongs in the
/// non-generic branch only, and the tests assert the generic branch stays
/// clean.
String _body({required int delta, required int total, required bool generic}) {
  // A first sweep, or a user who keeps the queue empty: the delta *is* the
  // backlog, and "3 new, 3 waiting in total" reads like a bug. Say it once.
  if (delta >= total) {
    return generic
        ? '${_count(delta)} waiting for review.'
        : '${_count(delta)} to categorize. Tap to review.';
  }

  return generic
      ? '$delta new, $total waiting for review in total.'
      : '${_count(delta)} just arrived, $total waiting in total. '
          'Tap to categorize.';
}

/// "1 transaction" / "3 transactions".
String _count(int n) => n == 1 ? '1 transaction' : '$n transactions';
