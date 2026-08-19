/// The "is the user looking at Spendora right now?" signal.
///
/// The hourly background sweep opens its own SQLCipher connection and can post
/// notifications, neither of which is welcome while the user is in the app: the
/// Home banner and the review inbox already show the same information live, and
/// two connections writing at once is the one failure mode the sweep cannot
/// recover from usefully. So the UI leaves a timestamp behind and the sweep
/// bails when it is fresh.
///
/// ## Why a file, and not a preference column or `SharedPreferences`
///
/// The check has to happen **before** the encrypted database is opened —
/// bailing out is precisely how the sweep avoids a second connection — so it
/// cannot live in `user_preferences`. A column would also need a migration for
/// a value that is worthless the moment the process dies.
///
/// `shared_preferences` is not a dependency of this project. Adding a plugin
/// for one integer means another plugin that has to work inside the WorkManager
/// isolate, for no gain over a 13-byte file. `flutter_secure_storage` is
/// Android-Keystore backed and far too expensive to touch every 20 seconds, and
/// there is nothing to protect here: the file holds a count of milliseconds and
/// no personal data. `path_provider` is already used by `DatabaseProvider` and
/// already works in the background isolate, and the file lands in the same
/// app-private directory as `spendora.db`, which `allowBackup=false` keeps off
/// backups.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

/// How recent the marker has to be for the sweep to consider the app in front.
///
/// Paired with [foregroundHeartbeatInterval]: three heartbeats fit inside this
/// window, so a single missed write — a busy frame, a slow disk — does not make
/// a foregrounded app look absent.
const Duration foregroundRecencyWindow = Duration(minutes: 1);

/// How often the UI refreshes the marker while it is in front of the user.
///
/// Short enough that three writes fit in [foregroundRecencyWindow], long enough
/// that the cost is a 13-byte write three times a minute. Refreshing (rather
/// than writing once on resume) is what makes the marker survive a long session
/// *and* age out after a crash: a force-stopped app leaves a timestamp that
/// stops being fresh a minute later, whereas a "the app is in the foreground"
/// flag would have to be cleared by the very process that just died.
const Duration foregroundHeartbeatInterval = Duration(seconds: 20);

/// Name of the marker file, in the same directory as `spendora.db`.
const String foregroundMarkerFileName = 'last_foreground_at';

/// Reads and writes the foreground marker.
///
/// [directory] and [now] are injectable so the whole class can be tested
/// against a temporary directory and a fixed clock.
class ForegroundMarker {
  /// Creates a marker reader/writer.
  ForegroundMarker({
    Future<Directory> Function()? directory,
    DateTime Function()? now,
  })  : _directory = directory ?? getApplicationDocumentsDirectory,
        _now = now ?? DateTime.now;

  final Future<Directory> Function() _directory;
  final DateTime Function() _now;

  /// Records that the app is in front of the user, now.
  ///
  /// Never throws. A marker that could not be written only costs a background
  /// sweep that did not need to run; failing the caller — the UI — over it
  /// would be out of all proportion.
  Future<void> touch() async {
    try {
      final File file = await _file();
      await file.writeAsString('${_now().millisecondsSinceEpoch}');
    } catch (error) {
      debugPrint('Spendora: could not write the foreground marker: $error');
    }
  }

  /// Whether the app was in front of the user within [window].
  ///
  /// Returns false when the marker is missing, unreadable or unparseable. That
  /// direction is deliberate: this method exists to *suppress* work, so an
  /// unknown answer has to mean "go ahead and sweep". Skipping on a read error
  /// would silently disable background ingestion on any device where the file
  /// went missing, and nothing would ever report it.
  Future<bool> isRecent({Duration window = foregroundRecencyWindow}) async {
    try {
      final File file = await _file();
      if (!await file.exists()) return false;
      return isForegroundMarkerRecent(
        contents: await file.readAsString(),
        now: _now(),
        window: window,
      );
    } catch (error) {
      debugPrint('Spendora: could not read the foreground marker: $error');
      return false;
    }
  }

  Future<File> _file() async {
    final Directory directory = await _directory();
    return File('${directory.path}${Platform.pathSeparator}'
        '$foregroundMarkerFileName');
  }
}

/// Whether marker [contents] name a moment inside [window] before [now].
///
/// Pulled out of [ForegroundMarker.isRecent] so the decision is testable
/// without a file system, and public so the sweep's own tests can state the
/// rule they rely on.
///
/// A timestamp in the *future* counts as recent. The only ways to get one are a
/// clock that moved backwards or a partially written file, and in both cases
/// the app may well be in front of the user; the value ages out within
/// [window] of the clock catching up, so the worst case is one skipped sweep.
bool isForegroundMarkerRecent({
  required String? contents,
  required DateTime now,
  Duration window = foregroundRecencyWindow,
}) {
  final int? millis = int.tryParse(contents?.trim() ?? '');
  if (millis == null) return false;

  final DateTime marked = DateTime.fromMillisecondsSinceEpoch(millis);
  return now.difference(marked) < window;
}

/// Starts refreshing the marker every [interval] while the app is in front.
///
/// Called once from `main()`. Returns the timer so a test — or a future
/// teardown path — can cancel it; nothing in the app cancels it, because the
/// process dying is what ends the foreground session.
///
/// The lifecycle state is consulted on each tick rather than subscribing to
/// [WidgetsBindingObserver]: one branch instead of an observer registration
/// plus its removal, and it cannot get stuck holding "resumed" through a
/// missed callback. A null state means the binding has not published one yet,
/// which is only true during startup — when the app is, by definition, being
/// opened.
Timer startForegroundHeartbeat({
  ForegroundMarker? marker,
  Duration interval = foregroundHeartbeatInterval,
}) {
  final ForegroundMarker target = marker ?? ForegroundMarker();

  // The first beat is now, not one interval from now: a sweep that fires in
  // the seconds after launch has to see the app as present.
  target.touch();

  return Timer.periodic(interval, (Timer timer) {
    if (!_isInForeground) return;
    target.touch();
  });
}

/// Whether the app is currently the thing on screen.
///
/// `inactive` counts as in front — it is what a transient system overlay or a
/// half-finished app switch looks like, and the user is still in Spendora.
bool get _isInForeground {
  final AppLifecycleState? state =
      SchedulerBinding.instance.lifecycleState;
  return state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;
}
