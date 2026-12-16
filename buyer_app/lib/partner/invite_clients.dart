import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import 'partner_models.dart';

/// « Inviter mes clients » : la boutique retrouve ses clients dans les contacts
/// du téléphone et les invite par WhatsApp. Les contacts ne quittent JAMAIS le
/// téléphone : la boutique télécharge les numéros des clients déjà liés à elle
/// dans l'appli (client_app_links, lisibles par ses membres) et la comparaison
/// se fait ici.

/// Même règle que `public.normalize_phone` (migration 178) : chiffres seuls,
/// « 00 » international retiré, numéro sénégalais à 9 chiffres préfixé de 221.
/// null si le numéro est vide.
String? normalizePhone(String raw) {
  var digits = raw.replaceAll(RegExp(r'\D'), '');
  digits = digits.replaceFirst(RegExp(r'^00'), '');
  if (digits.isEmpty) return null;
  if (digits.length == 9 && RegExp(r'^[37]').hasMatch(digits)) return '221$digits';
  return digits;
}

/// Numéro d'un contact, indicatif compris, à comparer aux clients liés et à
/// ouvrir dans WhatsApp (wa.me) ; null s'il n'est pas joignable sans risque.
/// Un numéro en format national (0 en tête) n'a pas d'indicatif : seul un mobile
/// sénégalais (0 + 9 chiffres en 7 ou 3) est reconnu. Les autres, et les numéros
/// trop courts pour porter un indicatif, sont écartés : wa.me/221… ou wa.me/<8
/// chiffres> enverrait l'invitation à un inconnu.
String? inviteNumber(String raw) {
  var normalized = normalizePhone(raw);
  if (normalized == null) return null;
  if (normalized.startsWith('0')) {
    final national = normalized.substring(1);
    if (!RegExp(r'^[37]\d{8}$').hasMatch(national)) return null;
    normalized = '221$national';
  }
  return normalized.length >= minInviteDigits ? normalized : null;
}

/// Indicatif + numéro national : 10 chiffres au moins
const minInviteDigits = 10;

/// Lien public principal de la boutique : la vitrine produits, ou le catalogue
/// de prestations d'un établissement de services seul (comme « Ma boutique »)
String shopPublicUrl(PartnerBusiness business) => business.sellsProducts
    ? '${AppConfig.siteUrl}/boutique/${business.publicRef}'
    : '${AppConfig.siteUrl}/services/${business.publicRef}';

enum InviteStatus { inApp, invited, toInvite }

/// Un contact du téléphone, fusionné par numéro (un même numéro enregistré
/// deux fois n'apparaît qu'une fois)
class InviteContact {
  const InviteContact({
    required this.name,
    required this.phone,
    required this.normalized,
    required this.status,
    this.invitedAt,
  });

  final String name;

  /// Numéro tel qu'enregistré dans le téléphone (affiché)
  final String phone;

  /// Numéro avec indicatif ([inviteNumber]) : comparaison et lien WhatsApp
  final String normalized;
  final InviteStatus status;
  final DateTime? invitedAt;

  String get firstName {
    final first = name.trim().split(RegExp(r'\s+')).first;
    // Un contact sans nom porte son numéro : pas de « Bonjour +221… »
    return RegExp(r'\d').hasMatch(first) ? '' : first;
  }
}

/// Liste à afficher : un contact par numéro joignable ([inviteNumber]), trié
/// par nom. Un contact déjà client dans l'appli sur l'un de ses numéros est
/// « dans l'appli » ; sinon on retient son premier numéro pas encore pris par un
/// autre contact (« Fatou » et « Fatou perso » partagent un numéro : le second
/// garde son autre numéro).
List<InviteContact> buildInviteList(
  Iterable<({String name, List<String> phones})> contacts, {
  required Set<String> inApp,
  required Map<String, DateTime> invited,
}) {
  final byNumber = <String, InviteContact>{};
  for (final contact in contacts) {
    final numbers = <({String raw, String normalized})>[];
    for (final raw in contact.phones) {
      final normalized = inviteNumber(raw);
      if (normalized == null) continue;
      if (numbers.any((n) => n.normalized == normalized)) continue;
      numbers.add((raw: raw.trim(), normalized: normalized));
    }
    if (numbers.isEmpty) continue;
    final linked = numbers.where((n) => inApp.contains(n.normalized)).firstOrNull;
    // Déjà client dans l'appli et déjà affiché sous ce numéro : rien à inviter
    if (linked != null && byNumber.containsKey(linked.normalized)) continue;
    final chosen = linked ?? numbers.where((n) => !byNumber.containsKey(n.normalized)).firstOrNull;
    if (chosen == null) continue;
    final name = contact.name.trim().isEmpty ? chosen.raw : contact.name.trim();
    final invitedAt = invited[chosen.normalized];
    byNumber[chosen.normalized] = InviteContact(
      name: name,
      phone: chosen.raw,
      normalized: chosen.normalized,
      status: linked != null
          ? InviteStatus.inApp
          : invitedAt != null
              ? InviteStatus.invited
              : InviteStatus.toInvite,
      invitedAt: invitedAt,
    );
  }
  final list = byNumber.values.toList()
    ..sort((a, b) => foldForSearch(a.name).compareTo(foldForSearch(b.name)));
  return list;
}

/// Minuscules sans accents : « Élodie » se trouve en tapant « elo »
String foldForSearch(String text) {
  const from = 'àâäáãåçéèêëíìîïñóòôöõúùûüýÿœæ';
  const to = 'aaaaaaceeeeiiiinooooouuuuyyoa';
  final lower = text.toLowerCase();
  final buffer = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    final index = from.indexOf(char);
    buffer.write(index >= 0 ? to[index] : char);
  }
  return buffer.toString();
}

bool inviteContactMatches(InviteContact contact, String query) {
  final q = query.trim();
  if (q.isEmpty) return true;
  final digits = q.replaceAll(RegExp(r'\D'), '');
  if (digits.length >= 3 && contact.normalized.contains(digits)) return true;
  return foldForSearch(contact.name).contains(foldForSearch(q));
}

/// Message d'invitation (WhatsApp) : la boutique, ce qu'on y fait, son lien
String clientInviteMessage({
  required String firstName,
  required String shopName,
  required String link,
  required bool sellsProducts,
}) {
  final hello = firstName.trim().isEmpty ? 'Bonjour 👋' : 'Bonjour ${firstName.trim()} 👋';
  final what = sellsProducts
      ? 'commandez en ligne et suivez vos commandes depuis votre téléphone'
      : 'faites vos demandes et suivez-les depuis votre téléphone';
  return '$hello\n'
      '${shopName.trim()} est sur ELM Boutique : $what.\n'
      '👉 $link';
}

/// Invitations déjà envoyées depuis ce téléphone, par boutique (numéro
/// normalisé → date). Gardées sur le téléphone seulement.
class InviteHistory {
  InviteHistory._();

  static String _key(String businessId) => 'partner_invited_contacts_$businessId';

  static Future<Map<String, DateTime>> load(String businessId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(businessId));
    if (raw == null) return {};
    try {
      final map = jsonDecode(raw) as Map;
      return {
        for (final entry in map.entries)
          if (DateTime.tryParse('${entry.value}') != null) '${entry.key}': DateTime.parse('${entry.value}'),
      };
    } on FormatException {
      return {};
    }
  }

  static Future<void> markInvited(String businessId, String normalized) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await load(businessId);
    current[normalized] = DateTime.now();
    await prefs.setString(
      _key(businessId),
      jsonEncode({for (final e in current.entries) e.key: e.value.toIso8601String()}),
    );
  }
}
