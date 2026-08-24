import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';

class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored;
  int reads = 0;

  /// A broadcast controller with no initial event, matching
  /// `UserPreferencesRepositoryImpl`. This used to be `Stream.value(stored)`,
  /// which emits the moment anything subscribes - production does not, and the
  /// difference matters now that `userPreferencesProvider` publishes what the
  /// stream carries. A fake that speaks when the real one is silent hides
  /// exactly the bug these tests are here to catch.
  final _controller = StreamController<UserPreferences>.broadcast();

  _FakeUserPreferencesRepository(this.stored);

  @override
  Future<UserPreferences> get() async {
    reads++;
    return stored;
  }

  @override
  Future<UserPreferences> update(UserPreferences preferences) async {
    stored = preferences;
    _controller.add(preferences);
    return stored;
  }

  @override
  Future<void> completeOnboarding() async {
    stored = stored.copyWith(onboardingCompleted: true);
    _controller.add(stored);
  }

  @override
  Future<UserPreferences> reset() async {
    stored = UserPreferences.defaults();
    _controller.add(stored);
    return stored;
  }

  @override
  Stream<UserPreferences> watch() => _controller.stream;

  void dispose() => _controller.close();
}

void main() {
  late _FakeUserPreferencesRepository repository;

  ProviderContainer containerWith(UserPreferences preloaded) {
    final container = ProviderContainer(
      overrides: [
        userPreferencesRepositoryProvider.overrideWithValue(repository),
        preloadedUserPreferencesOverride(preloaded),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  setUp(() {
    repository = _FakeUserPreferencesRepository(UserPreferences.defaults());
    addTearDown(repository.dispose);
  });

  test('the preloaded value is available synchronously, without a read', () {
    final preloaded = UserPreferences.defaults().copyWith(
      displayName: 'Ahmed',
      onboardingCompleted: true,
    );

    final container = containerWith(preloaded);
    final state = container.read(userPreferencesProvider);

    expect(state.hasValue, isTrue,
        reason: 'go_router redirects on the value without awaiting');
    expect(state.requireValue.displayName, 'Ahmed');
    expect(state.requireValue.onboardingCompleted, isTrue);
    expect(repository.reads, 0);
  });

  test('a later refresh reads the repository instead of replaying the '
      'startup snapshot', () async {
    final container = containerWith(UserPreferences.defaults());
    container.read(userPreferencesProvider);

    repository.stored = repository.stored.copyWith(displayName: 'Nour');
    container.invalidate(userPreferencesProvider);
    final refreshed = await container.read(userPreferencesProvider.future);

    expect(refreshed.displayName, 'Nour');
    expect(repository.reads, 1);
  });

  test('completeOnboarding persists and publishes the new value', () async {
    final container = containerWith(UserPreferences.defaults());
    expect(
      container.read(userPreferencesProvider).requireValue.onboardingCompleted,
      isFalse,
    );

    await container.read(preferencesActionsProvider).completeOnboarding();

    expect(repository.stored.onboardingCompleted, isTrue);
    final refreshed = await container.read(userPreferencesProvider.future);
    expect(refreshed.onboardingCompleted, isTrue);
  });

}
