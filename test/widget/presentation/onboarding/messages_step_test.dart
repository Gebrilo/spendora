import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/message_ingestion_providers.dart';
import 'package:spendora/application/services/message_ingestion/sms_permission_service.dart';
import 'package:spendora/presentation/screens/onboarding/steps/messages_step.dart';

/// Answers a scripted status instead of talking to the platform channel.
class _FakeSmsPermissionService implements SmsPermissionService {
  /// What [checkPermission] answers, and what the last request left behind.
  SmsPermissionStatus current = SmsPermissionStatus.denied;

  /// What [requestPermission] resolves to.
  SmsPermissionStatus afterRequest = SmsPermissionStatus.granted;

  int requests = 0;

  @override
  bool get isSupported => true;

  @override
  Future<SmsPermissionStatus> checkPermission() async => current;

  @override
  Future<SmsPermissionStatus> requestPermission() async {
    requests++;
    return current = afterRequest;
  }

  @override
  Future<bool> openAppSettings() async => true;

  @override
  Future<bool> shouldShowRationale() async => false;
}

void main() {
  late _FakeSmsPermissionService permissions;
  late int advanced;

  setUp(() {
    permissions = _FakeSmsPermissionService();
    advanced = 0;
  });

  Widget subject({required bool isIos}) {
    return ProviderScope(
      overrides: [
        isIosProvider.overrideWithValue(isIos),
        smsPermissionServiceProvider.overrideWithValue(permissions),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: MessagesStep(onContinue: () => advanced++),
        ),
      ),
    );
  }

  group('MessagesStep on Android', () {
    testWidgets('explains on-device parsing and offers the grant',
        (tester) async {
      await tester.pumpWidget(subject(isIos: false));
      await tester.pumpAndSettle();

      expect(find.text('Grant SMS access'), findsOneWidget);
      expect(find.textContaining('on this device'), findsWidgets);
    });

    testWidgets('granting asks the service and advances', (tester) async {
      await tester.pumpWidget(subject(isIos: false));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Grant SMS access'));
      await tester.pumpAndSettle();

      expect(permissions.requests, 1);
      expect(advanced, 1);
    });

    testWidgets('skipping advances without asking', (tester) async {
      await tester.pumpWidget(subject(isIos: false));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Skip for now'));
      await tester.pumpAndSettle();

      expect(permissions.requests, 0);
      expect(advanced, 1);
    });

    testWidgets('an already-granted permission is not asked for again',
        (tester) async {
      permissions.current = SmsPermissionStatus.granted;
      await tester.pumpWidget(subject(isIos: false));
      await tester.pumpAndSettle();

      expect(find.text('Grant SMS access'), findsNothing);
      expect(find.textContaining('already'), findsOneWidget);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(permissions.requests, 0);
      expect(advanced, 1);
    });

    testWidgets('a permanent denial says so instead of asking again',
        (tester) async {
      permissions.current = SmsPermissionStatus.permanentlyDenied;
      await tester.pumpWidget(subject(isIos: false));
      await tester.pumpAndSettle();

      // Asking again is a no-op the OS never surfaces, so offering the button
      // would be a dead end.
      expect(find.text('Grant SMS access'), findsNothing);
      expect(find.textContaining('Settings'), findsOneWidget);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(advanced, 1);
    });
  });

  group('MessagesStep on iOS', () {
    testWidgets('explains the share extension and offers no grant',
        (tester) async {
      await tester.pumpWidget(subject(isIos: true));
      await tester.pumpAndSettle();

      // iOS has no SMS access at all, so a grant button could only fail.
      expect(find.text('Grant SMS access'), findsNothing);
      expect(find.text('Skip for now'), findsNothing);
      expect(find.textContaining('Share'), findsWidgets);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(permissions.requests, 0);
      expect(advanced, 1);
    });

    testWidgets('does not even check the permission', (tester) async {
      permissions.current = SmsPermissionStatus.denied;
      await tester.pumpWidget(subject(isIos: true));
      await tester.pumpAndSettle();

      expect(find.textContaining('Grant'), findsNothing);
    });
  });
}
