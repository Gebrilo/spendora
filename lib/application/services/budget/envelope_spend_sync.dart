import '../../../domain/enums/transaction_status.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';

/// Keeps `envelopes.spent_amount_minor` in step with the transactions
/// assigned to each envelope.
///
/// The spent figure is *recomputed* from the transaction rows rather than
/// incremented, so it stays correct when a transaction is edited,
/// re-categorized, ignored, or deleted. Any code path that changes which
/// transactions belong to an envelope should call [sync] afterwards.
class EnvelopeSpendSync {
  final EnvelopeRepository _envelopeRepository;
  final TransactionRepository _transactionRepository;

  EnvelopeSpendSync({
    required EnvelopeRepository envelopeRepository,
    required TransactionRepository transactionRepository,
  })  : _envelopeRepository = envelopeRepository,
        _transactionRepository = transactionRepository;

  /// Recomputes and stores the spent amount for a single envelope.
  Future<void> sync(EnvelopeId envelopeId) async {
    final envelope = await _envelopeRepository.getById(envelopeId);
    if (envelope == null) return;

    final transactions = await _transactionRepository.getByEnvelope(envelopeId);

    var spentMinor = 0;
    for (final tx in transactions) {
      if (tx.status == TransactionStatus.ignored) continue;

      if (tx.transactionType.affectsEnvelopeSpending) {
        spentMinor += tx.amount.minorUnits.abs();
      } else if (tx.transactionType == TransactionType.refund) {
        // A refund against an envelope gives budget back.
        spentMinor -= tx.amount.minorUnits.abs();
      }
    }

    await _envelopeRepository.updateSpentAmount(
      envelopeId,
      Money.fromMinor(spentMinor, envelope.currency),
    );
  }

  /// Recomputes the spent amount for several envelopes.
  Future<void> syncAll(Iterable<EnvelopeId> envelopeIds) async {
    for (final id in envelopeIds) {
      await sync(id);
    }
  }
}
