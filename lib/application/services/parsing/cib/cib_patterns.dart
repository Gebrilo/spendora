/// Regex patterns for parsing CIB bank messages.
///
/// These patterns are designed to match various CIB message formats
/// including variations in capitalization, punctuation, and formatting.
abstract class CibPatterns {
  // Card identification
  static final cibCardPattern = RegExp(
    r'card\s*(?:ending\s*)?(?:in\s*)?\*{0,4}(\d{4})',
    caseSensitive: false,
  );

  static final cardSuffixPattern = RegExp(
    r'(?:card|ending|xxxx)\s*[*x]*(\d{4})',
    caseSensitive: false,
  );

  // Amount patterns - various formats
  static final amountPatterns = [
    // EGP 1,234.56 or EGP1234.56
    RegExp(r'(?:EGP|LE|E£)\s*([0-9,]+\.?\d*)', caseSensitive: false),
    // 1,234.56 EGP
    RegExp(r'([0-9,]+\.?\d*)\s*(?:EGP|LE|E£)', caseSensitive: false),
    // Amount: 1234.56
    RegExp(r'(?:amount|amt)[:\s]+([0-9,]+\.?\d*)', caseSensitive: false),
    // Debit/Credit of 1234.56
    RegExp(r'(?:debit|credit)(?:ed)?\s+(?:of\s+)?([0-9,]+\.?\d*)', caseSensitive: false),
  ];

  // Balance pattern
  static final balancePattern = RegExp(
    r'(?:balance|bal|avl\s*bal)[:\s]+(?:EGP\s*)?([0-9,]+\.?\d*)',
    caseSensitive: false,
  );

  // Merchant patterns
  static final merchantPatterns = [
    // At MERCHANT NAME
    RegExp(r"(?:at|from|to)\s+([A-Za-z0-9\s\-&\'\.]+?)(?:\s+on|\s+dated|\s+ref|\.|\s*$)", caseSensitive: false),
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
    // "card charged", "card was charged", "card ending 1234 was charged".
    // The card number and auxiliary verb sit between "card" and the verb in
    // real CIB messages, so both are matched optionally rather than assuming
    // the two words are adjacent.
    RegExp(
      r'card\s+(?:ending\s*\**\s*\d{2,4}\s+)?(?:was\s+|is\s+|has\s+been\s+)?(?:used|charged|debited)',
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
  ];

  // ATM patterns
  static final atmPatterns = [
    RegExp(r'atm\s+(?:withdrawal|w/d|wd)', caseSensitive: false),
    RegExp(r'cash\s+(?:withdrawal|w/d|wd)', caseSensitive: false),
    RegExp(r'withdrawn?\s+(?:from|at)\s+atm', caseSensitive: false),
  ];

  // Incoming transfer patterns
  static final incomingTransferPatterns = [
    RegExp(r'(?:credited|received|deposited)', caseSensitive: false),
    RegExp(r'transfer\s+(?:received|from)', caseSensitive: false),
    RegExp(r'incoming\s+transfer', caseSensitive: false),
  ];

  // Outgoing transfer patterns
  static final outgoingTransferPatterns = [
    RegExp(r'transfer\s+(?:to|sent)', caseSensitive: false),
    RegExp(r'outgoing\s+transfer', caseSensitive: false),
    RegExp(r'(?:sent|transferred)\s+to', caseSensitive: false),
  ];

  // Salary patterns
  static final salaryPatterns = [
    RegExp(r'salary', caseSensitive: false),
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

  // Sender/recipient patterns
  static final senderPatterns = [
    RegExp(r'from\s+([A-Za-z0-9\s\-\.]+?)(?:\s+to|\s+on|\.|\s*$)', caseSensitive: false),
  ];

  static final recipientPatterns = [
    RegExp(r'to\s+([A-Za-z0-9\s\-\.]+?)(?:\s+on|\s+ref|\.|\s*$)', caseSensitive: false),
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
