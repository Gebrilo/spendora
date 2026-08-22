import '../../../../domain/enums/currency.dart';

/// Regex patterns for parsing CIB bank messages.
///
/// These patterns are designed to match various CIB message formats
/// including variations in capitalization, punctuation, and formatting.
abstract class CibPatterns {
  // Card identification
  /// A message that names a card or account number, in any of CIB's spellings.
  ///
  /// Third and weakest arm of [CibMessageParser.supports], for a pasted or
  /// shared message that carries no sender and no "cib" token: the shape of the
  /// card number is the only evidence available. It kept the pre-v3 separator
  /// assumption after [cardSuffixPattern] and the purchase patterns had moved
  /// on, so a paste of CIB's current "ending with#1234" wording scored 0.0 and
  /// was rejected as an unsupported bank - dropped before any of the parsing
  /// this class does could run.
  ///
  /// This identifies a *card*, not a bank, and it never could: measured, an
  /// HSBC message in the legacy spelling scores 0.80 here and is claimed as CIB
  /// today. Widening the separator extends that to the current spelling, which
  /// is accepted while CIB is the only registered parser - a wrong bankId is
  /// cosmetic where a dropped message is a missing transaction. It stops being
  /// acceptable the moment a second bank parser exists, because
  /// MessageParserRegistry.findParser takes the highest score and two
  /// card-shape heuristics would both answer 0.80, leaving list order to decide.
  /// Whoever adds that parser must replace this arm with something that
  /// identifies a bank.
  static final cibCardPattern = RegExp(
    r'(?:\b(?:master|visa|debit|credit)?card|\b(?:account|acct|a/c))'
    r'\s*(?:(?:ending|number|no\.?)\s*(?:with|in)?)?\s*[#*x\s]*(\d{4})(?!\d)',
    caseSensitive: false,
  );

  /// The last four digits of the card or account a message is about.
  ///
  /// CIB writes this as "card ending with#7956", "account ending with#1234",
  /// "card ending 1234" and "card xxxx1234". The separator is therefore matched
  /// as a run of #, *, x and spaces rather than assumed to be any one of them.
  /// The nouns are deliberately several - "account", "acct" and "a/c" alongside
  /// "card", because a debit notification names the account rather than the
  /// card - plus a bare "ending", so that "visa ending 1234" and "atm ending
  /// 1234" keep their digits when the noun is one this list does not know. This
  /// suffix is what picks the account an import lands in.
  ///
  /// The card brands are spelled out here as well as in [purchasePatterns] so
  /// that the two agree about the same message: without them "mastercard
  /// xxxx1234 was debited" classified as a purchase while yielding no suffix at
  /// all, which is the same one-pattern-reads-it-the-other-does-not asymmetry
  /// this pattern was widened to remove.
  ///
  /// The alternation must keep exactly ONE capture group - a caller contract,
  /// not a style choice: _extractCardSuffix reads `match.group(1)` and nothing
  /// else, so splitting the arms into a group each compiles, reads fine, and
  /// silently returns null for whichever arm ended up second.
  ///
  /// Every noun carries a word boundary, and the bare "ending" carries its own,
  /// because without them a noun matched inside a longer word and returned a
  /// number belonging to something else: "please discard 1234 old statements"
  /// read 1234 out of the "card" in "discard", and "pending 1234 approval" and
  /// "spending 4500 EGP this month" read their figures out of the "ending" in
  /// "pending" and "Spending".
  ///
  /// The captured digits are closed on the right by a not-a-digit guard, and the
  /// preposition is bound to the qualifier that licenses it, because the account
  /// nouns above made three further misreads reachable: "a/c 100012345678" and
  /// "account no. 12345678901" took the *first* four digits of a whole account
  /// number as the suffix, giving 1000 and 1234, and "account with 4500 points
  /// was credited" took a points balance through a "with" that no
  /// "ending"/"number" preceded. A wrong suffix is worse than none - it routes
  /// the import into a real but wrong account, where no suffix at all falls back
  /// to the first bank account.
  ///
  /// Two reads are known and deliberately left open. "card ending in 2026
  /// expires soon" yields 2026, an expiry year, because the bare "ending" arm
  /// legitimately matches it; closing it means dropping "in" from that arm,
  /// which would cost "atm ending in 1234", a worse trade. It costs nothing
  /// today because that wording classifies as unknown and so never reaches
  /// _extractCardSuffix. And "card 1234 5678 9012 3456" yields 1234, because the
  /// separator run includes spaces and so may stop between digit groups - a full
  /// card number reads as its own first group. Both predate the account nouns.
  static final cardSuffixPattern = RegExp(
    r'(?:(?:\b(?:master|visa|debit|credit)?card|\b(?:account|acct|a/c))'
    r'\s*(?:(?:ending|number|no\.?)\s*(?:with|in)?)?|\bending\s*(?:with|in)?)'
    r'\s*[#*x\s]*(\d{4})(?!\d)',
    caseSensitive: false,
  );

  /// Every currency token CIB writes beside a figure, as regex alternations.
  ///
  /// Kept in two tiers because the order they are tried in is load-bearing -
  /// see [orderedAmountPatterns] - and because two of the symbols are
  /// ambiguous:
  ///
  /// * `£` is sterling on its own and the second half of the Egyptian `E£`. The
  ///   lookbehind on it is what stops the foreign tier reading "E£ 250.00" as
  ///   GBP 250.00.
  /// * Three-letter codes occur inside ordinary words - `SAR` inside CAESAR,
  ///   `LE` inside SAMPLE - and a merchant name is routinely followed by a
  ///   figure. Every token is therefore preceded by a not-a-letter lookbehind,
  ///   so "CAESAR 500" names no amount. That guard matters more than it did
  ///   while EGP was the only tier: widening the vocabulary widens the false
  ///   positives there are to reject.
  ///
  /// A *trailing* boundary is deliberately absent. CIB writes "EGP1234.56" with
  /// no space, and there is no word boundary between `P` and `1`.
  static const egpTokens = r'EGP|LE|E£';
  static const foreignTokens = r'USD|EUR|GBP|SAR|AED|\$|€|(?<![A-Za-z])£';
  static const anyTokens = '$egpTokens|$foreignTokens';

  /// The token alternation as it is spliced into a pattern: guarded, and
  /// capturing so the caller can tell which currency matched.
  static String _token(String tokens) => '(?<![A-Za-z])($tokens)';

  /// Amounts tied to a transaction verb, tried before the generic tiers.
  ///
  /// A CIB message routinely names two or three amounts - what moved, what is
  /// left, and how much credit limit remains - and the generic patterns below
  /// take whichever comes first in the text. These do not parse sentence
  /// structure: they take the amount governed by the first verb that matches
  /// anywhere in the message, which `firstMatch` may well find in a different
  /// sentence than the transaction. The ordering is what makes the common case
  /// come out right, nothing more.
  ///
  /// The currency token is mandatory in all four, because a bare digit run
  /// beside a verb is more often a date, a time, a reference number or a
  /// percentage than an amount: "Purchase 884321 of EGP 625.40" booked the
  /// reference number as EGP 884321, and "An amount of 500 reward points has
  /// been credited" invented a EGP 500 inflow from nothing.
  ///
  /// The token used to say nothing about the currency - the caller hardcoded
  /// EGP whichever pattern matched. That is what booked a USD 60.00 charge as
  /// EGP 148,300.00: no pattern here could match a dollar amount, so the
  /// message fell through to the generic tier, which took the first EGP figure
  /// in the body - the card's available limit. The token is now captured and
  /// resolved through [currencyForToken], and the same four shapes are built a
  /// second time over [foreignTokens].
  static List<AmountPattern> _verbAnchoredPatternsFor(String tokens) {
    final token = _token(tokens);
    return [
      // Token, figure, then the verb - "EGP 1338.00 has been charged", "An
      // instalment of EGP 1000.00 was debited". Tried first because a message
      // whose amount precedes its verb would otherwise fall through to the
      // forward pattern below, which then anchors on a *later* verb and reports
      // that sentence's figure: a EGP 1000 instalment was read as the EGP 12000
      // purchase it was taken against. The verb must follow the figure
      // immediately, bar an auxiliary, or "balance is EGP 4500.00 after your
      // account was debited" would match the balance.
      //
      // Only past and perfect auxiliaries, never "is"/"are": those admit
      // habitual clauses, which describe a standing arrangement rather than an
      // event, and a standing arrangement quoted beside a real transaction was
      // being read as the transaction. "EGP 15.00 is charged monthly for SMS
      // alerts. Your card was charged for EGP 1338.00 at Instashop" booked
      // EGP 15.00.
      AmountPattern(
        RegExp(
          '$token'
          r'\s*([0-9,]+\.?\d*)\s+(?:has\s+been|have\s+been|was|were)\s+'
          r'(?:charged|debited|credited|withdrawn|transferred|deposited|refunded|reversed|settled|deducted|paid)\b',
          caseSensitive: false,
        ),
        tokenGroup: 1,
        figureGroup: 2,
      ),
      // Verb, then the figure - CIB's usual spelling, "was charged for EGP
      // 1338.00".
      AmountPattern(
        RegExp(
          r'(?:charged|debited|credited|withdraw(?:n|al)|transferred|deposited|refunded|reversed|settled|deducted|paid|purchase|payment)'
          r'\s*(?:of|for|with|by)?\s*'
          '$token'
          r'\s*([0-9,]+\.?\d*)',
          caseSensitive: false,
        ),
        tokenGroup: 1,
        figureGroup: 2,
      ),
      // "you spent EGP 300.00 at CARREFOUR" - an event, and the only form of
      // "spent" that names a transaction. The bare verb is deliberately absent
      // from the forward pattern above, because CIB also writes "you have spent
      // EGP 20000.00 of your monthly limit", a running total against the limit;
      // read as an amount it overstated a EGP 1338 charge fifteenfold. Requiring
      // the trailing "at"/"on" keeps the event and rejects the total, and mirrors
      // how purchasePatterns already distinguishes them. It also sits below the
      // forward pattern, which is belt to that brace rather than a second
      // independent guard: measured, a spend-to-date quoted ahead of a
      // forward-form charge stays correct under either the trailing-token
      // requirement or this position alone, and misreads the total as the amount
      // only if both are given up.
      AmountPattern(
        RegExp(
          r'spent\s*(?:of|for|with|by)?\s*'
          '$token'
          r'\s*([0-9,]+\.?\d*)\s+(?:at|on)\b',
          caseSensitive: false,
        ),
        tokenGroup: 1,
        figureGroup: 2,
      ),
      // "An amount of EGP 5000.00 has been credited ...". The figure precedes
      // its verb here and the verb is too far away for the reverse pattern's
      // auxiliary-only gap, so no pattern above reaches it.
      AmountPattern(
        RegExp(
          r'amount\s+of\s+'
          '$token'
          r'\s*([0-9,]+\.?\d*)',
          caseSensitive: false,
        ),
        tokenGroup: 1,
        figureGroup: 2,
      ),
    ];
  }

  /// The generic tier: a token beside a figure, with no verb to say the figure
  /// is the transaction. Reached only when no verb-anchored pattern matched, and
  /// blind to which of a message's several figures moved.
  ///
  /// Being blind is survivable only because the parser now refuses a figure the
  /// message itself labels as a balance or a limit - see
  /// `CibMessageParser._extractAmount`. Without that refusal this tier is the
  /// hole every wrong amount came through.
  static List<AmountPattern> _genericPatternsFor(String tokens) {
    final token = _token(tokens);
    return [
      // EGP 1,234.56 or EGP1234.56
      AmountPattern(
        RegExp('$token' r'\s*([0-9,]+\.?\d*)', caseSensitive: false),
        tokenGroup: 1,
        figureGroup: 2,
      ),
      // 1,234.56 EGP - the figure before its token, so the groups are the other
      // way round. This is why [AmountPattern] carries the positions rather than
      // fixing them by convention.
      AmountPattern(
        RegExp(r'([0-9,]+\.?\d*)\s*' '$token', caseSensitive: false),
        tokenGroup: 2,
        figureGroup: 1,
      ),
    ];
  }

  /// Verb-anchored amounts written in EGP.
  static final transactionAmountPatterns = _verbAnchoredPatternsFor(egpTokens);

  /// Verb-anchored amounts written in any other supported currency.
  static final foreignTransactionAmountPatterns =
      _verbAnchoredPatternsFor(foreignTokens);

  /// Generic EGP amounts.
  static final amountPatterns = _genericPatternsFor(egpTokens);

  /// Generic amounts in any other supported currency.
  static final foreignAmountPatterns = _genericPatternsFor(foreignTokens);

  /// Amounts named by a label rather than a currency token, so the currency is
  /// unknown and is read as EGP.
  static final untokenizedAmountPatterns = [
    // Amount: 1234.56
    AmountPattern(
      RegExp(r'(?:amount|amt)[:\s]+([0-9,]+\.?\d*)', caseSensitive: false),
      figureGroup: 1,
    ),
    // Debit/Credit of 1234.56
    AmountPattern(
      RegExp(r'(?:debit|credit)(?:ed)?\s+(?:of\s+)?([0-9,]+\.?\d*)',
          caseSensitive: false),
      figureGroup: 1,
    ),
  ];

  /// Every amount pattern in the order the parser tries them.
  ///
  /// EGP's verb-anchored tier comes before the foreign one on purpose. CIB
  /// settles a foreign charge in EGP and quotes the original alongside - "was
  /// charged for EGP 2910.00 (USD 60.00)" - and the EGP figure is the money
  /// that actually left the account. A verb-anchored EGP amount is therefore
  /// the better answer whenever the message offers one, and only a message that
  /// offers none should be read in a foreign currency.
  ///
  /// Both generic tiers come last, and the untokenized pair last of all: a
  /// pattern that cannot even see a currency is the weakest evidence there is.
  static final orderedAmountPatterns = [
    ...transactionAmountPatterns,
    ...foreignTransactionAmountPatterns,
    ...amountPatterns,
    ...foreignAmountPatterns,
    ...untokenizedAmountPatterns,
  ];

  /// The currency a matched token names.
  ///
  /// Lives beside the alternations above because it must list exactly the same
  /// tokens: one added to the regex and not to this switch resolves to the
  /// wrong currency, and one added here and not to the regex never matches.
  ///
  /// Null - a pattern that captured no token at all - and anything
  /// unrecognised are both EGP, which is the assumption the parser made for
  /// every token before foreign amounts were read at all.
  static Currency currencyForToken(String? token) {
    switch (token?.toUpperCase()) {
      case 'USD':
      case r'$':
        return Currency.usd;
      case 'EUR':
      case '€':
        return Currency.eur;
      case 'GBP':
      case '£':
        return Currency.gbp;
      case 'SAR':
        return Currency.sar;
      case 'AED':
        return Currency.aed;
      default:
        return Currency.egp;
    }
  }

  /// The balance the message reports after the transaction.
  ///
  /// The connector between the word and the figure is optional and varies:
  /// "Balance: EGP 8,000.00", "Avl Bal: EGP 18,450.00" and "Available balance
  /// is EGP 4500.00" all appear, and the last of those matched nothing while
  /// the connector was assumed to be punctuation.
  ///
  /// The noun group is closed by word boundaries on both sides, because the
  /// short "bal" alternative otherwise matched inside a longer word and read
  /// that word's neighbouring figure as the balance. "Your card was charged
  /// for EGP 100.00 at GLOBAL 500 STORE" reported a balance of EGP 500.00,
  /// taken out of the "BAL" in "GLOBAL" - a merchant's own name, on a message
  /// that states no balance at all. "HERBALIFE 250", "ANIMAL 300" and "GLOBAL
  /// VILLAGE 700" read the same way. The right-hand boundary is what rejects
  /// them; the left-hand one stops a noun being found inside a preceding word.
  ///
  /// Do not simplify the boundaries back out. All five real spellings named
  /// above still read with them in place - including the bare "Your balance is
  /// 4500" - and "Balance verification pending 1234 approval" and "Your
  /// balance is unavailable at the moment" correctly yield nothing.
  ///
  /// The currency token is captured, not merely tolerated, so a balance quoted
  /// in a foreign currency is stored as that currency instead of being relabelled
  /// EGP. It stays optional: CIB writes the bare "Your balance is 4500" too, and
  /// [currencyForToken] reads a missing token as EGP.
  static final balancePattern = RegExp(
    r'\b(?:available\s+balance|avl\s*bal(?:ance)?|balance|bal)\b'
    r'\s*(?:is|of|:)?\s*'
    '(?:$_guardedAnyToken)?'
    r'\s*([0-9,]+\.?\d*)',
    caseSensitive: false,
  );

  /// [anyTokens], guarded and capturing, for the two patterns below that treat
  /// the token as optional.
  static final String _guardedAnyToken = _token(anyTokens);

  /// The credit limit still available on a card.
  ///
  /// Kept apart from [balancePattern] on purpose: "Card available limit is EGP
  /// 77276.86" is not money the user holds, and storing it as the balance after
  /// the transaction would overstate every credit-card account by its whole
  /// limit.
  static final availableLimitPattern = RegExp(
    r'available\s+limit\s*(?:is|of|:)?\s*'
    '(?:$_guardedAnyToken)?'
    r'\s*([0-9,]+\.?\d*)',
    caseSensitive: false,
  );

  /// Any verb that means money actually moved.
  ///
  /// Used to keep the balance-inquiry check from acting as a catch-all: a
  /// message reporting a movement is never a balance notification, however
  /// prominently it quotes the balance afterwards.
  ///
  /// Deliberately wider than the verbs any classifier recognises - "settled",
  /// "deducted" and "paid" name movements no pattern in this file can parse.
  /// That is the point: this pattern decides only that a message is NOT a
  /// balance notification, and an unparseable movement must surface as an
  /// unrecognised format rather than be filed as a balance and dropped without
  /// trace.
  ///
  /// Every verb is word-bounded, because a noun ending in one of them would
  /// otherwise disqualify a genuine balance notice from being recognised as one
  /// - the same in-word matching that made "GLOBAL 500 STORE" report a balance
  /// in [balancePattern], read from the other direction.
  ///
  /// The list is exactly the movement verbs [transactionAmountPatterns] already
  /// parses an amount out of, which is the boundary that keeps it principled
  /// rather than open-ended: if a verb is enough to name the amount that moved,
  /// it is enough to prove the message is not a balance notice. "deducted" and
  /// "reversed" were measured missing - "EGP 50.00 has been deducted. Your
  /// balance is EGP 200.00" was still being filed as a balance notification and
  /// dropped, which is this check's own bug reappearing one verb along.
  ///
  /// The cost of a verb in this list is small by construction: a genuine
  /// balance notice that happens to use one reads as unknown instead of
  /// balanceInquiry, and both are non-financial and skipped. The cost of one
  /// missing is a real movement discarded in silence.
  static final transactionVerbPattern = RegExp(
    r'\b(?:charged|debited|credited|withdrawn|withdrawal|transferred|transfer|'
    r'purchase|deposited|spent|settled|deducted|reversed|paid)\b',
    caseSensitive: false,
  );

  /// The date - and, when present, the time - the bank says the transaction
  /// happened, e.g. "on 20/08/26  at 20:40". Day first, as CIB Egypt writes it.
  ///
  /// The "on" is required, and word-bounded, because a date in a CIB message is
  /// not always the transaction's: "Valid until 31/12/2025" in promotional copy
  /// and "due on 25/08/26" in an instalment notice both state real dates that
  /// belong to something else. The preposition is what separates the date the
  /// bank reports from those - it does not separate them perfectly, and the
  /// caller (CibMessageParser._extractTransactionDate) carries the guards for
  /// the readings it lets through.
  ///
  /// Both separators are accepted, and the day and month may be one digit,
  /// because CIB sends "on 19-08-26" and "on 5/3/26" as well as "on 20/08/26".
  /// The time is optional and separated by "at": a withdrawal notice states its
  /// date and no time, and requiring the time would have dated it from the
  /// import instead.
  ///
  /// Whether a reading is plausible is deliberately NOT decided here: this
  /// pattern happily matches "on 31/02/26" and "on 03/15/2025", and the caller
  /// rejects them. A regex that also had to reject them would be unreadable,
  /// and the interesting rejections - a rolled-over date, a future date - need
  /// the message's own timestamp to judge, which a pattern does not have.
  static final transactionDatePattern = RegExp(
    r'\bon\s+(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})(?:\s+at\s+(\d{1,2}):(\d{2}))?',
    caseSensitive: false,
  );

  /// The party a transaction is named after - "at Instashop", "to TALABAT".
  ///
  /// The capture is lazy and closed by a terminator list, because a merchant
  /// name is an open set: there is no pattern for "a shop's name", only for
  /// where one stops. "via" is a terminator alongside "on"/"dated"/"ref"
  /// because a channel is not a party: "credited ... from AHMED ALI via
  /// InstaPay" names a person and the rail the money travelled on, and only
  /// the person belongs in the transaction's name.
  ///
  /// Every terminator carries its own word boundary. Without them the closers
  /// matched inside the *following* word and cut a name short: "at ONA ONLINE"
  /// stopped at the "on" beginning "ONLINE" and stored "ONA", and "at CAFE
  /// REFRESH" stopped at the "ref" beginning "REFRESH" and stored "CAFE".
  ///
  /// The leading keyword is word-bounded too, because "at"/"from"/"to" also
  /// occur inside longer words, and an in-word occurrence *earlier* in the
  /// message wins `firstMatch` over the real one - taking a whole clause as
  /// the name. "Note that your card was charged for EGP 100.00 at CARREFOUR"
  /// anchored on the "at" in "that" and stored "your card was charged for EGP
  /// 100"; bounded, it reaches the real "at" and stores "CARREFOUR".
  ///
  /// "was" is a terminator because CIB does not always follow the merchant
  /// with a date or a full stop - sometimes a passive clause follows instead,
  /// and the lazy capture ran straight through it to end-of-string. "A
  /// purchase of EGP 100.00 at CARREFOUR was paid by your card ending 1234"
  /// stored the whole tail, "CARREFOUR was paid by your card ending 1234", as
  /// the merchant name; terminated, it stores "CARREFOUR".
  ///
  /// That run-on was invisible until recently: the rejected word-list version
  /// of CibMessageParser._cleanPartyName threw the capture away because it
  /// contained "card", so the symptom was a missing merchant rather than a
  /// wrong one. Remove this terminator and the failure returns as a whole
  /// clause stored as a name, not as a null.
  ///
  /// The measured cost is a merchant with the standalone word "was" in its
  /// name truncating - "THE WAS CAFE" stores as "THE" - which is accepted as
  /// implausible in a trading name. "and", "for", "is" and "has" are
  /// deliberately NOT terminators on this evidence: real names like "BATH AND
  /// BODY" and "CENTER FOR EYE CARE" make each of those expensive, and none
  /// has been measured.
  ///
  /// A capture that survives these still may not be a counterparty at all: on
  /// a message that names none, "credited to your card" is captured here and
  /// was stored as the merchant. Rejecting that is not a job the regex can do,
  /// and is done by CibMessageParser._cleanPartyName.
  ///
  /// The capture classes are ASCII-only, so an Arabic-script merchant ("at
  /// كارفور") yields no name and the transaction reads as its kind instead.
  /// Known, and recorded as a limitation rather than fixed here.
  static final merchantPatterns = [
    // At MERCHANT NAME
    RegExp(
      r"\b(?:at|from|to)\s+([A-Za-z0-9\s\-&'\.]+?)"
      r"(?:\s+on\b|\s+dated\b|\s+ref\b|\s+via\b|\s+was\b|\.|\s*$)",
      caseSensitive: false,
    ),
    // MERCHANT NAME purchase
    RegExp(r"([A-Za-z0-9\s\-\&\'\.]+?)\s+(?:purchase|payment|transaction)", caseSensitive: false),
  ];

  // Purchase indicators
  static final purchasePatterns = [
    RegExp(r'purchase', caseSensitive: false),
    RegExp(r'pos\s+(?:purchase|transaction|txn)', caseSensitive: false),
    RegExp(r'payment\s+(?:of|to)', caseSensitive: false),
    RegExp(r'spent\s+(?:at|on)', caseSensitive: false),
    RegExp(r'debited?\s+(?:for|at)', caseSensitive: false),
    // "card charged", "card was charged", "card ending 1234 was charged",
    // "card ending with#7956 was charged", "card xxxx1234 was debited",
    // "Mastercard was charged". The card number and auxiliary verb sit between
    // "card" and the verb in real CIB messages, so both are matched optionally
    // rather than assuming the two words are adjacent.
    //
    // The separator is spelled the same way as in [cardSuffixPattern] - a run of
    // #, *, x and spaces - because this entry had required spaces or asterisks,
    // so "ending with#7956 was charged", CIB's current wording whenever it omits
    // the preposition the auxiliary-verb pattern below needs, reached no pattern
    // at all and classified as unknown; and it had required the literal word
    // "ending", so "card xxxx1234 was debited" never matched either. Only the
    // separator and the brands mirror that pattern: the suffix one also accepts
    // "account", "acct", "a/c" and a bare "ending", which name no card and so
    // have no place in a purchase test. The two are not interchangeable.
    //
    // The brands are enumerated rather than matched as a general \w*card,
    // because the leading \b - which is what keeps "please discard charged
    // statements" from booking a purchase - also cut off every compound noun,
    // and "Your Mastercard was charged" is ordinary CIB wording. A general
    // \w*card would re-admit "discard".
    RegExp(
      r'\b(?:master|visa|debit|credit)?card\s*(?:ending|number|no\.?)?\s*(?:with|in)?\s*[#*x\s]*(?:\d{2,4}\s+)?'
      r'(?:was\s+|is\s+|has\s+been\s+)?(?:used|charged|debited)',
      caseSensitive: false,
    ),
    // "was charged for EGP 1338.00", "was debited with EGP 250.00" - CIB's
    // current wording. No older pattern reaches it: the account form has no
    // "card" for the card pattern to anchor on, and the card form writes
    // "ending with#7956", whose separator that pattern's digit run cannot
    // cross. Matching the verb with its auxiliary and preposition sidesteps
    // both - and requiring the auxiliary is what keeps "has not been charged"
    // in a decline notice from booking a purchase.
    RegExp(
      r'\b(?:was|is|has\s+been|have\s+been)\s+(?:charged|debited)\s+(?:for|with)\b',
      caseSensitive: false,
    ),
    // "you spent EGP 300.00 at CARREFOUR". The older `spent\s+(?:at|on)` entry
    // above assumes the two words are adjacent, but the amount always sits
    // between them, so it never fired on a real message: measured, this wording
    // matched nothing in this list and classified as unknown - and with a
    // balance in the body it was swallowed by the balance-inquiry catch-all, so
    // the miss was invisible rather than merely wrong.
    //
    // Naming the amount between the verb and the place is also what separates a
    // spend *event* from the running total CIB reports against a credit limit
    // ("you have spent EGP 20000.00 of your monthly limit"), which must not
    // become a transaction - the same distinction transactionAmountPatterns
    // draws for the amount, and the reason a trailing preposition is required
    // here too.
    //
    // That preposition is "at" and ONLY "at" - do not re-add "on". CIB sends
    // monthly spending summaries, and every phantom purchase measured came in
    // through "on": "you have spent EGP 5000.00 on shopping this month" booked
    // EGP 5000 that was never charged, "on your monthly limit" booked EGP 20000
    // - the same running total the "of" wording above correctly rejects, one
    // preposition away - and "spent EGP 300.00 on 19/08/26" booked a purchase
    // with no merchant at all. Dropping "on" closed all three and cost neither
    // real spend event ("at CARREFOUR", "at M&S HOME on 19/08/26").
    //
    // The cost, accepted deliberately: if CIB ever writes "spent EGP 300.00 on
    // TALABAT" for an online merchant, that charge is missed. Inventing a
    // charge is worse than missing one - a phantom EGP 5000 purchase corrupts
    // the month's totals and eats an envelope's budget, where a missed one
    // leaves the user where they already are. "at" is the standard merchant
    // preposition, and nothing measured suggests CIB uses "on" for a place.
    RegExp(
      r'spent\s+(?:EGP|LE|E£)\s*[0-9,]+\.?\d*\s+at\b',
      caseSensitive: false,
    ),
  ];

  // ATM patterns
  static final atmPatterns = [
    RegExp(r'atm\s+(?:withdrawal|w/d|wd)', caseSensitive: false),
    RegExp(r'cash\s+(?:withdrawal|w/d|wd)', caseSensitive: false),
    RegExp(r'withdrawn?\s+(?:from|at)\s+atm', caseSensitive: false),
    // A withdrawal the bank describes instead of naming: "was used at an ATM to
    // withdraw EGP 2000.00", "was debited at an ATM for EGP 1500.00". The three
    // entries above all require the literal phrase "ATM withdrawal", "cash
    // withdrawal" or "withdrawn from/at ATM", so these fell through to the
    // purchase check.
    //
    // Booking cash as a purchase is worse than a wrong label: an atmWithdrawal
    // is excluded from TransactionType.affectsEnvelopeSpending and a purchase is
    // not, so a EGP 2000 withdrawal silently consumed an envelope's budget.
    //
    // An event verb is required rather than a bare mention of an ATM, because
    // this check runs before the fee check: "an ATM fee of EGP 5.00 was charged"
    // and "your ATM card was charged at CARREFOUR" must not read as
    // withdrawals, and neither must a capability notice ("you can withdraw up to
    // EGP 5000 daily from any ATM"), which names no transaction at all.
    RegExp(r'\b(?:used|debited|charged)\b[^.]{0,40}?\bat\s+(?:an?\s+)?atm\b',
        caseSensitive: false),
    RegExp(r'\batm\b[^.]{0,40}?\bto\s+withdraw\b', caseSensitive: false),
  ];

  // Incoming transfer patterns
  static final incomingTransferPatterns = [
    RegExp(r'(?:credited|received|deposited)', caseSensitive: false),
    RegExp(r'transfer\s+(?:received|from)', caseSensitive: false),
    RegExp(r'incoming\s+transfer', caseSensitive: false),
    // "EGP 2000.00 was transferred from AHMED ALI to your account ending
    // with#1234": the mirror of the outgoing entry in
    // [outgoingTransferPatterns], and the same shape of gap. CIB writes an
    // arriving transfer with the same verb as a departing one and the
    // possessive on the other side - "to your account" rather than "from your
    // account" - and the entries above need "transfer from" as two adjacent
    // words, which "transferred from" is not. So this wording matched no
    // pattern at all: real money arriving read as unknown and was never
    // imported, the inflow twin of the outgoing transfer the user complained
    // about.
    //
    // "to your ... account" is the whole discrimination, exactly as "from your
    // account" is for the outgoing entry, and the two overlap by design on an
    // internal transfer between the user's own accounts. That message matches
    // both, outgoing is checked first, and the row is therefore booked against
    // the account the money left - which is the account the transaction belongs
    // to.
    //
    // The span between the two halves may not cross a full stop, and that is
    // load-bearing rather than tidiness. Measured with an unbounded span: "EGP
    // 1000.00 was transferred from your wallet to MOHAMED. A fee of EGP 10.00
    // was charged to your account" classified as an incoming transfer, because
    // the "to your account" of the *fee* sentence paired with the "transferred
    // from" of the transfer sentence - EGP 1000 leaving the account booked as
    // EGP 1000 arriving. The outgoing entry keeps its unbounded span because
    // its left half, "from your account", already settles the direction on its
    // own, so a "to" borrowed from a later clause cannot change the answer;
    // here the left half is "transferred from anyone" and settles nothing, so
    // the right half has to be about the same transfer.
    //
    // The cost is a decimal point inside the span: "transferred from AHMED ALI
    // amounting to EGP 2,000.00 to your account" is not matched. Accepted - a
    // missed inflow is recoverable where a reversed one is not - and it is the
    // same [^.] idiom atmPatterns uses for the same reason.
    RegExp(r'transferred\s+from\b[^.]*?\bto\s+your\s+(?:\w+\s+)?account\b',
        caseSensitive: false),
  ];

  // Outgoing transfer patterns
  static final outgoingTransferPatterns = [
    // A bare "Transfer to MOHAMED ..." heading its own clause: a label-style
    // notification, where the noun IS the event.
    //
    // The clause-initial requirement is what stops the same two words being
    // read as an instruction. Mid-sentence, a bare "transfer to" is a verb
    // governed by something else - almost always a modal in CIB's marketing
    // tail, "You may now transfer to your beneficiaries via the CIB app" - and
    // that tail is appended to messages about money *arriving*. Measured: with
    // the outgoing check moved above the incoming one (see
    // CibMessageParser.classify), the real incoming-transfer wording carrying
    // that tail classified as outgoingTransfer, booking a EGP 5000 credit as a
    // EGP 5000 debit. The same tail turned a deposit into a transfer out.
    //
    // Anchoring on the clause rather than blacklisting modals is deliberate: it
    // costs nothing on the label wording, and it holds for instructions this
    // list has never seen - "you may securely transfer to", "learn how to
    // transfer to" - where a word list would need extending each time. The
    // residual is marketing copy that puts the instruction in its own sentence
    // ("... . Transfer to your beneficiaries now!"), which stays outgoing here
    // and is caught, if at all, by promotionalPatterns.
    RegExp(r'(?:^|[.!?:;\n]\s*)transfer\s+(?:to|sent)', caseSensitive: false),
    RegExp(r'outgoing\s+transfer', caseSensitive: false),
    RegExp(r'(?:sent|transferred)\s+to', caseSensitive: false),
    // "An amount of EGP 1000.00 has been transferred from your account ending
    // with#1234 to MOHAMED": the money leaves *from* the user's account, and
    // the account clause sits between the verb and the recipient, so the pair
    // cannot be matched as two adjacent words. Without this the wording matched
    // no transfer pattern at all, fell into the balance-inquiry catch-all
    // because it quotes a balance, and was discarded as non-financial - a
    // transfer out that never appeared in the app.
    //
    // "from your account" is the whole discrimination, and it is what keeps the
    // incoming wording out: CIB writes an arriving transfer as "transferred
    // from AHMED ALI to your account", the same verb with the possessive on the
    // other side. Matching a bare "transferred from" would read every incoming
    // transfer as money leaving - an inflow booked as an outflow, the bug class
    // this plan exists to close.
    //
    // [\s\S]*? spans the account clause lazily rather than \s\S-free character
    // classes, because what sits between the account and the recipient is
    // open-ended - "ending with#1234", a date, a reference - and the recipient
    // is only ever found by looking for the "to" that introduces it.
    // The account noun takes one optional qualifier, because CIB names the
    // account as often as it says "account": measured, "transferred from your
    // salary account to your savings account" - a transfer between two of the
    // user's own accounts - matched neither this pattern, which required "from
    // your account" adjacently, nor any incoming one, so an internal transfer
    // was not imported at all. One word only, not \w*: a wider gap would let
    // "transferred from your account, and separately your card was charged at
    // ..." reach a "to" belonging to a different clause.
    RegExp(r'transferred\s+from\s+your\s+(?:\w+\s+)?account[\s\S]*?\bto\b',
        caseSensitive: false),
  ];

  // Salary patterns
  static final salaryPatterns = [
    // "salary" alone is not enough: it names the account as often as the
    // payment, and Egyptian banks label the account that way. Matching it there
    // classified a debit *from* a salary account as income - measured, "your
    // salary account ending with#1234 was debited with EGP 250.00 at TALABAT"
    // booked +250 for a purchase of 250, because the salary check precedes the
    // purchase check and reordering cannot help: a real credit and an
    // account-named debit both contain the word.
    //
    // The lookahead declines only the reading where "salary" is followed by the
    // account noun, so a message naming both the account and the payment ("your
    // salary account has been credited with your salary of EGP 20000.00") still
    // matches on the second mention.
    RegExp(r'\bsalary\b(?!\s+(?:account|acct|a/c|card))', caseSensitive: false),
    RegExp(r'payroll', caseSensitive: false),
    RegExp(r'monthly\s+(?:salary|pay)', caseSensitive: false),
  ];

  // Refund patterns
  static final refundPatterns = [
    RegExp(r'refund', caseSensitive: false),
    RegExp(r'reversal', caseSensitive: false),
    RegExp(r'credit\s+(?:back|return)', caseSensitive: false),
  ];

  // Fee patterns
  static final feePatterns = [
    RegExp(r'(?:annual|monthly|service|atm|sms)\s+fee', caseSensitive: false),
    RegExp(r'fee\s+(?:charged|deducted|debited)', caseSensitive: false),
    RegExp(r'charges?\s+(?:of|for)', caseSensitive: false),
  ];

  /// The other person in a transfer: the sender of an incoming one, the
  /// recipient of an outgoing one.
  ///
  /// "via" terminates a name: "from AHMED ALI via InstaPay" names a person and
  /// the rail the money travelled on, and only the person belongs in the
  /// transaction's name. Without it every InstaPay transfer - CIB's usual
  /// wording for one - was named "AHMED ALI via InstaPay", so the same payer
  /// on two rails read as two different people.
  ///
  /// The leading keyword and every terminator are word-bounded, for the same
  /// reason as in [merchantPatterns]. Here the keyword mattered most: "Your
  /// Auto payment of EGP 100.00 was transferred to MOHAMED" anchored on the
  /// "to" ending "Auto" and named the transfer "payment of EGP 100", because
  /// the capture class admits digits and spaces and so ran on until the full
  /// stop inside the amount. Bounded, it names MOHAMED.
  ///
  /// As there, a capture surviving the regex may still be the user's own side
  /// of the sentence rather than a counterparty - "credited to your account
  /// ending 5678" - which CibMessageParser._cleanPartyName rejects.
  static final senderPatterns = [
    RegExp(r'\bfrom\s+([A-Za-z0-9\s\-\.]+?)(?:\s+via\b|\s+to\b|\s+on\b|\.|\s*$)', caseSensitive: false),
  ];

  static final recipientPatterns = [
    RegExp(r'\bto\s+([A-Za-z0-9\s\-\.]+?)(?:\s+via\b|\s+on\b|\s+ref\b|\.|\s*$)', caseSensitive: false),
  ];

  // Promotional/marketing patterns
  static final promotionalPatterns = [
    RegExp(r'offer', caseSensitive: false),
    RegExp(r'discount', caseSensitive: false),
    RegExp(r'promo(?:tion)?', caseSensitive: false),
    RegExp(r'free\s+(?:gift|trial)', caseSensitive: false),
    RegExp(r'(?:click|visit|call)\s+(?:here|now|us)', caseSensitive: false),
    RegExp(r'limited\s+time', caseSensitive: false),
    RegExp(r'exclusive', caseSensitive: false),
    RegExp(r'hurry', caseSensitive: false),
    // Marketing copy frequently contains transaction words such as
    // "purchase", so these markers must be recognised here to stop
    // promotional messages being booked as phantom transactions.
    RegExp(r'cash\s?back', caseSensitive: false),
    RegExp(r'\bt&c\b', caseSensitive: false),
    RegExp(r'terms\s+(?:and|&)\s+conditions', caseSensitive: false),
    RegExp(r'valid\s+(?:until|till|through)', caseSensitive: false),
    RegExp(r'earn\s+(?:points|rewards|miles)', caseSensitive: false),
  ];

  // OTP/security patterns
  static final otpPattern = RegExp(
    r'(?:otp|code|pin)[:\s]+(\d{4,8})',
    caseSensitive: false,
  );

  // Service notification patterns
  static final servicePatterns = [
    RegExp(r'(?:app|system)\s+(?:update|maintenance)', caseSensitive: false),
    RegExp(r'branch\s+(?:hours|closed)', caseSensitive: false),
    RegExp(r'reminder', caseSensitive: false),
    RegExp(r'survey', caseSensitive: false),
  ];
}

/// An amount pattern, and where in a match its answer sits.
///
/// The generic tier writes the figure both before and after its currency token,
/// so the group numbers differ from pattern to pattern and cannot be fixed by
/// convention. Carrying them beside the pattern is what lets the parser read
/// every tier through one loop.
///
/// [tokenGroup] is 0 for a pattern that names no currency at all;
/// `CibPatterns.currencyForToken` reads that as EGP.
class AmountPattern {
  const AmountPattern(
    this.pattern, {
    required this.figureGroup,
    this.tokenGroup = 0,
  });

  final RegExp pattern;

  /// The group holding the digits of the amount.
  final int figureGroup;

  /// The group holding the currency token, or 0 when the pattern has none.
  final int tokenGroup;

  /// The currency [match] names, defaulting to EGP.
  Currency currencyOf(RegExpMatch match) {
    if (tokenGroup == 0) return Currency.egp;
    return CibPatterns.currencyForToken(match.group(tokenGroup));
  }
}
