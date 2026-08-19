import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/services/background/foreground_marker.dart';

/// The signal the hourly sweep bails on.
///
/// Both directions of the rule matter and only one of them is obvious: a marker
/// that cannot be read has to mean "sweep anyway", because this file exists to
/// *suppress* work and an unreadable marker would otherwise disable background
/// ingestion permanently with nothing logged.
void main() {
  final DateTime now = DateTime(2026, 8, 19, 14, 30);

  String stamp(Duration ago) =>
      '${now.subtract(ago).millisecondsSinceEpoch}';

  group('isForegroundMarkerRecent', () {
    test('a marker written seconds ago means the app is in front', () {
      expect(
        isForegroundMarkerRecent(
          contents: stamp(const Duration(seconds: 5)),
          now: now,
        ),
        isTrue,
      );
    });

    test('a marker three heartbeats old is still inside the window', () {
      // The heartbeat interval is chosen so that two missed writes do not make
      // a foregrounded app look absent.
      expect(
        isForegroundMarkerRecent(
          contents: stamp(foregroundHeartbeatInterval * 2),
          now: now,
        ),
        isTrue,
      );
    });

    test('a marker older than the window means the app is gone', () {
      expect(
        isForegroundMarkerRecent(
          contents: stamp(foregroundRecencyWindow + const Duration(seconds: 1)),
          now: now,
        ),
        isFalse,
      );
    });

    test('exactly at the window boundary the app counts as gone', () {
      expect(
        isForegroundMarkerRecent(
          contents: stamp(foregroundRecencyWindow),
          now: now,
        ),
        isFalse,
      );
    });

    test('a timestamp in the future counts as recent', () {
      // A clock that moved backwards, or a half-written file. The app may well
      // be in front, and the value ages out on its own.
      expect(
        isForegroundMarkerRecent(
          contents: '${now.add(const Duration(hours: 2)).millisecondsSinceEpoch}',
          now: now,
        ),
        isTrue,
      );
    });

    test('surrounding whitespace is tolerated', () {
      expect(
        isForegroundMarkerRecent(
          contents: '  ${stamp(const Duration(seconds: 1))}\n',
          now: now,
        ),
        isTrue,
      );
    });

    test('an absent, empty or unparseable marker means sweep anyway', () {
      for (final String? contents in <String?>[null, '', '   ', 'yesterday']) {
        expect(
          isForegroundMarkerRecent(contents: contents, now: now),
          isFalse,
          reason: 'contents: $contents',
        );
      }
    });
  });

  group('ForegroundMarker', () {
    late Directory directory;
    late DateTime clock;

    ForegroundMarker marker() => ForegroundMarker(
          directory: () async => directory,
          now: () => clock,
        );

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('spendora-marker-');
      clock = now;
    });

    tearDown(() async {
      if (directory.existsSync()) {
        await directory.delete(recursive: true);
      }
    });

    test('a marker that was never written is not recent', () async {
      expect(await marker().isRecent(), isFalse);
    });

    test('touch then check reports the app as in front', () async {
      final ForegroundMarker target = marker();
      await target.touch();

      expect(await target.isRecent(), isTrue);
      expect(
        File('${directory.path}${Platform.pathSeparator}'
            '$foregroundMarkerFileName').existsSync(),
        isTrue,
      );
    });

    test('a marker stops being recent once the window passes', () async {
      final ForegroundMarker target = marker();
      await target.touch();

      clock = now.add(foregroundRecencyWindow + const Duration(seconds: 1));

      expect(await target.isRecent(), isFalse);
    });

    test('touching again refreshes an expired marker', () async {
      final ForegroundMarker target = marker();
      await target.touch();

      clock = now.add(const Duration(hours: 3));
      expect(await target.isRecent(), isFalse);

      await target.touch();
      expect(await target.isRecent(), isTrue);
    });

    test('a directory that cannot be resolved is not fatal', () async {
      final ForegroundMarker target = ForegroundMarker(
        directory: () async => throw const FileSystemException('no documents'),
        now: () => clock,
      );

      // Neither call may throw: the UI writes the marker and must not care,
      // and the sweep reads it and has to fall through to sweeping.
      await target.touch();
      expect(await target.isRecent(), isFalse);
    });
  });
}
