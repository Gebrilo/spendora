import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spendora_sms/spendora_sms.dart';

/// Guards the wiring that makes `com.spendora/sms` exist on *every* engine.
///
/// ## Why these assertions are about files and not behaviour
///
/// The bug this replaced was invisible to every runtime test in the suite, and
/// would be again. A method channel that is missing from the background
/// isolate answers `MissingPluginException`; `SmsPermissionService` maps that
/// to `unknown`, `SmsInboxReader.isEnabled` reads `unknown` as "not granted",
/// and the sweep returns success having ingested nothing — which is exactly
/// what a correct sweep does for a user who never granted READ_SMS. No mock,
/// no fake channel and no `TestDefaultBinaryMessenger` can tell those apart,
/// because in a Dart test *no* engine has the channel and both paths are
/// simulated identically.
///
/// What can be checked from Dart is the configuration that decides which
/// engines get the handler, and each check below stands in for a regression
/// that would otherwise ship silently:
///
/// * the path dependency, because **nothing imports the plugin's Dart library**
///   — it is the pubspec entry alone that puts the handler into
///   `GeneratedPluginRegistrant`, so a tidy-up of "unused" dependencies would
///   restore the original bug in full;
/// * the plugin declaration, because a package without it is a plain Dart
///   package and registers nothing;
/// * the channel name in the Kotlin, because the Dart callers hardcode it and
///   a rename is a silent disconnection, not a compile error;
/// * `MainActivity`, because re-adding the handler there would register the
///   channel twice on the activity engine, and the second registration wins.
///
/// Whether the handler actually answers in WorkManager's isolate is provable
/// only on a device; `scan_task.dart` logs it on every sweep for that reason.
void main() {
  String read(String path) => File(path).readAsStringSync();

  group('SMS channel registration', () {
    test('the app depends on the plugin package by path', () {
      final String pubspec = read('pubspec.yaml');

      // Matched together rather than as two loose strings, so that a
      // `spendora_sms` left behind with its `path:` deleted still fails.
      final bool declaresPathDependency = RegExp(
        r'^\s*spendora_sms:\s*\n\s*path:\s*packages/spendora_sms\s*$',
        multiLine: true,
      ).hasMatch(pubspec);

      expect(
        declaresPathDependency,
        isTrue,
        reason: 'Nothing imports package:spendora_sms, so this entry is the '
            'only thing registering the SMS handler on WorkManager\'s engine.',
      );
    });

    test('the package declares itself an Android plugin', () {
      final String pubspec = read('packages/spendora_sms/pubspec.yaml');

      expect(pubspec.contains('pluginClass: SpendoraSmsPlugin'), isTrue);
      expect(pubspec.contains('package: com.spendora.spendora_sms'), isTrue);
    });

    test('the plugin serves the channel name the Dart callers hardcode', () {
      final String kotlin = read(
        'packages/spendora_sms/android/src/main/kotlin/com/spendora/'
        'spendora_sms/SpendoraSmsPlugin.kt',
      );

      expect(
        kotlin.contains('const val CHANNEL = "$smsChannelName"'),
        isTrue,
        reason: 'The Kotlin channel name must match $smsChannelName exactly; '
            'a mismatch disconnects the app from the handler with no error.',
      );
      expect(
        kotlin.contains('MethodChannel(binding.binaryMessenger, CHANNEL)'),
        isTrue,
        reason: 'onAttachedToEngine is what runs on every engine. A channel '
            'created anywhere else is back to being activity-only.',
      );
    });

    test('both Dart callers address that same channel', () {
      const String reader =
          'lib/application/services/message_ingestion/sms_inbox_reader.dart';
      const String permissions =
          'lib/application/services/message_ingestion/'
          'sms_permission_service.dart';

      for (final String path in <String>[reader, permissions]) {
        expect(
          read(path).contains("MethodChannel('$smsChannelName')"),
          isTrue,
          reason: '$path must talk to $smsChannelName.',
        );
      }
    });

    test('MainActivity no longer registers the SMS channel', () {
      final String mainActivity = read(
        'android/app/src/main/kotlin/com/spendora/spendora/MainActivity.kt',
      );

      expect(
        mainActivity.contains(smsChannelName),
        isFalse,
        reason: 'configureFlutterEngine runs for the activity engine only. '
            'Registering the SMS channel here as well would shadow the '
            "plugin's handler in the foreground and still leave the "
            'background isolate with nothing.',
      );
    });

    test('MainActivity keeps the two channels that need an activity', () {
      final String mainActivity = read(
        'android/app/src/main/kotlin/com/spendora/spendora/MainActivity.kt',
      );

      // The share channel replays the intent that started this activity and
      // the security channel flags this window; neither has meaning off one.
      expect(mainActivity.contains('com.spendora/share'), isTrue);
      expect(mainActivity.contains('com.spendora/security'), isTrue);
    });
  });
}
