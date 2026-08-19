import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/merchant_rule.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/merchant_rule_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import 'merchant_normalizer.dart';

/// Result of categorization attempt.
class CategorizationResult {
  /// Suggested envelope ID (null if unknown).
  final EnvelopeId? envelopeId;

  /// Confidence score (0.0 to 1.0).
  final double confidence;

  /// Source of this categorization.
  final CategorizationSource source;

  /// Matching rule (if any).
  final MerchantRule? matchingRule;

  const CategorizationResult({
    this.envelopeId,
    required this.confidence,
    required this.source,
    this.matchingRule,
  });

  /// Whether this is a high-confidence match.
  bool get isHighConfidence => confidence >= 0.90;

  /// Whether this needs user review.
  bool get needsReview => confidence < 0.90 || envelopeId == null;

  /// No categorization found.
  static const unknown = CategorizationResult(
    envelopeId: null,
    confidence: 0.0,
    source: CategorizationSource.none,
  );
}

/// Source of a categorization decision.
enum CategorizationSource {
  /// User explicitly set this rule.
  userRule,

  /// Learned from user behavior.
  learnedRule,

  /// Built-in default rule.
  builtinRule,

  /// Heuristic/keyword match.
  heuristic,

  /// No match found.
  none,
}

/// Engine for automatically categorizing transactions.
///
/// Priority order:
/// 1. User-defined merchant rules
/// 2. Learned merchant mappings
/// 3. Built-in default rules
/// 4. Heuristic matching
class CategorizationEngine {
  final MerchantRuleRepository _ruleRepository;
  final EnvelopeRepository _envelopeRepository;
  final MerchantNormalizer _normalizer;

  // Cache of active rules
  List<MerchantRule>? _rulesCache;

  // Keyword to envelope mappings for heuristics
  static const _heuristicKeywords = <String, String>{
    'grocery': 'Groceries',
    'supermarket': 'Groceries',
    'market': 'Groceries',
    'fuel': 'Fuel',
    'gas station': 'Fuel',
    'petrol': 'Fuel',
    'restaurant': 'Dining',
    'cafe': 'Dining',
    'coffee': 'Dining',
    'pharmacy': 'Medical',
    'hospital': 'Medical',
    'clinic': 'Medical',
    'cinema': 'Entertainment',
    'movie': 'Entertainment',
    'theater': 'Entertainment',
  };

  CategorizationEngine({
    required MerchantRuleRepository ruleRepository,
    required EnvelopeRepository envelopeRepository,
    MerchantNormalizer? normalizer,
  })  : _ruleRepository = ruleRepository,
        _envelopeRepository = envelopeRepository,
        _normalizer = normalizer ?? MerchantNormalizer();

  /// Categorizes a transaction based on merchant name.
  Future<CategorizationResult> categorize(
    String rawMerchant,
    BudgetPeriodId periodId,
  ) async {
    final normalized = _normalizer.normalize(rawMerchant);
    final key = _normalizer.generateKey(normalized);

    // 1. Check user-defined rules first
    final userRule = await _findUserRule(key);
    if (userRule != null) {
      return CategorizationResult(
        envelopeId: userRule.envelopeId,
        confidence: 1.0,
        source: CategorizationSource.userRule,
        matchingRule: userRule,
      );
    }

    // 2. Check learned rules
    final learnedRule = await _findLearnedRule(key);
    if (learnedRule != null) {
      return CategorizationResult(
        envelopeId: learnedRule.envelopeId,
        confidence: learnedRule.confidence,
        source: CategorizationSource.learnedRule,
        matchingRule: learnedRule,
      );
    }

    // 3. Check built-in rules
    final builtinRule = await _findBuiltinRule(key);
    if (builtinRule != null) {
      return CategorizationResult(
        envelopeId: builtinRule.envelopeId,
        confidence: builtinRule.confidence,
        source: CategorizationSource.builtinRule,
        matchingRule: builtinRule,
      );
    }

    // 4. Try heuristic matching
    final heuristicResult = await _tryHeuristic(normalized, periodId);
    if (heuristicResult != null) {
      return heuristicResult;
    }

    // 5. No match found
    return CategorizationResult.unknown;
  }

  /// Records user confirmation of a categorization.
  ///
  /// Creates or updates a learned rule.
  Future<void> recordConfirmation(
    String rawMerchant,
    EnvelopeId envelopeId,
  ) async {
    final normalized = _normalizer.normalize(rawMerchant);
    final key = _normalizer.generateKey(normalized);

    // Check for existing rule
    final existingRules = await _ruleRepository.findMatching(key);

    if (existingRules.isEmpty) {
      // Create new learned rule
      final rule = MerchantRule.learned(
        merchantPattern: key,
        envelopeId: envelopeId,
      );
      await _ruleRepository.create(rule);
    } else {
      // Update existing rule
      final rule = existingRules.first;
      if (rule.envelopeId == envelopeId) {
        // Same category - increase confidence
        await _ruleRepository.recordConfirmation(rule.id);
      } else {
        // Different category - update to user-defined
        final updatedRule = rule.updateEnvelope(envelopeId);
        await _ruleRepository.update(updatedRule);
      }
    }

    // Invalidate cache
    _rulesCache = null;
  }

  /// Creates a user-defined rule.
  Future<MerchantRule> createUserRule(
    String merchantPattern,
    EnvelopeId envelopeId,
  ) async {
    final key = _normalizer.generateKey(merchantPattern);
    final rule = MerchantRule.userDefined(
      merchantPattern: key,
      envelopeId: envelopeId,
    );
    final created = await _ruleRepository.create(rule);
    _rulesCache = null;
    return created;
  }

  /// Gets all active rules.
  Future<List<MerchantRule>> getActiveRules() async {
    _rulesCache ??= await _ruleRepository.getActive();
    return _rulesCache!;
  }

  // Private helpers

  Future<MerchantRule?> _findUserRule(String key) async {
    final rules = await getActiveRules();
    for (final rule in rules) {
      if (rule.source == MerchantRuleSource.userDefined &&
          key.contains(rule.merchantPattern)) {
        return rule;
      }
    }
    return null;
  }

  Future<MerchantRule?> _findLearnedRule(String key) async {
    final rules = await getActiveRules();
    MerchantRule? bestMatch;
    double bestConfidence = 0;

    for (final rule in rules) {
      if (rule.source == MerchantRuleSource.learned &&
          key.contains(rule.merchantPattern) &&
          rule.confidence > bestConfidence) {
        bestMatch = rule;
        bestConfidence = rule.confidence;
      }
    }
    return bestMatch;
  }

  Future<MerchantRule?> _findBuiltinRule(String key) async {
    final rules = await getActiveRules();
    for (final rule in rules) {
      if (rule.source == MerchantRuleSource.builtin &&
          key.contains(rule.merchantPattern)) {
        return rule;
      }
    }
    return null;
  }

  Future<CategorizationResult?> _tryHeuristic(
    String normalized,
    BudgetPeriodId periodId,
  ) async {
    final lowercase = normalized.toLowerCase();

    for (final entry in _heuristicKeywords.entries) {
      if (lowercase.contains(entry.key)) {
        // Find envelope by name
        final envelopes = await _envelopeRepository.getActiveByBudgetPeriod(periodId);
        final envelope = envelopes.where(
          (e) => e.name.toLowerCase() == entry.value.toLowerCase(),
        ).firstOrNull;

        if (envelope != null) {
          return CategorizationResult(
            envelopeId: envelope.id,
            confidence: 0.70,
            source: CategorizationSource.heuristic,
          );
        }
      }
    }
    return null;
  }
}
