# spendora_sms

Spendora's `READ_SMS` platform channel (`com.spendora/sms`), packaged as a
Flutter plugin. Not published; consumed by the app as a path dependency.

## Why it is a package and not part of the app

`MainActivity.configureFlutterEngine` registers channels on the activity's
FlutterEngine and on no other. Spendora's hourly SMS sweep runs in WorkManager's
own headless engine, which is populated only by `GeneratedPluginRegistrant` — so
this channel did not exist there. `checkPermission` threw
`MissingPluginException`, and every layer above it turned that into silence:
`unknown` status, "not granted", no scan, success reported to WorkManager. The
sweep ran on time and ingested nothing, indistinguishably from a user who never
granted the permission.

A plugin's `onAttachedToEngine` runs via the registrant on *every* engine, so
the channel now answers in the background isolate as well as the foreground.
(`DartPluginRegistrant.ensureInitialized()` does not fix this — it registers the
Dart halves of federated plugins, not app-local channels.)

## Contents

`SpendoraSmsPlugin` implements `FlutterPlugin` for the four `Context`-only
methods — `checkPermission`, `readMessages`, `countMessages`, `openAppSettings` —
and `ActivityAware` for the two that need an `Activity`: `requestPermission` and
`shouldShowRationale`. With no activity attached those two return a `NO_ACTIVITY`
platform error, which the app's `SmsPermissionService` already maps to `denied`
and `false` respectively.

Android only. iOS gives apps no access to the SMS inbox, and the Dart callers
gate on `Platform.isAndroid` already.

## Wire protocol

Frozen, and shared with `SmsPermissionService` and `SmsInboxReader`, which name
the channel and its methods themselves and were untouched by the move. See the
class dartdoc in `SpendoraSmsPlugin.kt`.
