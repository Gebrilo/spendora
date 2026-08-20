/// Spendora's READ_SMS platform channel, packaged so it exists on every engine.
///
/// ## This library is intentionally almost empty
///
/// The package earns its keep on the Android side. Everything that matters is
/// in `SpendoraSmsPlugin`, and what puts it to work is not an import from here
/// but the path dependency in the app's `pubspec.yaml`: that is what makes the
/// Flutter tool list the plugin in `GeneratedPluginRegistrant`, and the
/// registrant is what runs `onAttachedToEngine` on **every** FlutterEngine the
/// process creates — the activity's and WorkManager's alike.
///
/// That distinction is the entire reason the package exists. The handler used
/// to be registered by hand in `MainActivity.configureFlutterEngine`, a hook
/// that fires for the activity's engine only, so the hourly background sweep
/// ran in an engine where `com.spendora/sms` was not a channel at all. Every
/// layer above it turned the resulting `MissingPluginException` into a shrug —
/// `unknown` status, "not granted", no scan, `true` returned to WorkManager —
/// and the sweep looked healthy while ingesting nothing for the life of the
/// install.
///
/// ## Calling it
///
/// The app talks to the channel through `SmsPermissionService` and
/// `SmsInboxReader` in `lib/application/services/message_ingestion/`, which
/// name the channel themselves. Those were left untouched by the move, so this
/// library exposes only [smsChannelName] — for anything that wants to reach the
/// channel without going through them, such as the reachability probe in
/// `scan_task.dart`.
library;

/// Name of the method channel `SpendoraSmsPlugin` serves.
///
/// Frozen: it is hardcoded in `SmsPermissionService`, `SmsInboxReader` and the
/// background probe, and a rename would silently return the app to the very
/// failure this package was created to end.
const String smsChannelName = 'com.spendora/sms';
