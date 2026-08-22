import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'application/providers/data_refresh.dart';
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

class _SpendoraAppState extends ConsumerState<SpendoraApp>
    with WidgetsBindingObserver {
  late final GoRouter _router;
  late final ProviderSubscription<String?> _deepLinkSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Read, not watch: the gate is a listenable the router subscribes to
    // itself, so rebuilding this widget when onboarding completes would only
    // discard the router.
    _router = createRouter(onboardingGate: ref.read(onboardingGateProvider));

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

    // Turns a tapped notification into a navigation.
    //
    // `listenManual` with `fireImmediately`, in initState, rather than
    // `ref.listen` in build. A cold-start tap is reported from inside
    // notification `init()`, which can finish before this widget first builds,
    // and a listener only sees changes made *after* it registers -- so that
    // link would sit in the queue unread and holding it would buy nothing.
    // Firing immediately covers the already-queued case; the subscription
    // covers taps that arrive while the app is running. (`ref.listen` has no
    // `fireImmediately` in Riverpod 2.6, which is the other half of the
    // reason.)
    _deepLinkSubscription = ref.listenManual<String?>(
      notificationDeepLinkProvider,
      (_, String? next) => _openDeepLink(next),
      fireImmediately: true,
    );
  }

  /// Navigates to a queued notification deep link, after the current frame.
  ///
  /// Deferred because both halves are illegal during a build, and this can be
  /// called from one: `take()` writes to a provider and `go` mutates the
  /// navigation stack.
  void _openDeepLink(String? next) {
    if (next == null) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Re-read rather than trusting `next`: a newer tap may have replaced it
      // in between, and `take` is what makes the navigation happen once.
      final String? link = ref
          .read(notificationDeepLinkProvider.notifier)
          .take();
      if (link == null) return;

      // `go`, not `push`: these open a destination rather than stacking one on
      // top of wherever the user happened to be, so the back gesture leaves the
      // app instead of unwinding a history they never walked.
      //
      // Onboarding needs no special case here. The router's own redirect sends
      // every location to /onboarding until it is finished, so a summary tapped
      // by a user who has not set up yet lands in setup rather than on a
      // half-built envelopes screen.
      _router.go(link);
    });
  }

  /// Re-reads the database when the app comes back to the foreground.
  ///
  /// The background scan task ingests bank messages while the app is not on
  /// screen: it writes transactions and updates account balances through the
  /// repositories, and touches no provider, because it does not run in the
  /// widget tree at all. Every `FutureProvider` on Home therefore still held the
  /// answer it had cached before the app was backgrounded - so a salary SMS
  /// could be scanned, stored, and counted into the account balance, and the
  /// total the user came back to look at would not have moved. That is the bug
  /// this closes; `refreshPersistedData` documents the caching rule behind it.
  ///
  /// A re-read only, not a scan. Finding messages nothing has read yet is the
  /// background task's job, and Home's pull-to-refresh is there for when it has
  /// not run; reading the SMS inbox on every return to the foreground would be
  /// a great deal of work for a resume that is usually a dismissed dialog.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) return;
    refreshPersistedData(ref.invalidate);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _deepLinkSubscription.close();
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
