import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/envelope.dart';
import '../../domain/enums/envelope_kind.dart';
import '../../domain/enums/rollover_mode.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import 'budget_providers.dart';
import 'insights_providers.dart';
import 'repository_providers.dart';
import 'transaction_providers.dart';

/// Write operations on envelopes.
///
/// Every mutation refreshes the providers that read envelopes so the screens
/// update immediately; the repository change streams do not cover the
/// `FutureProvider`s the UI is built on.
class EnvelopeActions {
  final Ref _ref;

  EnvelopeActions(this._ref);

  /// Creates an envelope in the current budget period.
  ///
  /// [targetAmount] is the savings goal and is only kept when [kind] is
  /// `EnvelopeKind.savings`; `Envelope.create` drops it otherwise.
  Future<Envelope> create({
    required String name,
    required String icon,
    required Money allocatedAmount,
    EnvelopeKind kind = EnvelopeKind.spending,
    Money? targetAmount,
    RolloverMode rolloverMode = RolloverMode.positiveOnly,
  }) async {
    final period = await _ref.read(currentBudgetPeriodProvider.future);
    final existing = await _ref.read(currentEnvelopesProvider.future);

    final envelope = await _ref.read(envelopeRepositoryProvider).create(
          Envelope.create(
            name: name.trim(),
            icon: icon,
            budgetPeriodId: period.id,
            allocatedAmount: allocatedAmount,
            kind: kind,
            targetAmount: targetAmount,
            rolloverMode: rolloverMode,
            displayOrder: existing.length,
          ),
        );

    _invalidate();
    return envelope;
  }

  /// Updates an envelope's name, icon, allocation, kind, goal or rollover
  /// mode.
  ///
  /// Switching [kind] back to spending clears any goal - see
  /// `Envelope.copyWith`.
  Future<Envelope> update(
    Envelope envelope, {
    String? name,
    String? icon,
    Money? allocatedAmount,
    EnvelopeKind? kind,
    Money? targetAmount,
    RolloverMode? rolloverMode,
  }) async {
    final updated = await _ref.read(envelopeRepositoryProvider).update(
          envelope.copyWith(
            name: name?.trim(),
            icon: icon,
            allocatedAmount: allocatedAmount,
            kind: kind,
            targetAmount: targetAmount,
            rolloverMode: rolloverMode,
            updatedAt: DateTime.now(),
          ),
        );

    _invalidate();
    return updated;
  }

  /// Archives an envelope, hiding it without deleting its history.
  Future<void> archive(EnvelopeId id) async {
    await _ref.read(envelopeRepositoryProvider).archive(id);
    _invalidate();
  }

  /// Restores a previously archived envelope.
  Future<void> unarchive(EnvelopeId id) async {
    await _ref.read(envelopeRepositoryProvider).unarchive(id);
    _invalidate();
  }

  /// Persists a new display order.
  Future<void> reorder(List<EnvelopeId> orderedIds) async {
    await _ref.read(envelopeRepositoryProvider).reorder(orderedIds);
    _invalidate();
  }

  /// Moves money between two envelopes in the same period.
  Future<void> transfer({
    required EnvelopeId fromId,
    required EnvelopeId toId,
    required Money amount,
  }) async {
    await _ref.read(envelopeRepositoryProvider).transferMoney(
          fromId: fromId,
          toId: toId,
          amount: amount,
        );
    _invalidate();
  }

  void _invalidate() {
    _ref.invalidate(currentEnvelopesProvider);
    _ref.invalidate(recentTransactionsProvider);
    _ref.invalidate(currentMonthSummaryProvider);
    _ref.invalidate(periodSummaryProvider);
  }
}

/// Provider for envelope write operations.
final envelopeActionsProvider = Provider<EnvelopeActions>(EnvelopeActions.new);
