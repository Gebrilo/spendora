import '../entities/merchant_rule.dart';
import '../value_objects/entity_id.dart';

/// Repository interface for MerchantRule persistence.
abstract class MerchantRuleRepository {
  /// Retrieves all active rules.
  Future<List<MerchantRule>> getActive();

  /// Retrieves a rule by ID.
  Future<MerchantRule?> getById(MerchantRuleId id);

  /// Finds rules matching a merchant name.
  Future<List<MerchantRule>> findMatching(String merchantName);

  /// Creates a new rule.
  Future<MerchantRule> create(MerchantRule rule);

  /// Updates an existing rule.
  Future<MerchantRule> update(MerchantRule rule);

  /// Records usage of a rule.
  Future<MerchantRule> recordUsage(MerchantRuleId id);

  /// Records user confirmation of a rule.
  Future<MerchantRule> recordConfirmation(MerchantRuleId id);

  /// Deactivates a rule.
  Future<void> deactivate(MerchantRuleId id);

  /// Deletes a rule.
  Future<void> delete(MerchantRuleId id);

  /// Watch all active rules.
  Stream<List<MerchantRule>> watchActive();
}
