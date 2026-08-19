import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/preferences_providers.dart';
import '../../../core/theme/spacing.dart';
import '../../navigation/app_router.dart';
import '../../navigation/onboarding_gate.dart';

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
/// persisted. The real steps (Tasks 16-18) are added by appending their
/// builders to [_steps]; nothing else here needs to change.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();

  int _index = 0;
  bool _completing = false;

  /// The steps, in order. Tasks 16-18 append the real ones here.
  late final List<OnboardingStepBuilder> _steps = [
    (context, onContinue) => _WelcomeStep(onContinue: onContinue),
  ];

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _advance() {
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

/// Placeholder first step. Tasks 16-18 replace and extend the sequence.
class _WelcomeStep extends StatelessWidget {
  const _WelcomeStep({required this.onContinue});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.all(Spacing.screenPadding),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Task 14 swaps this for the SpendoraLogo widget; the icon asset is
          // not declared in pubspec.yaml yet, so referencing it would throw.
          Icon(
            Icons.account_balance_wallet_rounded,
            size: 72,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: Spacing.xxl),
          Text(
            'Welcome to Spendora',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: Spacing.md),
          Text(
            'Give every pound a job. Spendora keeps your budget on this '
            'device only, nothing is uploaded, and there is no account to '
            'create.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Spacing.section),
          FilledButton(
            onPressed: onContinue,
            child: const Text('Get started'),
          ),
        ],
      ),
    );
  }
}
