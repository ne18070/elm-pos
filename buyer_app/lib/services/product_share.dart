import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../config.dart';
import '../utils/format.dart';
import 'crash_reporting.dart';
import 'product_status_card.dart';

/// Partage d'un produit (photo + description + lien de la boutique) par la feuille de
/// partage du téléphone : Statut / discussion WhatsApp, Facebook, Instagram, TikTok…
///
/// Un visuel 9:16 (ProductStatusCard : photo, prix, nom, lien) est joint comme FICHIER
/// (et non comme lien) : c'est ce qui permet de le publier en Statut WhatsApp ou en
/// story, le texte devenant la légende. Si le visuel échoue, la photo brute est jointe ;
/// sans photo non plus, seul le texte est partagé.
class ProductShare {
  ProductShare._();

  /// Lien public de la boutique (`/boutique/<ref>`) : le slug quand on l'a, sinon l'id
  static String boutiqueUrl(String ref) => '${AppConfig.siteUrl}/boutique/${Uri.encodeComponent(ref)}';

  /// Lien direct du produit : la boutique s'ouvre sur sa fiche, dans l'app (App Links /
  /// Universal Links, préfixe /boutique/ déjà déclaré) comme sur le web
  static String productUrl(String ref, String productId) =>
      '${boutiqueUrl(ref)}?$productLinkParam=${Uri.encodeComponent(productId)}';

  /// Texte du partage — `*…*` = gras sur WhatsApp, sans effet ailleurs.
  static String buildText({
    required String name,
    required double price,
    required String currency,
    required String shopName,
    required String link,
    String? description,
  }) {
    final buffer = StringBuffer()
      ..writeln('*${name.trim()}*')
      ..writeln(formatCurrency(price, currency));
    final details = _shorten(description);
    if (details.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(details);
    }
    buffer
      ..writeln()
      ..writeln('Disponible chez ${shopName.trim()} — commandez en ligne :')
      ..write(link);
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

  /// Ouvre la feuille de partage. [origin] : widget d'où part le partage (iPad : la
  /// feuille s'y ancre, sinon le partage échoue).
  static Future<void> share(
    BuildContext context, {
    required String productId,
    required String name,
    required double price,
    required String currency,
    required String shopName,
    required String shopUrl,
    required String productUrl,
    String? description,
    String? imageUrl,
  }) async {
    // Légende : lien direct du produit (cliquable) ; le visuel affiche le lien court de
    // la boutique, plus facile à recopier
    final text = buildText(
      name: name,
      price: price,
      currency: currency,
      shopName: shopName,
      link: productUrl,
      description: description,
    );
    final box = context.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    final messenger = ScaffoldMessenger.maybeOf(context);

    // Téléchargement de la photo + dessin du visuel : quelques secondes en 3G
    messenger?.showSnackBar(
      const SnackBar(content: Text('Préparation du visuel…'), duration: Duration(seconds: 3)),
    );
    final image = await _buildImage(
      productId: productId,
      name: name,
      price: price,
      currency: currency,
      shopName: shopName,
      shopUrl: shopUrl,
      description: description,
      imageUrl: imageUrl,
    );
    messenger?.hideCurrentSnackBar();

    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: name.trim(),
          files: image == null ? null : [image],
          sharePositionOrigin: origin,
        ),
      );
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'product_share');
      messenger?.showSnackBar(
        const SnackBar(content: Text('Le partage n’a pas pu s’ouvrir. Réessayez.')),
      );
    }
  }

  /// Visuel 9:16 (ProductStatusCard) ; à défaut la photo brute ; à défaut rien (texte seul).
  static Future<XFile?> _buildImage({
    required String productId,
    required String name,
    required double price,
    required String currency,
    required String shopName,
    required String shopUrl,
    String? description,
    String? imageUrl,
  }) async {
    final photo = await _download(imageUrl);
    Directory dir;
    try {
      dir = await getTemporaryDirectory();
    } catch (_) {
      return null;
    }
    try {
      Uint8List? logo;
      try {
        logo = (await rootBundle.load('assets/logo.png')).buffer.asUint8List();
      } catch (_) {}
      // Police Archivo de l'app (google_fonts) : attendre qu'elle soit chargée,
      // sinon le visuel sortirait avec la police système
      String? fontFamily;
      try {
        fontFamily = GoogleFonts.archivo().fontFamily;
        await GoogleFonts.pendingFonts().timeout(const Duration(seconds: 3));
      } catch (_) {}
      final png = await ProductStatusCard.render(
        name: name,
        price: price,
        currency: currency,
        shopName: shopName,
        shopUrl: shopUrl,
        description: description,
        photo: photo?.bytes,
        logo: logo,
        fontFamily: fontFamily,
      );
      // Nom fixe par produit : un nouveau partage écrase le précédent (pas d'accumulation)
      final file = File('${dir.path}/statut-$productId.png');
      await file.writeAsBytes(png, flush: true);
      return XFile(file.path, mimeType: 'image/png');
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'product_status_card');
    }
    if (photo == null) return null;
    try {
      final file = File('${dir.path}/partage-$productId.${photo.ext}');
      await file.writeAsBytes(photo.bytes, flush: true);
      return XFile(file.path, mimeType: photo.ext == 'jpg' ? 'image/jpeg' : 'image/${photo.ext}');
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
