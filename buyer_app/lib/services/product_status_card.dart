import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Visuel 1080 × 1920 (format 9:16 des Statuts WhatsApp et des stories) d'un produit :
/// nom de la boutique, photo, prix, nom, début de la description et lien de la boutique.
///
/// Dessiné directement sur un Canvas (pas de widget hors écran) : fonctionne depuis
/// n'importe quel écran, sans rien afficher. Les zones recouvertes par WhatsApp (barre
/// de progression en haut, « Répondre » en bas) restent vides.
class ProductStatusCard {
  ProductStatusCard._();

  static const width = 1080.0;
  static const height = 1920.0;

  /// PNG du visuel. [photo] : octets de la photo du produit (null → [placeholderIcon]) ;
  /// avec [photoIsLogo], c'est le logo de l'établissement (prestation) : affiché entier,
  /// avec une marge, au lieu d'être recadré. [detail] : ligne sous le nom (durée…).
  /// [logo] : octets du logo ELM (assets/logo.png), facultatif.
  static Future<Uint8List> render({
    required String name,
    required String priceText,
    required String shopName,
    required String shopUrl,
    String? description,
    String? detail,
    String callToAction = 'Commandez en ligne',
    Uint8List? photo,
    bool photoIsLogo = false,
    IconData placeholderIcon = Icons.shopping_bag_outlined,
    Uint8List? logo,
    String? fontFamily,
  }) async {
    final photoImage = await _decode(photo, maxSide: 1400);
    final logoImage = await _decode(logo, maxSide: 200);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, width, height));
    TextStyle style(double size, Color color, [FontWeight weight = FontWeight.w400]) => TextStyle(
          fontFamily: fontFamily,
          fontSize: size,
          color: color,
          fontWeight: weight,
          height: 1.2,
        );

    // Fond : dégradé marine du logo + halo bleu derrière la photo
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, width, height),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(0, height),
          const [ElmColors.navy, ElmColors.navyDeep],
        ),
    );
    canvas.drawCircle(
      const Offset(width / 2, 760),
      620,
      Paint()
        ..shader = ui.Gradient.radial(
          const Offset(width / 2, 760),
          620,
          [ElmColors.blue.withValues(alpha: 0.35), ElmColors.blue.withValues(alpha: 0)],
        ),
    );

    // Boutique (sous la barre de progression du Statut)
    _text(canvas, shopName.trim().toUpperCase(), style(44, Colors.white, FontWeight.w800),
        top: 210, maxLines: 1, letterSpacing: 3);

    // Photo : carte blanche arrondie, photo recadrée au centre
    const photoRect = Rect.fromLTWH(110, 320, 860, 860);
    canvas.drawRRect(
      RRect.fromRectAndRadius(photoRect.shift(const Offset(0, 18)), const Radius.circular(56)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.30)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 30),
    );
    final photoRRect = RRect.fromRectAndRadius(photoRect, const Radius.circular(56));
    canvas.drawRRect(photoRRect, Paint()..color = ElmColors.paper);
    if (photoImage != null && photoIsLogo) {
      paintImage(
        canvas: canvas,
        rect: photoRect.deflate(150),
        image: photoImage,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
      );
    } else if (photoImage != null) {
      final inner = photoRRect.deflate(14);
      canvas.save();
      canvas.clipRRect(inner);
      paintImage(
        canvas: canvas,
        rect: inner.outerRect,
        image: photoImage,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
      );
      canvas.restore();
    } else {
      canvas.drawRRect(photoRRect.deflate(14), Paint()..color = ElmColors.mist);
      _text(
        canvas,
        String.fromCharCode(placeholderIcon.codePoint),
        TextStyle(
          fontFamily: placeholderIcon.fontFamily,
          package: placeholderIcon.fontPackage,
          fontSize: 300,
          color: ElmColors.inkMuted.withValues(alpha: 0.5),
        ),
        top: photoRect.center.dy - 150,
        maxLines: 1,
      );
    }

    // Prix : pastille jaune « soleil » à cheval sur le bas de la photo
    final pricePainter = _painter(priceText, style(76, ElmColors.ink, FontWeight.w900),
        maxWidth: width - 240, maxLines: 1);
    final pillWidth = pricePainter.width + 112;
    final pillRect = Rect.fromCenter(
      center: Offset(width / 2, photoRect.bottom),
      width: pillWidth,
      height: pricePainter.height + 44,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(pillRect, Radius.circular(pillRect.height / 2)),
      Paint()..color = ElmColors.sun,
    );
    pricePainter
      ..paint(canvas, Offset(pillRect.left + 56, pillRect.top + 22))
      ..dispose();

    // Nom puis début de la description
    var y = pillRect.bottom + 56;
    y += _text(canvas, name.trim(), style(64, Colors.white, FontWeight.w800), top: y, maxLines: 2);
    if ((detail ?? '').trim().isNotEmpty) {
      y += 16;
      y += _text(canvas, detail!.trim(), style(40, ElmColors.blueSoft, FontWeight.w700), top: y, maxLines: 1);
    }
    final details = (description ?? '').trim().replaceAll(RegExp(r'\s+'), ' ');
    // Description : autant de lignes (2 max) qu'il en tient avant le pied de page
    const footerTop = 1600.0;
    const detailsLine = 38 * 1.2;
    final detailsLines = math.min(2, ((footerTop - 40 - (y + 20)) / detailsLine).floor());
    if (details.isNotEmpty && detailsLines > 0) {
      _text(canvas, details, style(38, Colors.white.withValues(alpha: 0.75)), top: y + 20, maxLines: detailsLines);
    }

    // Lien de la boutique (lisible, à recopier) puis signature ELM, au-dessus de « Répondre »
    _text(canvas, callToAction, style(36, Colors.white.withValues(alpha: 0.7)), top: footerTop, maxLines: 1);
    _text(canvas, _displayUrl(shopUrl), style(42, ElmColors.sun, FontWeight.w700), top: footerTop + 50, maxLines: 1);

    const logoSize = 64.0;
    final brand = _painter('ELM Boutique', style(36, Colors.white, FontWeight.w700), maxWidth: width, maxLines: 1);
    final rowWidth = (logoImage != null ? logoSize + 18 : 0) + brand.width;
    var x = (width - rowWidth) / 2;
    const rowTop = 1745.0;
    if (logoImage != null) {
      // Logo marine sur fond transparent : posé sur une pastille blanche pour rester lisible
      final logoRect = Rect.fromLTWH(x, rowTop, logoSize, logoSize);
      canvas.drawRRect(RRect.fromRectAndRadius(logoRect, const Radius.circular(16)), Paint()..color = ElmColors.paper);
      paintImage(canvas: canvas, rect: logoRect.deflate(6), image: logoImage, fit: BoxFit.contain);
      x += logoSize + 18;
    }
    brand
      ..paint(canvas, Offset(x, rowTop + (logoSize - brand.height) / 2))
      ..dispose();

    final image = await recorder.endRecording().toImage(width.toInt(), height.toInt());
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      image.dispose();
      photoImage?.dispose();
      logoImage?.dispose();
    }
  }

  /// `https://www.elm-app.click/boutique/x` → `elm-app.click/boutique/x`
  static String _displayUrl(String url) => url.replaceFirst(RegExp(r'^https?://(www\.)?'), '');

  static Future<ui.Image?> _decode(Uint8List? bytes, {required int maxSide}) async {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      // Taille réduite au décodage : une photo de 12 Mpx ne doit pas saturer la mémoire
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final scale = math.min(1.0, maxSide / math.max(descriptor.width, descriptor.height));
      final codec = await descriptor.instantiateCodec(
        targetWidth: (descriptor.width * scale).round(),
        targetHeight: (descriptor.height * scale).round(),
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
      return frame.image;
    } catch (_) {
      return null; // format non pris en charge : visuel sans photo
    }
  }

  static TextPainter _painter(String text, TextStyle style,
      {required double maxWidth, required int maxLines, double letterSpacing = 0}) {
    return TextPainter(
      text: TextSpan(text: text, style: style.copyWith(letterSpacing: letterSpacing)),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
  }

  /// Texte centré, marges de 90 px ; renvoie la hauteur occupée.
  static double _text(Canvas canvas, String text, TextStyle style,
      {required double top, required int maxLines, double letterSpacing = 0}) {
    const margin = 90.0;
    final painter = _painter(text, style,
        maxWidth: width - 2 * margin, maxLines: maxLines, letterSpacing: letterSpacing);
    painter.paint(canvas, Offset((width - painter.width) / 2, top));
    final h = painter.height;
    painter.dispose();
    return h;
  }
}
