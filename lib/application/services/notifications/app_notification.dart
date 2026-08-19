/// Value types and stable identifiers for the notification delivery layer.
///
/// Deliberately free of Flutter, Riverpod, repository and plugin dependencies:
/// this file is what the *decision* layers (`BudgetAlertEvaluator`, ingestion,
/// the summary scheduler) talk in, and what tests assert on. The real plugin
/// lives behind [NotificationService] in `notification_service.dart`.
library;

import 'dart:convert';

import 'package:equatable/equatable.dart';

/// Android channel an alert belongs to.
///
/// Separate channels let the user mute one category in system settings
/// instead of silencing the whole app.
enum NotificationChannelId {
  /// Envelope threshold crossings.
  budgetAlerts(
    'budget_alerts',
    'Budget alerts',
    'Envelopes nearing or exceeding their budget',
  ),

  /// Salary and other detected deposits.
  income('income', 'Income', 'Salary and other deposits'),

  /// Imported transactions waiting to be categorised.
  review('review', 'Needs review', 'Imported transactions to categorize'),

  /// Weekly and month-start recaps.
  summaries('summaries', 'Summaries', 'Weekly and monthly recaps');

  const NotificationChannelId(this.id, this.title, this.description);

  /// Android channel id. Persisted by the OS once the channel is created, so
  /// these strings must never change: a renamed id creates a *second* channel
  /// and silently abandons whatever the user configured on the first.
  final String id;

  /// Channel name shown in Android's notification settings.
  final String title;

  /// Channel description shown in Android's notification settings.
  final String description;
}

/// One alert to deliver.
///
/// A value type, equal by field: tests downstream assert on whole alerts
/// (`expect(fake.shown.single, someExpectedNotification)`), and without
/// [Equatable] that comparison would fall back to identity and pass only for
/// the same `const` instance. Matches the 12 value objects in `lib/domain`,
/// which all extend [Equatable] too.
class AppNotification extends Equatable {
  /// Creates an alert.
  ///
  /// Pick [id] from the constants and helpers in this file rather than an
  /// ad-hoc integer — see the "Notification ids" notes below.
  const AppNotification({
    required this.id,
    required this.channel,
    required this.title,
    required this.body,
    this.deepLink,
  });

  /// Platform notification id.
  ///
  /// Android *replaces* an already-posted notification that carries the same
  /// id, and [NotificationService.cancel] addresses a notification by this
  /// value alone, so ids must be stable across app runs.
  final int id;

  /// Channel this alert is posted on.
  final NotificationChannelId channel;

  /// Notification title.
  final String title;

  /// Notification body.
  ///
  /// Whether this may name amounts or merchants is a *caller* decision (the
  /// `genericNotifications` privacy preference). The delivery layer shows
  /// whatever it is handed.
  final String body;

  /// Route to open when tapped, e.g. `/transactions/review`.
  final String? deepLink;

  @override
  List<Object?> get props => <Object?>[id, channel, title, body, deepLink];

  /// Prints the fields rather than just the type name, so a failed
  /// `expect(actual, expected)` in a downstream test says *which* field differs.
  @override
  bool get stringify => true;
}

// ---------------------------------------------------------------------------
// Notification ids
// ---------------------------------------------------------------------------
//
// Two disjoint ranges, so a derived id can never land on a reserved one:
//
//   [reservedNotificationIdMin, reservedNotificationIdMax]  fixed, hand-picked
//   [derivedNotificationIdMin,  derivedNotificationIdMax]   hashed from a key
//
// Reserved ids are for the singleton alerts — there is only ever one weekly
// summary, one month-start summary, one "N transactions need review" aggregate
// pending at a time, and reusing the id is the *point*: a fresh scan should
// replace the stale count rather than stack a second banner on top of it.
//
// Derived ids are for per-entity alerts, where each entity needs its own slot
// so that warning about Groceries does not overwrite the warning about Fuel.

/// Lowest id in the block reserved for fixed, hand-assigned ids.
const int reservedNotificationIdMin = 1000;

/// Highest id in the block reserved for fixed, hand-assigned ids.
const int reservedNotificationIdMax = 1999;

/// Id of the repeating weekly summary.
const int weeklySummaryNotificationId = 1001;

/// Id of the repeating month-start summary.
const int monthStartSummaryNotificationId = 1002;

/// Id of the single aggregate "transactions need review" alert.
///
/// Reused on purpose: showing one alert per imported transaction would bury
/// the notification shade after a bulk SMS import, so ingestion posts one
/// alert carrying the count and a later scan replaces it.
const int needsReviewNotificationId = 1003;

/// Id of the "salary detected — tap to fund your envelopes" alert.
///
/// Also reused: a second detection replaces an un-actioned first one. Callers
/// that genuinely want one alert per deposit should derive an id from the
/// transaction id with [notificationIdForKey] instead.
const int salaryDetectedNotificationId = 1004;

/// Lowest id [notificationIdForKey] can return.
const int derivedNotificationIdMin = 100000;

/// Number of distinct slots [notificationIdForKey] hashes into.
const int derivedNotificationIdSpan = 900000;

/// Highest id [notificationIdForKey] can return.
const int derivedNotificationIdMax =
    derivedNotificationIdMin + derivedNotificationIdSpan - 1;

/// Maps an arbitrary string key onto a stable notification id.
///
/// `String.hashCode` is *not* usable here. Dart only promises that equal
/// strings hash equally within a single program run; the value is an
/// implementation detail that differs between the VM and the JS/Wasm
/// compilers and is free to change between SDK releases. That is fatal for
/// this use: a scheduled notification's id is persisted by the Android alarm
/// manager, so an id that shifts after an SDK upgrade would leave
/// [NotificationService.cancel] unable to dismiss the notification it created
/// and would let a duplicate alert appear alongside the old one.
///
/// So the hash is written out explicitly — 32-bit FNV-1a over the UTF-8 bytes
/// of the key — which is fully specified by this function and therefore
/// identical on every platform, in every SDK version, forever.
///
/// Collisions are harmless by design: two keys sharing a slot means one alert
/// replaces the other, never a crash or a lost cancel. With 900,000 slots and
/// the handful of envelopes a real budget holds, that is vanishingly rare.
int notificationIdForKey(String key) =>
    derivedNotificationIdMin + (_fnv1a32(key) % derivedNotificationIdSpan);

/// Stable notification id for an envelope's budget alert.
///
/// Takes the raw `EnvelopeId.value` string rather than the value object so
/// this file stays free of domain imports. The `envelope:` prefix keeps the
/// envelope key space separate from any other entity hashed through
/// [notificationIdForKey].
int notificationIdForEnvelope(String envelopeId) =>
    notificationIdForKey('envelope:$envelopeId');

/// 32-bit FNV-1a hash of [value]'s UTF-8 bytes.
///
/// The multiply is split into 16-bit halves so the intermediate product stays
/// under 2^53 and the result is identical under a JS number as it is under a
/// native 64-bit int. A plain `hash * prime` would overflow a double and start
/// returning different values on web.
int _fnv1a32(String value) {
  const int prime = 0x01000193;
  int hash = 0x811c9dc5;
  for (final int byte in utf8.encode(value)) {
    hash ^= byte;
    final int low = (hash & 0xFFFF) * prime;
    final int high = ((hash >> 16) * prime) & 0xFFFF;
    hash = ((high << 16) + low) & 0xFFFFFFFF;
  }
  return hash;
}
