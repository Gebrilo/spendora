import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'application/providers/notification_providers.dart';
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

    // Awaits notification `init()` and re-registers the two OS-side summary
    // alarms, once per app start. That re-registration is not belt and braces:
    // Android drops scheduled alarms on force-stop, on app update, on
    // clear-from-recents on some OEM skins, and `inexactAllowWhileIdle` alarms
    // do not survive a reboot, so nothing but a per-launch re-register keeps
    // them alive. Deliberately not awaited — no frame waits on it, and the
    // provider logs and records its own failures. Correctness of the *other*
    // alerts does not depend on this line: every delivery path awaits the same
    // cached init through `readyNotificationServiceProvider`.
    ref.read(notificationStartupProvider);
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
