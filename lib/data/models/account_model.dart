import '../../domain/entities/account.dart';
import '../../domain/enums/account_class.dart';
import '../../domain/enums/account_type.dart';
import '../../domain/enums/currency.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';

/// Database model for Account entity.
class AccountModel {
  final String id;
  final String name;
  final String type;
  final String? institution;
  final int currentBalanceMinor;

  /// Mirrors `accounts.opening_balance_minor`. See [Account.openingBalance] for
  /// why it is stored alongside the current balance rather than derived from it.
  final int openingBalanceMinor;

  /// Mirrors `accounts.account_class`, nullable here and not in SQLite.
  ///
  /// The column is `NOT NULL DEFAULT 'asset'`, but this field reads null for
  /// the row shapes that never went through it: a map assembled in a test, or
  /// one read from a database whose v8 migration has not run. Null is what
  /// [toEntity] needs in order to fall back rather than guess — see
  /// [AccountClass.tryFromWireName].
  final String? accountClass;

  /// Mirrors `accounts.credit_limit_minor`, which is deliberately currency-less.
  ///
  /// The limit is denominated in the account's own currency and nothing else;
  /// `Account`'s constructor asserts the two agree, so there is no second
  /// currency for this column to store and no pair that could drift apart.
  final int? creditLimitMinor;

  /// Mirrors `accounts.opening_balance_date`. Null means "beginning of time" —
  /// see [Account.openingBalanceDate] for why that is the safe reading.
  final String? openingBalanceDate;
  final String currency;
  final String? maskedCardDigits;
  final int isActive;
  final int displayOrder;
  final String createdAt;
  final String updatedAt;

  const AccountModel({
    required this.id,
    required this.name,
    required this.type,
    this.institution,
    required this.currentBalanceMinor,
    required this.openingBalanceMinor,
    this.accountClass,
    this.creditLimitMinor,
    this.openingBalanceDate,
    required this.currency,
    this.maskedCardDigits,
    required this.isActive,
    required this.displayOrder,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Creates from database map.
  factory AccountModel.fromMap(Map<String, dynamic> map) {
    return AccountModel(
      id: map['id'] as String,
      name: map['name'] as String,
      type: map['type'] as String,
      institution: map['institution'] as String?,
      currentBalanceMinor: map['current_balance_minor'] as int,
      openingBalanceMinor: map['opening_balance_minor'] as int,
      accountClass: map['account_class'] as String?,
      creditLimitMinor: map['credit_limit_minor'] as int?,
      openingBalanceDate: map['opening_balance_date'] as String?,
      currency: map['currency'] as String,
      maskedCardDigits: map['masked_card_digits'] as String?,
      isActive: map['is_active'] as int,
      displayOrder: map['display_order'] as int,
      createdAt: map['created_at'] as String,
      updatedAt: map['updated_at'] as String,
    );
  }

  /// Creates from domain entity.
  factory AccountModel.fromEntity(Account entity) {
    return AccountModel(
      id: entity.id.value,
      name: entity.name,
      type: entity.type.name,
      institution: entity.institution,
      currentBalanceMinor: entity.currentBalance.minorUnits,
      openingBalanceMinor: entity.openingBalance.minorUnits,
      accountClass: entity.accountClass.wireName,
      // Only the amount crosses; the currency is the account's. See
      // [creditLimitMinor].
      creditLimitMinor: entity.creditLimit?.minorUnits,
      openingBalanceDate: entity.openingBalanceDate?.toIso8601String(),
      currency: entity.currency.code,
      maskedCardDigits: entity.maskedCardDigits,
      isActive: entity.isActive ? 1 : 0,
      displayOrder: entity.displayOrder,
      createdAt: entity.createdAt.toIso8601String(),
      updatedAt: entity.updatedAt.toIso8601String(),
    );
  }

  /// Converts to database map.
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'type': type,
      'institution': institution,
      'current_balance_minor': currentBalanceMinor,
      'opening_balance_minor': openingBalanceMinor,
      'account_class': accountClass,
      'credit_limit_minor': creditLimitMinor,
      'opening_balance_date': openingBalanceDate,
      'currency': currency,
      'masked_card_digits': maskedCardDigits,
      'is_active': isActive,
      'display_order': displayOrder,
      'created_at': createdAt,
      'updated_at': updatedAt,
    };
  }

  /// Converts to domain entity.
  Account toEntity() {
    final currencyEnum = Currency.fromCode(currency) ?? Currency.egp;
    // Hoisted out of the constructor call below because the class fallback
    // needs it: `defaultFor` is what a null or unreadable `account_class`
    // resolves to.
    final typeEnum = AccountType.values.firstWhere(
      (t) => t.name == type,
      orElse: () => AccountType.other,
    );
    final limitMinor = creditLimitMinor;
    return Account(
      id: AccountId(id),
      name: name,
      type: typeEnum,
      institution: institution,
      currentBalance: Money.fromMinor(currentBalanceMinor, currencyEnum),
      // A stored class wins; only null-or-unreadable falls back to the type's
      // default. Choosing one source over the other either way round is a bug
      // — see [AccountClass.tryFromWireName].
      accountClass: AccountClass.tryFromWireName(accountClass) ??
          AccountClass.defaultFor(typeEnum),
      creditLimit:
          limitMinor == null ? null : Money.fromMinor(limitMinor, currencyEnum),
      openingBalance: Money.fromMinor(openingBalanceMinor, currencyEnum),
      openingBalanceDate: openingBalanceDate == null
          ? null
          : DateTime.parse(openingBalanceDate!),
      currency: currencyEnum,
      maskedCardDigits: maskedCardDigits,
      isActive: isActive == 1,
      displayOrder: displayOrder,
      createdAt: DateTime.parse(createdAt),
      updatedAt: DateTime.parse(updatedAt),
    );
  }
}
