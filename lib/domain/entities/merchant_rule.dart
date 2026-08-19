import 'package:equatable/equatable.dart';
import '../value_objects/value_objects.dart';

/// Source of a merchant categorization rule.
enum MerchantRuleSource {
  /// User explicitly created this rule
  userDefined('User Defined'),

  /// Learned from user behavior (confirmations)
  learned('Learned'),

  /// Built-in default rule
  builtin('Built-in');

  const MerchantRuleSource(this.displayName);
  final String displayName;
}

/// Represents a rule for automatically categorizing transactions
/// based on merchant name.
///
/// Rules can be user-defined, learned from behavior, or built-in.
class MerchantRule extends Equatable {
  /// Unique identifier
  final MerchantRuleId id;

  /// Pattern to match against merchant names (normalized, lowercase)
  final String merchantPattern;

  /// The envelope to assign matching transactions to
  final EnvelopeId envelopeId;

  /// Source of this rule
  final MerchantRuleSource source;

  /// Confidence in this rule (0.0 to 1.0)
  /// Higher for user-defined, lower for learned with few samples
  final double confidence;

  /// Number of times this rule has been applied
  final int usageCount;

  /// Number of times user confirmed this rule
  final int confirmationCount;

  /// Whether this rule is active
  final bool isActive;

  /// When the rule was created
  final DateTime createdAt;

  /// When the rule was last used
  final DateTime? lastUsedAt;

  const MerchantRule({
    required this.id,
    required this.merchantPattern,
    required this.envelopeId,
    required this.source,
    this.confidence = 1.0,
    this.usageCount = 0,
    this.confirmationCount = 0,
    this.isActive = true,
    required this.createdAt,
    this.lastUsedAt,
  });

  /// Creates a user-defined rule.
  factory MerchantRule.userDefined({
    required String merchantPattern,
    required EnvelopeId envelopeId,
  }) {
    return MerchantRule(
      id: MerchantRuleId.generate(),
      merchantPattern: merchantPattern.toLowerCase().trim(),
      envelopeId: envelopeId,
      source: MerchantRuleSource.userDefined,
      confidence: 1.0,
      createdAt: DateTime.now(),
    );
  }

  /// Creates a learned rule from user confirmation.
  factory MerchantRule.learned({
    required String merchantPattern,
    required EnvelopeId envelopeId,
    double initialConfidence = 0.7,
  }) {
    return MerchantRule(
      id: MerchantRuleId.generate(),
      merchantPattern: merchantPattern.toLowerCase().trim(),
      envelopeId: envelopeId,
      source: MerchantRuleSource.learned,
      confidence: initialConfidence,
      confirmationCount: 1,
      createdAt: DateTime.now(),
    );
  }

  /// Creates a built-in default rule.
  factory MerchantRule.builtin({
    required String merchantPattern,
    required EnvelopeId envelopeId,
  }) {
    return MerchantRule(
      id: MerchantRuleId.generate(),
      merchantPattern: merchantPattern.toLowerCase().trim(),
      envelopeId: envelopeId,
      source: MerchantRuleSource.builtin,
      confidence: 0.85,
      createdAt: DateTime.now(),
    );
  }

  /// Whether this rule matches a merchant name.
  bool matches(String merchantName) {
    final normalized = merchantName.toLowerCase().trim();
    return normalized.contains(merchantPattern);
  }

  /// Records a usage of this rule.
  MerchantRule recordUsage() {
    return MerchantRule(
      id: id,
      merchantPattern: merchantPattern,
      envelopeId: envelopeId,
      source: source,
      confidence: confidence,
      usageCount: usageCount + 1,
      confirmationCount: confirmationCount,
      isActive: isActive,
      createdAt: createdAt,
      lastUsedAt: DateTime.now(),
    );
  }

  /// Records a user confirmation, increasing confidence.
  MerchantRule recordConfirmation() {
    // Increase confidence with diminishing returns
    final newConfirmations = confirmationCount + 1;
    final newConfidence = source == MerchantRuleSource.learned
        ? _calculateLearnedConfidence(newConfirmations)
        : confidence;

    return MerchantRule(
      id: id,
      merchantPattern: merchantPattern,
      envelopeId: envelopeId,
      source: source,
      confidence: newConfidence,
      usageCount: usageCount + 1,
      confirmationCount: newConfirmations,
      isActive: isActive,
      createdAt: createdAt,
      lastUsedAt: DateTime.now(),
    );
  }

  /// Updates the envelope assignment.
  MerchantRule updateEnvelope(EnvelopeId newEnvelopeId) {
    return MerchantRule(
      id: id,
      merchantPattern: merchantPattern,
      envelopeId: newEnvelopeId,
      source: MerchantRuleSource.userDefined, // Becomes user-defined on edit
      confidence: 1.0,
      usageCount: usageCount,
      confirmationCount: confirmationCount,
      isActive: isActive,
      createdAt: createdAt,
      lastUsedAt: lastUsedAt,
    );
  }

  /// Deactivates this rule.
  MerchantRule deactivate() {
    return MerchantRule(
      id: id,
      merchantPattern: merchantPattern,
      envelopeId: envelopeId,
      source: source,
      confidence: confidence,
      usageCount: usageCount,
      confirmationCount: confirmationCount,
      isActive: false,
      createdAt: createdAt,
      lastUsedAt: lastUsedAt,
    );
  }

  static double _calculateLearnedConfidence(int confirmations) {
    // Approaches 0.95 asymptotically
    // 1 confirmation: 0.70
    // 3 confirmations: 0.85
    // 5 confirmations: 0.90
    // 10+ confirmations: ~0.95
    return 0.95 - (0.25 / confirmations);
  }

  @override
  List<Object?> get props => [
        id,
        merchantPattern,
        envelopeId,
        source,
        confidence,
        usageCount,
        confirmationCount,
        isActive,
        createdAt,
        lastUsedAt,
      ];
}

/// Default merchant rules for common Egyptian merchants.
class DefaultMerchantRules {
  /// Mapping of merchant patterns to envelope names.
  /// These will be converted to actual rules with proper envelope IDs during setup.
  static const Map<String, String> defaults = {
    // Groceries
    'carrefour': 'Groceries',
    'spinneys': 'Groceries',
    'seoudi': 'Groceries',
    'metro market': 'Groceries',
    'alfa market': 'Groceries',
    'kazyon': 'Groceries',
    'hyper one': 'Groceries',
    'oscar': 'Groceries',

    // Fuel
    'shell': 'Fuel',
    'mobil': 'Fuel',
    'total': 'Fuel',
    'chill out': 'Fuel',
    'wataniya': 'Fuel',
    'misr petroleum': 'Fuel',

    // Dining
    'mcdonalds': 'Dining',
    'kfc': 'Dining',
    'pizza hut': 'Dining',
    'hardees': 'Dining',
    'buffalo burger': 'Dining',
    'starbucks': 'Dining',
    'costa coffee': 'Dining',
    'cilantro': 'Dining',

    // Entertainment
    'netflix': 'Entertainment',
    'spotify': 'Entertainment',
    'vox cinema': 'Entertainment',

    // Shopping
    'amazon': 'Shopping',
    'noon': 'Shopping',
    'jumia': 'Shopping',
    'zara': 'Shopping',
    'h&m': 'Shopping',

    // Medical
    'pharmacy': 'Medical',
    'seif pharmacy': 'Medical',
    'el ezaby': 'Medical',
  };
}
