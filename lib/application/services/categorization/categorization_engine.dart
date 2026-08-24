import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/merchant_rule.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/merchant_rule_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../budget/envelope_period_scope.dart';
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

  /// The canonical merchant name the engine matched on.
  ///
  /// Surfaced because normalization has already happened by the time a result
  /// exists, and the ingestion pipeline needs the same canonical spelling to
  /// store on the transaction. Recomputing it there would give merchant
  /// display and merchant matching two separate normalizers to drift apart.
  ///
  /// Null only when there was nothing to normalize (an empty raw merchant).
  final String? merchantNormalized;

  const CategorizationResult({
    this.envelopeId,
    required this.confidence,
    required this.source,
    this.matchingRule,
    this.merchantNormalized,
  });

  /// Whether this is a high-confidence match.
  bool get isHighConfidence => confidence >= 0.90;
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
/// 3. Built-in rules stored in the rules table
/// 4. The shipped [DefaultMerchantRules] table
/// 5. Heuristic matching
class CategorizationEngine {
  final MerchantRuleRepository _ruleRepository;
  final EnvelopeRepository _envelopeRepository;
  final MerchantNormalizer _normalizer;

  // Cache of active rules
  List<MerchantRule>? _rulesCache;

  /// Confidence for a match against the shipped [DefaultMerchantRules] table.
  ///
  /// Mirrors `MerchantRule.builtin`'s own 0.85 - the same knowledge, whether
  /// read from the table or from a row - and so sits deliberately under
  /// `MessageIngestionService.autoConfirmThreshold`. A shipped guess about
  /// somebody else's spending suggests an envelope; it does not get to confirm
  /// one on the user's behalf.
  static const _defaultRuleConfidence = 0.85;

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

  /// Categorizes a transaction based on merchant name, **into [periodId]**.
  ///
  /// ## Which period, and why the answer is not "the current one"
  ///
  /// Every envelope this can return has to belong to [periodId], because an
  /// envelope belongs to exactly one period and a transaction only spends the
  /// period its own date falls in - see `envelope_period_scope.dart`. The caller
  /// passes the period containing the *transaction's* date, not today's.
  ///
  /// This applies to the rules as well as to the lookups, and that is the part
  /// that was silently wrong. A merchant rule stores a bare `envelopeId`, frozen
  /// at the moment the user confirmed it, and steps 1-3 used to return it
  /// unexamined. Envelopes are cloned under new ids at every cycle boundary, so
  /// a rule learned in June went on filing purchases against *June's* Groceries
  /// for as long as the rule lived - rewriting a closed period's
  /// `spent_amount_minor` whose leftover `_closeCycle` had already swept into
  /// savings. Every rule's envelope is therefore carried into [periodId] by
  /// [matchEnvelopeInPeriod] before it is offered, and a rule whose envelope has
  /// no counterpart there falls through to the next step exactly as
  /// [_findDefaultRuleEnvelope] already did for a budget with no Fuel envelope.
  ///
  /// A **null** [periodId] means the transaction's date falls in no period the
  /// user has - it predates their budget history. There is then no envelope it
  /// could correctly be filed in, so every step below finds nothing and the
  /// result carries no envelope. It still carries `merchantNormalized`: the
  /// canonical merchant spelling is worth storing on a row nobody can categorize
  /// yet, and recomputing it at the call site would give merchant display and
  /// merchant matching two normalizers to drift apart.
  Future<CategorizationResult> categorize(
    String rawMerchant,
    BudgetPeriodId? periodId,
  ) async {
    final normalized = _normalizer.normalize(rawMerchant);
    final key = _normalizer.generateKey(normalized);
    final displayName = normalized.isEmpty ? null : normalized;

    // The period's envelopes, read at most once for this call however many
    // steps ask for them. `_tryHeuristic` alone used to re-read them once per
    // matching keyword, and a batch import runs this per SMS.
    final period = _PeriodEnvelopes(_envelopeRepository, periodId);

    // 1. Check user-defined rules first
    final userRule = await _findUserRule(key);
    if (userRule != null) {
      final envelopeId = await _carryInto(period, userRule.envelopeId);
      if (envelopeId != null) {
        return CategorizationResult(
          envelopeId: envelopeId,
          confidence: 1.0,
          source: CategorizationSource.userRule,
          matchingRule: userRule,
          merchantNormalized: displayName,
        );
      }
    }

    // 2. Check learned rules
    final learnedRule = await _findLearnedRule(key);
    if (learnedRule != null) {
      final envelopeId = await _carryInto(period, learnedRule.envelopeId);
      if (envelopeId != null) {
        return CategorizationResult(
          envelopeId: envelopeId,
          confidence: learnedRule.confidence,
          source: CategorizationSource.learnedRule,
          matchingRule: learnedRule,
          merchantNormalized: displayName,
        );
      }
    }

    // 3. Check built-in rules
    final builtinRule = await _findBuiltinRule(key);
    if (builtinRule != null) {
      final envelopeId = await _carryInto(period, builtinRule.envelopeId);
      if (envelopeId != null) {
        return CategorizationResult(
          envelopeId: envelopeId,
          confidence: builtinRule.confidence,
          source: CategorizationSource.builtinRule,
          matchingRule: builtinRule,
          merchantNormalized: displayName,
        );
      }
    }

    // 4. Fall back to the shipped merchant table
    final defaultEnvelopeId = await _findDefaultRuleEnvelope(normalized, period);
    if (defaultEnvelopeId != null) {
      return CategorizationResult(
        envelopeId: defaultEnvelopeId,
        confidence: _defaultRuleConfidence,
        source: CategorizationSource.builtinRule,
        merchantNormalized: displayName,
      );
    }

    // 5. Try heuristic matching
    final heuristicResult = await _tryHeuristic(normalized, period);
    if (heuristicResult != null) {
      return CategorizationResult(
        envelopeId: heuristicResult.envelopeId,
        confidence: heuristicResult.confidence,
        source: heuristicResult.source,
        matchingRule: heuristicResult.matchingRule,
        merchantNormalized: displayName,
      );
    }

    // 6. No match found
    return CategorizationResult(
      confidence: 0.0,
      source: CategorizationSource.none,
      merchantNormalized: displayName,
    );
  }

  /// [ruleEnvelopeId] as it exists in [period], or null if it does not.
  ///
  /// The fast path is the common one: a rule confirmed during the period being
  /// categorized into names an envelope already in the list, and no further
  /// query is needed. Only a rule that outlived a cycle boundary costs the
  /// `getById` that reads the old envelope's name and kind.
  Future<EnvelopeId?> _carryInto(
    _PeriodEnvelopes period,
    EnvelopeId ruleEnvelopeId,
  ) async {
    final candidates = await period.read();
    for (final envelope in candidates) {
      if (envelope.id == ruleEnvelopeId) return envelope.id;
    }

    final source = await _envelopeRepository.getById(ruleEnvelopeId);
    if (source == null) return null;
    return matchEnvelopeInPeriod(source, candidates)?.id;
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

  /// Resolves [normalized] against [DefaultMerchantRules], returning the
  /// envelope the shipped table names, or null when nothing matches.
  ///
  /// This step exists because the rules *table* starts empty: nothing ever
  /// inserted [DefaultMerchantRules] as rows, so step 3 above had no built-in
  /// rules to find and every recognised Egyptian merchant - Carrefour, Shell,
  /// KFC - arrived from SMS with no envelope at all. The heuristics below could
  /// not save it either: they look for generic words like "market", and
  /// normalization has by then already collapsed "CARREFOUR MAADI" to the brand
  /// name "Carrefour", which contains none of them.
  ///
  /// Reading the shipped table directly rather than seeding rows keeps the
  /// mapping something the app can ship updates for, and leaves the rules table
  /// meaning only "rules this user has". A user who moves Carrefour elsewhere
  /// gets a learned or user rule, and steps 1-2 outrank this.
  ///
  /// Matching is on whole words, not raw substrings. The table contains
  /// entries as short as "h&m", and a plain `contains` against a
  /// punctuation-stripped key files "Rahma Market" under Shopping because
  /// "rahmamarket" happens to contain "hm". Punctuation is still folded away
  /// within a word, so "McDonald's" meets the table's "mcdonalds".
  ///
  /// The first matching entry wins. The table is a list of distinct brands and
  /// normalization has already reduced the name to one of them, so two entries
  /// disagreeing about one merchant is not a case that arises.
  ///
  /// Returns null when the named envelope does not exist in [periodId] - a
  /// budget with no Fuel envelope should fall through to the heuristics rather
  /// than be told about a category it does not have.
  Future<EnvelopeId?> _findDefaultRuleEnvelope(
    String normalized,
    _PeriodEnvelopes period,
  ) async {
    final words = _wordKey(normalized);
    if (words.isEmpty) return null;

    for (final entry in DefaultMerchantRules.defaults.entries) {
      final pattern = _wordKey(entry.key);
      if (pattern.isEmpty) continue;
      if (!_wholeWordMatch(pattern).hasMatch(words)) continue;

      return _findEnvelopeByName(entry.value, period);
    }
    return null;
  }

  /// Lowercases [input] and drops punctuation while keeping spaces.
  ///
  /// Spaces have to survive - they are the word boundaries the match relies on
  /// - but the punctuation inside a word must not become one, or "McDonald's"
  /// would stop meeting the table's "mcdonalds".
  static String _wordKey(String input) => input
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// A cached matcher for [pattern] that will not fire inside a longer word.
  ///
  /// Cached because the table is scanned once per ingested message and the
  /// expressions never vary; compiling 30-odd of them per SMS would be pure
  /// waste on a batch import of a 90-day inbox.
  static RegExp _wholeWordMatch(String pattern) =>
      _wordMatchers[pattern] ??= RegExp(
        '(?<![a-z0-9])${RegExp.escape(pattern)}(?![a-z0-9])',
      );

  static final Map<String, RegExp> _wordMatchers = {};

  /// Looks up an active envelope of [name] in [period], case-insensitively.
  Future<EnvelopeId?> _findEnvelopeByName(
    String name,
    _PeriodEnvelopes period,
  ) async {
    final target = name.toLowerCase();

    for (final envelope in await period.read()) {
      if (envelope.name.toLowerCase() == target) return envelope.id;
    }
    return null;
  }

  Future<CategorizationResult?> _tryHeuristic(
    String normalized,
    _PeriodEnvelopes period,
  ) async {
    final lowercase = normalized.toLowerCase();

    for (final entry in _heuristicKeywords.entries) {
      if (lowercase.contains(entry.key)) {
        final envelopeId = await _findEnvelopeByName(entry.value, period);

        if (envelopeId != null) {
          return CategorizationResult(
            envelopeId: envelopeId,
            confidence: 0.70,
            source: CategorizationSource.heuristic,
          );
        }
      }
    }
    return null;
  }
}

/// One period's active envelopes, read at most once per
/// [CategorizationEngine.categorize].
///
/// Scoped to a single call rather than cached on the engine, unlike
/// `_rulesCache`: an envelope created, renamed or archived between two ingested
/// messages must be seen by the second one, and a batch import is exactly where
/// a stale list would persist for hundreds of rows.
///
/// A null period id is "the transaction predates the user's budget history", and
/// reads as an empty list rather than as a query - there is nothing to look up.
class _PeriodEnvelopes {
  final EnvelopeRepository _repository;
  final BudgetPeriodId? _periodId;
  List<Envelope>? _loaded;

  _PeriodEnvelopes(this._repository, this._periodId);

  Future<List<Envelope>> read() async {
    final periodId = _periodId;
    if (periodId == null) return const [];
    return _loaded ??= await _repository.getActiveByBudgetPeriod(periodId);
  }
}
