import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/theme/app_theme.dart';
import 'presentation/navigation/app_router.dart';
import 'presentation/navigation/onboarding_gate.dart';

/// Main application widget.
///
/// Stateful so the router is built once. `createRouter` was previously called
/// from `build`, which threw the navigation stack away on every rebuild; it now
/// also owns a `refreshListenable`, which has to be a stable instance.
class SpendoraApp extends ConsumerStatefulWidget {
  const SpendoraApp({super.key});

  @override
  ConsumerState<SpendoraApp> createState() => _SpendoraAppState();
}

class _SpendoraAppState extends ConsumerState<SpendoraApp> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    // Read, not watch: the gate is a listenable the router subscribes to
    // itself, so rebuilding this widget when onboarding completes would only
    // discard the router.
    _router = createRouter(
      onboardingGate: ref.read(onboardingGateProvider),
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Spendora',
      debugShowCheckedModeBanner: false,

      // Theme
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,

      // Routing
      routerConfig: _router,
    );
  }
}
