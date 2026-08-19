import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/presentation/navigation/app_router.dart';
import 'package:spendora/presentation/navigation/onboarding_gate.dart';

void main() {
  group('resolveOnboardingRedirect while onboarding is incomplete', () {
    String? redirect(String location) => resolveOnboardingRedirect(
          onboardingCompleted: false,
          location: location,
        );

    test('sends the home route to onboarding', () {
      expect(redirect(AppRoutes.home), AppRoutes.onboarding);
    });

    test('sends every shell tab to onboarding', () {
      for (final location in [
        AppRoutes.transactions,
        AppRoutes.envelopes,
        AppRoutes.insights,
        AppRoutes.settings,
      ]) {
        expect(redirect(location), AppRoutes.onboarding, reason: location);
      }
    });

    test('sends full-screen routes to onboarding', () {
      expect(redirect(AppRoutes.addTransaction), AppRoutes.onboarding);
      expect(redirect(AppRoutes.reviewInbox), AppRoutes.onboarding);
      expect(redirect(AppRoutes.importMessages), AppRoutes.onboarding);
      expect(redirect('/envelopes/abc-123'), AppRoutes.onboarding);
    });

    test('leaves onboarding itself alone, so the redirect cannot loop', () {
      expect(redirect(AppRoutes.onboarding), isNull);
    });
  });

  group('resolveOnboardingRedirect once onboarding is complete', () {
    String? redirect(String location) => resolveOnboardingRedirect(
          onboardingCompleted: true,
          location: location,
        );

    test('lets every app route through untouched', () {
      for (final location in [
        AppRoutes.home,
        AppRoutes.transactions,
        AppRoutes.envelopes,
        AppRoutes.insights,
        AppRoutes.settings,
        AppRoutes.addTransaction,
        AppRoutes.reviewInbox,
        AppRoutes.importMessages,
        '/envelopes/abc-123',
      ]) {
        expect(redirect(location), isNull, reason: location);
      }
    });

    test('bounces a return to onboarding back home', () {
      expect(redirect(AppRoutes.onboarding), AppRoutes.home);
    });
  });

  group('OnboardingGate', () {
    test('reports the value it was seeded with', () {
      expect(OnboardingGate(completed: false).isCompleted, isFalse);
      expect(OnboardingGate(completed: true).isCompleted, isTrue);
    });

    test('notifies listeners when onboarding completes', () {
      final gate = OnboardingGate(completed: false);
      var notifications = 0;
      gate.addListener(() => notifications++);

      gate.markCompleted();

      expect(gate.isCompleted, isTrue);
      expect(notifications, 1);
    });

    test('does not notify again when already completed', () {
      final gate = OnboardingGate(completed: true);
      var notifications = 0;
      gate.addListener(() => notifications++);

      gate.markCompleted();

      expect(notifications, 0);
    });
  });
}
