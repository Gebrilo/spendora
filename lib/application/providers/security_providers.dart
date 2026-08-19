import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/security/security_service.dart';

/// Provider for the security service.
final securityServiceProvider = Provider<SecurityService>((ref) {
  return SecurityService();
});

/// Provider for screenshot protection state.
final screenshotProtectionProvider = StateProvider<bool>((ref) {
  return SecurityConfig.defaultScreenshotProtection;
});

/// Provider for initializing security features.
final securityInitProvider = FutureProvider<void>((ref) async {
  final securityService = ref.watch(securityServiceProvider);
  final screenshotProtection = ref.watch(screenshotProtectionProvider);

  if (screenshotProtection) {
    await securityService.enableScreenshotProtection();
  }
});
