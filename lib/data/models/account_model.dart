import '../../domain/entities/account.dart';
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
    return Account(
      id: AccountId(id),
      name: name,
      type: AccountType.values.firstWhere(
        (t) => t.name == type,
        orElse: () => AccountType.other,
      ),
      institution: institution,
      currentBalance: Money.fromMinor(currentBalanceMinor, currencyEnum),
      openingBalance: Money.fromMinor(openingBalanceMinor, currencyEnum),
      currency: currencyEnum,
      maskedCardDigits: maskedCardDigits,
      isActive: isActive == 1,
      displayOrder: displayOrder,
      createdAt: DateTime.parse(createdAt),
      updatedAt: DateTime.parse(updatedAt),
    );
  }
}
