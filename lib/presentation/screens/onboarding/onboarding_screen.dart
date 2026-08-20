import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/preferences_providers.dart';
import '../../../core/theme/spacing.dart';
import '../../navigation/app_router.dart';
import '../../navigation/onboarding_gate.dart';
import 'steps/alerts_step.dart';
import 'steps/bank_step.dart';
import 'steps/envelopes_step.dart';
import 'steps/messages_step.dart';
import 'steps/welcome_step.dart';

/// How every onboarding step is built.
///
/// [onContinue] advances to the next step, or finishes onboarding when it is
/// called from the last one. Steps render their own primary button rather than
/// sharing one owned by the container, so a step that collects required input
/// can keep its button disabled until it is satisfied.
typedef OnboardingStepBuilder = Widget Function(
  BuildContext context,
  VoidCallback onContinue,
);

/// First-run flow shown until `UserPreferences.onboardingCompleted` is true.
///
/// This is the container only: it owns the page sequence, the progress
/// indicator, back navigation, and the single place where completion is
/// persisted. Each step saves its own data before calling `onContinue`; the
/// container saves nothing but the completion latch. A step is added by
/// appending its builder to [_steps] and nothing else here changes.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();

  int _index = 0;
  bool _completing = false;

  /// The steps, in order.
  late final List<OnboardingStepBuilder> _steps = [
    (context, onContinue) => WelcomeStep(onContinue: onContinue),
    // Accounts before envelopes: an envelope is a plan for money that has to
    // already exist somewhere, so the amounts on the envelopes step read as a
    // division of a real balance rather than a number pulled out of the air.
    (context, onContinue) => BankStep(onContinue: onContinue),
    (context, onContinue) => EnvelopesStep(onContinue: onContinue),
    (context, onContinue) => MessagesStep(onContinue: onContinue),
    (context, onContinue) => AlertsStep(onContinue: onContinue),
  ];

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  /// Drops focus before the page changes.
  ///
  /// The amount fields on the envelopes step raise a numeric keyboard, and
  /// without this it stays up over the messages step, which has no field for it
  /// to belong to. It lives here rather than in the steps because the container
  /// owns the `PageView`: one call covers every step, including the next one
  /// somebody adds.
  void _dismissKeyboard() => FocusScope.of(context).unfocus();

  void _advance() {
    _dismissKeyboard();

    if (_index >= _steps.length - 1) {
      _complete();
      return;
    }

    final next = _index + 1;
    setState(() => _index = next);
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  void _back() {
    if (_index == 0) return;
    _dismissKeyboard();

    final previous = _index - 1;
    setState(() => _index = previous);
    _pageController.animateToPage(
      previous,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  Future<void> _complete() async {
    if (_completing) return;
    setState(() => _completing = true);

    try {
      // Persist first, then open the gate: if the write fails the user stays in
      // onboarding rather than reaching a Home screen that a restart undoes.
      await ref.read(preferencesActionsProvider).completeOnboarding();
      ref.read(onboardingGateProvider).markCompleted();
      if (!mounted) return;
      context.go(AppRoutes.home);
    } catch (_) {
      if (!mounted) return;
      setState(() => _completing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save your setup. Please try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _OnboardingHeader(
              stepCount: _steps.length,
              currentStep: _index,
              onBack: _index == 0 ? null : _back,
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                // Steps advance only through their own button so a
                // half-completed step cannot be swiped past.
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final step in _steps) step(context, _advance),
                ],
              ),
            ),
            if (_completing)
              const Padding(
                padding: EdgeInsets.only(bottom: Spacing.lg),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
    );
  }
}

/// Back affordance plus a dot per step.
class _OnboardingHeader extends StatelessWidget {
  const _OnboardingHeader({
    required this.stepCount,
    required this.currentStep,
    this.onBack,
  });

  final int stepCount;
  final int currentStep;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Spacing.sm,
        vertical: Spacing.sm,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 48,
            child: onBack == null
                ? null
                : IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: onBack,
                    tooltip: 'Back',
                  ),
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < stepCount; i++)
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.symmetric(horizontal: Spacing.xs),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i <= currentStep
                          ? theme.colorScheme.primary
                          : theme.colorScheme.surfaceContainerHighest,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }
}
