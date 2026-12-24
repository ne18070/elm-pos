import '../models/directory.dart';

// Formatage et parsing — alignés sur renderer/lib/utils.ts et renderer/lib/boutique-routes.ts.

const _currencyLabels = {'XOF': 'FCFA', 'XAF': 'FCFA'};
const _currencyDecimals = {'XOF': 0, 'XAF': 0, 'JPY': 0, 'MRU': 0};

/// « FCFA » pour XOF / XAF, sinon le code de la devise
String currencyLabel(String currency) => _currencyLabels[currency] ?? currency;

/// « 12 500 FCFA » — même rendu que formatCurrency (Intl fr-FR) côté web.
String formatCurrency(num amount, [String currency = 'XOF']) {
  final decimals = _currencyDecimals[currency] ?? 2;
  final label = currencyLabel(currency);
  final fixed = amount.abs().toStringAsFixed(decimals);
  final parts = fixed.split('.');
  final digits = parts[0];
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write('\u202F');
    grouped.write(digits[i]);
  }
  final sign = amount < 0 ? '-' : '';
  final decimalPart = parts.length > 1 ? ',${parts[1]}' : '';
  return '$sign$grouped$decimalPart\u00A0$label';
}

class LinkTarget {
  const LinkTarget(this.ref, this.kind, {this.itemId});

  final String ref;
  final VisitKind kind;

  /// Lien direct `…/boutique/<ref>?produit=<id>` ou `…/services/<ref>?prestation=<id>` :
  /// fiche du produit / de la prestation ouverte à l'arrivée
  final String? itemId;

  String? get productId => kind == VisitKind.boutique ? itemId : null;
  String? get serviceId => kind == VisitKind.service ? itemId : null;
}

/// Paramètres des liens directs — mêmes noms que PRODUCT_PARAM / SERVICE_PARAM
/// (renderer/lib/boutique-routes.ts)
const productLinkParam = 'produit';
const serviceLinkParam = 'prestation';

String? _itemIdOf(String link, String param) {
  final match = RegExp('[?&]$param=([0-9a-fA-F-]{36})(?:[&#]|\$)').firstMatch(link);
  final id = match?.group(1);
  return id != null && isUuid(id) ? id.toLowerCase() : null;
}

/// Lien partagé (`…/boutique/<ref>` ou `…/services/<ref>`) ou code saisi (→ boutique).
LinkTarget? parseBusinessLink(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  final fromLink = RegExp(r'/(boutique|services)/([^/?#\s]+)').firstMatch(trimmed);
  if (fromLink != null) {
    final kind = fromLink.group(1) == 'services' ? VisitKind.service : VisitKind.boutique;
    final itemId = _itemIdOf(trimmed, kind == VisitKind.service ? serviceLinkParam : productLinkParam);
    try {
      return LinkTarget(Uri.decodeComponent(fromLink.group(2)!), kind, itemId: itemId);
    } on ArgumentError {
      return LinkTarget(fromLink.group(2)!, kind, itemId: itemId);
    }
  }
  return RegExp(r'^[\w-]+$').hasMatch(trimmed) ? LinkTarget(trimmed, VisitKind.boutique) : null;
}

/// Référence seule (rétro-compatibilité).
String? parseBoutiqueRef(String input) => parseBusinessLink(input)?.ref;

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  caseSensitive: false,
);

bool isUuid(String value) => _uuid.hasMatch(value);

const _diacritics = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a',
  'ç': 'c',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
  'ñ': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
  'ý': 'y', 'ÿ': 'y',
  'œ': 'oe', 'æ': 'ae',
};

/// Même règle que slugifyBusinessName (services/supabase/public-business-ref.ts).
String slugify(String name) {
  final lower = name.toLowerCase();
  final ascii = StringBuffer();
  for (final char in lower.split('')) {
    ascii.write(_diacritics[char] ?? char);
  }
  return ascii
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
}

/// Montant saisi (« 1 500 », « 1500,50 ») ; null si ce n'est pas un nombre
double? parseAmount(String text) =>
    double.tryParse(text.replaceAll(RegExp(r'[\s\u202F\u00A0]'), '').replaceAll(',', '.'));

/// Montant dans un champ de saisie : sans décimales inutiles, vide si null
String amountInput(double? value) =>
    value == null ? '' : (value == value.roundToDouble() ? value.toStringAsFixed(0) : '$value');

/// « Livraison : 1 500 FCFA, gratuite dès 20 000 FCFA » ; null si rien n'est réglé
String? deliveryFeeLabel(double? fee, double? freeFrom, String currency) {
  final free = freeFrom == null ? null : 'gratuite dès ${formatCurrency(freeFrom, currency)}';
  if (fee == null) return free == null ? null : 'Livraison $free';
  if (fee <= 0) return 'Livraison gratuite';
  return ['Livraison : ${formatCurrency(fee, currency)}', if (free != null) free].join(', ');
}

String digitsOnly(String value) => value.replaceAll(RegExp(r'[^0-9]'), '');

String shortOrderId(String id) => (id.length >= 8 ? id.substring(0, 8) : id).toUpperCase();

/// Jeton d'un lien de suivi (`…/track/<jeton>`), sinon null.
String? parseTrackingToken(String input) {
  final match = RegExp(r'/track/([A-Za-z0-9_-]{16,})').firstMatch(input.trim());
  return match?.group(1);
}

/// « 14/10/2026 à 09:05 »
String formatDateTime(DateTime date) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(date.day)}/${two(date.month)}/${date.year} à ${two(date.hour)}:${two(date.minute)}';
}

/// Ajoute +221 à un numéro sénégalais saisi sans indicatif (9 chiffres en 7 ou 3,
/// même règle que public.normalize_phone) : « 77 123 45 67 » → « +221771234567 ».
/// Un numéro d'un autre pays est laissé tel quel : son indicatif ne se devine pas
/// (07 08 09 10 11 est un mobile ivoirien, pas un numéro sénégalais avec un 0).
String withCountryCode(String phone) {
  final text = phone.trim();
  if (text.startsWith('+')) return text;
  // Deux numéros dans le même champ, texte… : rien à deviner
  if (!RegExp(r'^[\d\s().-]+$').hasMatch(text)) return text;
  final digits = digitsOnly(text);
  if (digits.startsWith('00')) return '+${digits.substring(2)}';
  if (RegExp(r'^[37]\d{8}$').hasMatch(digits)) return '+221$digits';
  if (RegExp(r'^221[37]\d{8}$').hasMatch(digits)) return '+$digits';
  return text;
}

/// Numéro donné en exemple dans les champs (« Ex : 77 123 45 67 ») : les robots
/// de test des stores le recopient, et chaque installation créait un compte
/// client sur ce numéro. Refusé partout où l'on saisit son propre numéro.
const examplePhoneMessage = 'C’est le numéro d’exemple : indiquez un vrai numéro.';

bool isExamplePhone(String phone) => digitsOnly(withCountryCode(phone)) == '221771234567';

/// [examplePhoneMessage] si [phone] est le numéro d'exemple, sinon null
String? examplePhoneError(String? phone) => isExamplePhone(phone ?? '') ? examplePhoneMessage : null;

/// Numéro reçu du serveur : indicatif ajouté ([withCountryCode]), null s'il est vide
String? phoneOrNull(String? phone) => (phone ?? '').trim().isEmpty ? null : withCountryCode(phone!);

/// Distance à vol d'oiseau : « à moins de 100 m », « à 450 m », « à 1,2 km », « à 23 km »
String distanceLabel(int meters) {
  if (meters < 100) return 'à moins de 100 m';
  if (meters < 975) return 'à ${(meters / 50).round() * 50} m';
  final km = meters / 1000;
  return 'à ${km < 9.95 ? km.toStringAsFixed(1).replaceAll('.', ',').replaceAll(',0', '') : km.round()} km';
}

/// Numéro pour wa.me : chiffres seuls, indicatif 221 ajouté à un numéro local
/// (même règle que normalizeWhatsAppPhone côté web).
String whatsAppNumber(String phone) {
  var n = phone.replaceAll(RegExp(r'[^\d+]'), '');
  if (n.startsWith('0') && !n.startsWith('00')) n = '221${n.substring(1)}';
  if (RegExp(r'^[37]\d{8}$').hasMatch(n)) n = '221$n';
  return n.replaceFirst(RegExp(r'^\+'), '');
}

/// Ce que fait un établissement : ses catégories les plus fournies d'abord (à égalité,
/// ordre alphabétique), au plus [max] — même règle que l'annuaire (migration 180).
List<String> topCategoryNames(Iterable<String?> names, {int max = 3}) {
  final counts = <String, int>{};
  for (final raw in names) {
    final name = raw?.trim() ?? '';
    if (name.isNotEmpty) counts[name] = (counts[name] ?? 0) + 1;
  }
  final sorted = counts.keys.toList()
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : a.toLowerCase().compareTo(b.toLowerCase());
    });
  return sorted.take(max).toList();
}
