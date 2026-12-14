import 'partner_models.dart';

/// Recherche de « Mes livraisons » : nom du client (sans tenir compte des accents ni
/// des majuscules), numéro du client, ou référence de la commande.
///
/// Les commandes « À prendre » n'ont pas le numéro du client : par numéro, elles
/// sont cherchées côté serveur ([isPhone], livreur_claimable_orders, migration 207).
class LivreurSearch {
  const LivreurSearch(this.query);

  final String query;

  /// Chiffres de la recherche (« 77 123 45 67 » → « 771234567 »)
  String get digits => query.replaceAll(RegExp(r'\D'), '');

  String get _text => _fold(query.trim());

  bool get isEmpty => _text.isEmpty;

  /// Assez de chiffres pour chercher par numéro parmi les commandes à prendre
  bool get isPhone => digits.length >= minPhoneDigits;

  static const minPhoneDigits = 7;

  /// Commande attribuée ou livrée : nom, numéro (3 chiffres suffisent) ou référence
  bool matchesOrder(PartnerOrder order) =>
      isEmpty ||
      _fold(order.customerName ?? '').contains(_text) ||
      (digits.length >= 3 &&
          [order.customerPhone, order.customerPhone2]
              .any((p) => (p ?? '').replaceAll(RegExp(r'\D'), '').contains(digits))) ||
      _fold(order.reference).contains(_text);

  /// Commande à prendre : par nom seulement (le numéro passe par le serveur)
  bool matchesClaimable(ClaimableOrder order) => isEmpty || _fold(order.customerName ?? '').contains(_text);

  static const _accents = {
    'à': 'a', 'â': 'a', 'ä': 'a', 'á': 'a',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
    'î': 'i', 'ï': 'i', 'í': 'i',
    'ô': 'o', 'ö': 'o', 'ó': 'o',
    'ù': 'u', 'û': 'u', 'ü': 'u', 'ú': 'u',
    'ç': 'c', 'ñ': 'n',
  };

  static String _fold(String value) {
    final lower = value.toLowerCase();
    final buffer = StringBuffer();
    for (final char in lower.split('')) {
      buffer.write(_accents[char] ?? char);
    }
    return buffer.toString();
  }
}
