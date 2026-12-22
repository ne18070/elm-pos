import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../config.dart';
import '../utils/format.dart';
import 'analytics.dart';
import 'crash_reporting.dart';
import 'product_status_card.dart';

enum ShareKind { product, service }

/// Ce qui est partagé : un produit de la boutique ou une prestation (services).
class ShareItem {
  const ShareItem._({
    required this.kind,
    required this.id,
    required this.name,
    required this.priceText,
    this.pricePrefix,
    required this.shopName,
    required this.shopUrl,
    required this.link,
    this.description,
    this.detail,
    this.imageUrl,
  });

  /// [ref] : référence publique de la boutique (slug ou id)
  factory ShareItem.product({
    required String ref,
    required String id,
    required String name,
    required double price,
    required String currency,
    required String shopName,
    String? description,
    String? imageUrl,
    bool priceFrom = false,
  }) =>
      ShareItem._(
        kind: ShareKind.product,
        id: id,
        name: name,
        priceText: formatCurrency(price, currency),
        pricePrefix: priceFrom ? 'À partir de' : null,
        shopName: shopName,
        shopUrl: ProductShare.boutiqueUrl(ref),
        link: ProductShare.productUrl(ref, id),
        description: description,
        imageUrl: imageUrl,
      );

  /// Les prestations n'ont pas de photo : le visuel montre le logo de l'établissement.
  /// Prix à 0 = « Prix sur devis » (comme dans l'espace partenaire).
  factory ShareItem.service({
    required String ref,
    required String id,
    required String name,
    required double price,
    required String currency,
    required String shopName,
    String? durationLabel,
    String? description,
    String? logoUrl,
  }) =>
      ShareItem._(
        kind: ShareKind.service,
        id: id,
        name: name,
        priceText: price > 0 ? formatCurrency(price, currency) : 'Prix sur devis',
        shopName: shopName,
        shopUrl: ProductShare.servicesUrl(ref),
        link: ProductShare.serviceUrl(ref, id),
        description: description,
        detail: (durationLabel ?? '').isEmpty ? null : 'Durée : $durationLabel',
        imageUrl: logoUrl,
      );

  final ShareKind kind;
  final String id;
  final String name;
  final String priceText;

  /// « À partir de » : produit à options de prix différents ([priceText] = la moins chère)
  final String? pricePrefix;

  /// Prix complet, pour le texte : « À partir de 6 000 FCFA »
  String get fullPriceText => pricePrefix == null ? priceText : '$pricePrefix $priceText';
  final String shopName;

  /// Lien court de l'établissement, affiché sur le visuel (facile à recopier)
  final String shopUrl;

  /// Lien direct (cliquable) de la légende : ouvre la fiche du produit / de la prestation
  final String link;
  final String? description;

  /// Ligne sous le prix (ex. « Durée : 1 h 30 »)
  final String? detail;
  final String? imageUrl;

  bool get isService => kind == ShareKind.service;
}

/// Partage d'un produit ou d'une prestation par la feuille de partage du téléphone :
/// Statut / discussion WhatsApp, Facebook, Instagram, TikTok…
///
/// Un visuel 9:16 (ProductStatusCard) est joint comme FICHIER (et non comme lien) :
/// c'est ce qui permet de le publier en Statut WhatsApp ou en story, le texte devenant
/// la légende. Si le visuel échoue, la photo brute du produit est jointe ; à défaut,
/// seul le texte est partagé.
class ProductShare {
  ProductShare._();

  /// Lien public de la boutique (`/boutique/<ref>`) : le slug quand on l'a, sinon l'id
  static String boutiqueUrl(String ref) => '${AppConfig.siteUrl}/boutique/${Uri.encodeComponent(ref)}';

  /// Page des prestations (`/services/<ref>`)
  static String servicesUrl(String ref) => '${AppConfig.siteUrl}/services/${Uri.encodeComponent(ref)}';

  /// Lien direct du produit : la boutique s'ouvre sur sa fiche, dans l'app (App Links /
  /// Universal Links, préfixe /boutique/ déjà déclaré) comme sur le web
  static String productUrl(String ref, String productId) =>
      '${boutiqueUrl(ref)}?$productLinkParam=${Uri.encodeComponent(productId)}';

  /// Lien direct d'une prestation (préfixe /services/ déjà déclaré pour l'app)
  static String serviceUrl(String ref, String serviceId) =>
      '${servicesUrl(ref)}?$serviceLinkParam=${Uri.encodeComponent(serviceId)}';

  /// Légende du visuel : le nom, le prix et la description sont déjà sur l'image, et
  /// la légende la recouvre dans le Statut — seulement l'invitation et le lien direct.
  /// WhatsApp ne sait pas cacher un lien derrière un mot : l'adresse suit « ici ».
  static String buildCaption(ShareItem item) =>
      '${item.isService ? 'Faites votre demande ici' : 'Commandez ici'} 👉 ${item.link}';

  /// Texte complet, quand aucun visuel n'a pu être dessiné (photo brute ou rien) :
  /// `*…*` = gras sur WhatsApp, sans effet ailleurs.
  static String buildText(ShareItem item) {
    final buffer = StringBuffer()
      ..writeln('*${item.name.trim()}*')
      ..writeln(item.detail == null ? item.fullPriceText : '${item.fullPriceText} · ${item.detail}');
    final details = _shorten(item.description);
    if (details.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(details);
    }
    buffer
      ..writeln()
      ..writeln(item.isService ? 'Proposé par ${item.shopName.trim()}' : 'Disponible chez ${item.shopName.trim()}')
      ..write(buildCaption(item));
    return buffer.toString();
  }

  /// Légendes de Statut WhatsApp limitées à ~700 caractères : on coupe la description
  static String _shorten(String? description, [int max = 400]) {
    final text = (description ?? '').trim();
    if (text.length <= max) return text;
    final cut = text.substring(0, max);
    final lastSpace = cut.lastIndexOf(' ');
    return '${(lastSpace > max * 0.6 ? cut.substring(0, lastSpace) : cut).trimRight()}…';
  }

  /// Ouvre la feuille de partage. [context] : celui du bouton touché (iPad : la feuille
  /// s'y ancre, sinon le partage échoue).
  ///
  /// false : feuille fermée sans partager, ou partage impossible. true sinon — y compris
  /// quand le téléphone ne dit pas ce qui a été choisi (ShareResultStatus.unavailable).
  /// [source] : d'où vient le partage, pour la mesure d'usage (Analytics)
  static Future<bool> share(BuildContext context, ShareItem item, {required ShareSource source}) async {
    final box = context.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    final messenger = ScaffoldMessenger.maybeOf(context);

    // Téléchargement de la photo + dessin du visuel : quelques secondes en 3G
    messenger?.showSnackBar(
      const SnackBar(content: Text('Préparation du visuel…'), duration: Duration(seconds: 3)),
    );
    final image = await _buildImage(item);
    messenger?.hideCurrentSnackBar();
    // Visuel dessiné : il porte déjà nom, prix et description — légende courte
    final text = image != null && image.isCard ? buildCaption(item) : buildText(item);

    try {
      final result = await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: item.name.trim(),
          files: image == null ? null : [image.file],
          sharePositionOrigin: origin,
        ),
      );
      final shared = result.status != ShareResultStatus.dismissed;
      if (shared) Analytics.offerShared(service: item.kind == ShareKind.service, source: source);
      return shared;
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'product_share');
      messenger?.showSnackBar(
        const SnackBar(content: Text('Le partage n’a pas pu s’ouvrir. Réessayez.')),
      );
      return false;
    }
  }

  /// Visuel 9:16 ([isCard]) ; à défaut la photo brute (produits) ; à défaut rien (texte seul).
  static Future<({XFile file, bool isCard})?> _buildImage(ShareItem item) async {
    final photo = await _download(item.imageUrl);
    Directory dir;
    try {
      dir = await getTemporaryDirectory();
    } catch (_) {
      return null;
    }
    try {
      // Police Archivo de l'app (google_fonts) : attendre qu'elle soit chargée,
      // sinon le visuel sortirait avec la police système
      String? fontFamily;
      try {
        fontFamily = GoogleFonts.archivo().fontFamily;
        await GoogleFonts.pendingFonts().timeout(const Duration(seconds: 3));
      } catch (_) {}
      final png = await ProductStatusCard.render(
        name: item.name,
        priceText: item.priceText,
        pricePrefix: item.pricePrefix,
        shopName: item.shopName,
        shopUrl: item.shopUrl,
        description: item.description,
        detail: item.detail,
        photo: photo?.bytes,
        // Logo de l'établissement (prestations) : entier, centré, jamais recadré
        photoIsLogo: item.isService,
        placeholderIcon: item.isService ? Icons.handyman_outlined : Icons.shopping_bag_outlined,
        fontFamily: fontFamily,
      );
      // Nom fixe par élément : un nouveau partage écrase le précédent (pas d'accumulation)
      final file = File('${dir.path}/statut-${item.id}.png');
      await file.writeAsBytes(png, flush: true);
      return (file: XFile(file.path, mimeType: 'image/png'), isCard: true);
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'product_status_card');
    }
    // Partager le logo seul n'aurait pas de sens : texte seul pour une prestation
    if (photo == null || item.isService) return null;
    try {
      final file = File('${dir.path}/partage-${item.id}.${photo.ext}');
      await file.writeAsBytes(photo.bytes, flush: true);
      return (
        file: XFile(file.path, mimeType: photo.ext == 'jpg' ? 'image/jpeg' : 'image/${photo.ext}'),
        isCard: false,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<({Uint8List bytes, String ext})?> _download(String? imageUrl) async {
    final url = (imageUrl ?? '').trim();
    if (url.isEmpty) return null;
    try {
      final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      final type = response.headers['content-type'] ?? '';
      final ext = type.contains('png')
          ? 'png'
          : type.contains('webp')
              ? 'webp'
              : 'jpg';
      return (bytes: response.bodyBytes, ext: ext);
    } catch (_) {
      // Hors ligne, lien cassé… : visuel sans photo
      return null;
    }
  }
}
