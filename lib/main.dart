import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'application/providers/preferences_providers.dart';
import 'application/services/background/foreground_marker.dart';
import 'application/services/background/scan_task.dart';
import 'domain/entities/user_preferences.dart';
import 'presentation/navigation/onboarding_gate.dart';
import 'presentation/screens/error/database_error_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Set preferred orientations
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // Set system UI style
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
    ),
  );

  // Preferences are loaded before the first frame for two reasons: the router
  // needs `onboardingCompleted` synchronously (an async redirect renders Home
  // for a frame before bouncing to onboarding), and opening the database is the
  // one failure the app cannot render its way around.
  final startup = ProviderContainer();
  final UserPreferences preferences;

  try {
    preferences = await startup.read(userPreferencesRepositoryProvider).get();
  } catch (error, stackTrace) {
    // A DatabaseKeyUnavailableException means existing data cannot be
    // decrypted; anything else here means there is no usable database at all.
    // Either way the app must say so. Left to the normal providers this
    // surfaced as empty screens, because every `error:` branch renders a blank
    // state — the user saw an empty budget and no explanation.
    debugPrint('Spendora: fatal database failure during startup: $error');
    debugPrintStack(stackTrace: stackTrace);
    startup.dispose();
    runApp(const DatabaseErrorApp());
    return;
  }

  startup.dispose();

  runApp(
    ProviderScope(
      overrides: [
        preloadedUserPreferencesOverride(preferences),
        onboardingGateOverride(completed: preferences.onboardingCompleted),
      ],
      child: const SpendoraApp(),
    ),
  );

  // After runApp, so neither line delays the first frame, and after the
  // DatabaseErrorApp early return above, so a device with no usable database
  // does not schedule a sweep that could only fail.
  //
  // The heartbeat is what the sweep checks to stay out of the way while the
  // user is in the app; the registration is Android-only and swallows its own
  // failures. See `application/services/background/`.
  startForegroundHeartbeat();
  await registerBackgroundScan();
}
