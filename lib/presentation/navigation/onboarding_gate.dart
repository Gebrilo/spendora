import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Synchronous, listenable mirror of `UserPreferences.onboardingCompleted`.
///
/// The router has to decide whether to gate the app on *every* navigation, and
/// it has to decide synchronously: an async redirect renders the Home screen
/// for a frame before bouncing to onboarding. Reading a `FutureProvider` inside
/// `redirect` cannot give that guarantee, so the flag is mirrored here as a
/// plain [ValueNotifier] that `main()` seeds from preferences loaded before
/// `runApp`, and that doubles as go_router's `refreshListenable`.
class OnboardingGate extends ValueNotifier<bool> {
  OnboardingGate({required bool completed}) : super(completed);

  /// Whether onboarding has been finished and the app should not be gated.
  bool get isCompleted => value;

  /// Opens the gate. Call after `completeOnboarding()` has been persisted so a
  /// restart agrees with what the router now believes.
  void markCompleted() => value = true;
}

/// The gate consulted by the router's redirect.
///
/// Defaults to *completed* so that any scope which has not loaded preferences
/// — widget tests, in particular — is not bounced into onboarding. `main()`
/// overrides this with the real value before `runApp`.
final onboardingGateProvider = Provider<OnboardingGate>((ref) {
  final gate = OnboardingGate(completed: true);
  ref.onDispose(gate.dispose);
  return gate;
});

/// Builds the override `main()` installs once preferences are known.
Override onboardingGateOverride({required bool completed}) {
  return onboardingGateProvider.overrideWith((ref) {
    final gate = OnboardingGate(completed: completed);
    ref.onDispose(gate.dispose);
    return gate;
  });
}
