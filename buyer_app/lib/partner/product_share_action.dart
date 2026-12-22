import 'package:flutter/widgets.dart';

import '../services/analytics.dart';
import '../services/product_share.dart';
import 'partner_models.dart';

/// Partage d'un produit de l'espace partenaire : visuel + description + lien direct du
/// produit (sur le lien public de « Ma boutique »), vers le Statut WhatsApp ou un réseau social.
/// false : rien n'a été partagé (feuille fermée).
Future<bool> shareProductOf(
  BuildContext buttonContext,
  PartnerBusiness business,
  PartnerProduct product, {
  required ShareSource source,
}) =>
    ProductShare.share(
      source: source,
      buttonContext,
      ShareItem.product(
        ref: business.publicRef,
        id: product.id,
        name: product.name,
        price: product.fromPrice,
        priceFrom: product.priceVaries,
        currency: business.currency,
        shopName: business.name,
        description: product.description,
        imageUrl: product.imageUrl,
      ),
    );

/// Partage d'une prestation : visuel (logo de l'établissement), prix ou « sur devis »,
/// durée, description et lien direct de la prestation (`/services/<ref>?prestation=<id>`).
Future<bool> shareServiceOf(
  BuildContext buttonContext,
  PartnerBusiness business,
  PartnerServiceItem item, {
  required ShareSource source,
}) =>
    ProductShare.share(
      source: source,
      buttonContext,
      ShareItem.service(
        ref: business.publicRef,
        id: item.id,
        name: item.name,
        price: item.price,
        currency: business.currency,
        shopName: business.name,
        durationLabel: (item.durationMin ?? 0) > 0 ? formatDuration(item.durationMin!) : null,
        description: item.description,
        logoUrl: business.logoUrl,
      ),
    );
