import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/preferences_providers.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/repositories/user_preferences_repository.dart';

class _FakeUserPreferencesRepository implements UserPreferencesRepository {
  UserPreferences stored;
  int reads = 0;

  _FakeUserPreferencesRepository(this.stored);

  @override
  Future<UserPreferences> get() async {
    reads++;
    return stored;
  }

  @override
  Future<UserPreferences> update(UserPreferences preferences) async =>
      stored = preferences;

  @override
  Future<void> completeOnboarding() async =>
      stored = stored.copyWith(onboardingCompleted: true);

  @override
  Future<UserPreferences> reset() async => stored = UserPreferences.defaults();

  @override
  Stream<UserPreferences> watch() => Stream.value(stored);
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
