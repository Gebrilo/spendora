import 'package:flutter/material.dart';

/// Icon names an envelope can use, in the order shown in the picker.
///
/// Envelopes persist an icon *name* rather than a code point so the stored
/// value stays stable across Flutter versions and is readable in the database.
const List<String> envelopeIconNames = [
  'shopping_cart',
  'local_gas_station',
  'restaurant',
  'local_cafe',
  'receipt_long',
  'home',
  'bolt',
  'directions_car',
  'directions_bus',
  'family_restroom',
  'local_hospital',
  'local_pharmacy',
  'school',
  'shopping_bag',
  'movie',
  'sports_esports',
  'fitness_center',
  'pets',
  'card_giftcard',
  'phone_iphone',
  'wifi',
  'savings',
  'warning',
  'account_balance_wallet',
];

const Map<String, IconData> _envelopeIcons = {
  'shopping_cart': Icons.shopping_cart,
  'local_gas_station': Icons.local_gas_station,
  'restaurant': Icons.restaurant,
  'local_cafe': Icons.local_cafe,
  'receipt_long': Icons.receipt_long,
  'home': Icons.home,
  'bolt': Icons.bolt,
  'directions_car': Icons.directions_car,
  'directions_bus': Icons.directions_bus,
  'family_restroom': Icons.family_restroom,
  'local_hospital': Icons.local_hospital,
  'local_pharmacy': Icons.local_pharmacy,
  'school': Icons.school,
  'shopping_bag': Icons.shopping_bag,
  'movie': Icons.movie,
  'sports_esports': Icons.sports_esports,
  'fitness_center': Icons.fitness_center,
  'pets': Icons.pets,
  'card_giftcard': Icons.card_giftcard,
  'phone_iphone': Icons.phone_iphone,
  'wifi': Icons.wifi,
  'savings': Icons.savings,
  'warning': Icons.warning,
  'account_balance_wallet': Icons.account_balance_wallet,
};

/// Resolves a stored envelope icon name to an [IconData].
///
/// Unknown names fall back to a generic wallet icon so a value written by a
/// newer build never renders as a missing glyph.
IconData envelopeIconData(String iconName) =>
    _envelopeIcons[iconName] ?? Icons.account_balance_wallet;
