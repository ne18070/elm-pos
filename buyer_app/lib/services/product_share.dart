import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../config.dart';
import '../utils/format.dart';
import 'crash_reporting.dart';

/// Partage d'un produit (photo + description + lien de la boutique) par la feuille de
/// partage du téléphone : Statut / discussion WhatsApp, Facebook, Instagram, TikTok…
///
/// La photo est jointe comme FICHIER (et non comme lien) : c'est ce qui permet de la
/// publier en Statut WhatsApp ou en story, le texte devenant la légende. Sans photo
/// (ou si elle ne se télécharge pas), seul le texte est partagé.
class ProductShare {
  ProductShare._();

  /// Lien public de la boutique (`/boutique/<ref>`) : le slug quand on l'a, sinon l'id
  static String boutiqueUrl(String ref) => '${AppConfig.siteUrl}/boutique/${Uri.encodeComponent(ref)}';

  /// Texte du partage — `*…*` = gras sur WhatsApp, sans effet ailleurs.
  static String buildText({
    required String name,
    required double price,
    required String currency,
    required String shopName,
    required String shopUrl,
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
      ..write(shopUrl);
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
    String? description,
    String? imageUrl,
  }) async {
    final text = buildText(
      name: name,
      price: price,
      currency: currency,
      shopName: shopName,
      shopUrl: shopUrl,
      description: description,
    );
    final box = context.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    final messenger = ScaffoldMessenger.maybeOf(context);

    // Le téléchargement de la photo peut prendre quelques secondes en 3G
    messenger?.showSnackBar(
      const SnackBar(content: Text('Préparation du partage…'), duration: Duration(seconds: 2)),
    );
    final image = await _downloadImage(productId, imageUrl);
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

  static Future<XFile?> _downloadImage(String productId, String? imageUrl) async {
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
      final mime = ext == 'jpg' ? 'image/jpeg' : 'image/$ext';
      final dir = await getTemporaryDirectory();
      // Nom fixe par produit : un nouveau partage écrase le précédent (pas d'accumulation)
      final file = File('${dir.path}/partage-$productId.$ext');
      await file.writeAsBytes(response.bodyBytes, flush: true);
      return XFile(file.path, mimeType: mime);
    } catch (_) {
      // Hors ligne, lien cassé… : on partage au moins le texte
      return null;
    }
  }
}
