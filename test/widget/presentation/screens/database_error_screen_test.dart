import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/presentation/screens/error/database_error_screen.dart';

import '../../../test_utils/test_helpers.dart';

void main() {
  /// The screen is shown when the database cannot be opened, so the reset
  /// action is injected: no test may call the real `destroyDatabase()`.
  Widget subject({
    required Future<void> Function() onReset,
  }) {
    return wrapWithMaterial(DatabaseErrorScreen(onReset: onReset));
  }

  Future<void> noopReset() async {}

  group('DatabaseErrorScreen', () {
    testWidgets('explains the problem in plain language', (tester) async {
      await tester.pumpWidget(subject(onReset: noopReset));

      expect(find.text("Spendora can't open your data"), findsOneWidget);
      expect(
        find.textContaining('the key that unlocks it is no longer available'),
        findsOneWidget,
      );
      expect(find.textContaining('cannot be recovered'), findsOneWidget);
    });

    testWidgets('shows no stack trace or exception name', (tester) async {
      await tester.pumpWidget(subject(onReset: noopReset));

      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('DatabaseKeyUnavailable'), findsNothing);
      expect(find.textContaining('#0'), findsNothing);
    });

    testWidgets('offers reset as the only action', (tester) async {
      await tester.pumpWidget(subject(onReset: noopReset));

      expect(find.text('Reset app data'), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget);
    });

    testWidgets('asks for confirmation before resetting', (tester) async {
      var resets = 0;
      await tester.pumpWidget(subject(onReset: () async => resets++));

      await tester.tap(find.text('Reset app data'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Reset app data?'), findsOneWidget);
      expect(
        find.textContaining('permanently lost'),
        findsOneWidget,
      );
      expect(resets, 0, reason: 'nothing is destroyed before confirming');
    });

    testWidgets('cancelling the dialog leaves the data alone', (tester) async {
      var resets = 0;
      await tester.pumpWidget(subject(onReset: () async => resets++));

      await tester.tap(find.text('Reset app data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(resets, 0);
      expect(find.text('Reset app data'), findsOneWidget);
    });

    testWidgets('confirming resets and asks the user to reopen the app',
        (tester) async {
      var resets = 0;
      await tester.pumpWidget(subject(onReset: () async => resets++));

      await tester.tap(find.text('Reset app data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();

      expect(resets, 1);
      expect(find.text('Spendora has been reset'), findsOneWidget);
      expect(
        find.textContaining('close Spendora and open it again'),
        findsOneWidget,
      );
      expect(
        find.text('Reset app data'),
        findsNothing,
        reason: 'there is nothing left to reset',
      );
    });

    testWidgets('reports a failed reset and keeps the button usable',
        (tester) async {
      var attempts = 0;
      await tester.pumpWidget(subject(onReset: () async {
        attempts++;
        throw Exception('secure storage unavailable');
      }));

      await tester.tap(find.text('Reset app data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();

      expect(attempts, 1);
      expect(find.textContaining('did not finish'), findsOneWidget);
      expect(find.text('Reset app data'), findsOneWidget);
    });
  });
}
