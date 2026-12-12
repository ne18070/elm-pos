import 'package:flutter/widgets.dart';

import '../services/product_share.dart';
import 'partner_models.dart';

/// Partage d'un produit de l'espace partenaire : visuel + description + lien direct du
/// produit (sur le lien public de « Ma boutique »), vers le Statut WhatsApp ou un réseau social.
Future<void> shareProductOf(BuildContext buttonContext, PartnerBusiness business, PartnerProduct product) =>
    ProductShare.share(
      buttonContext,
      productId: product.id,
      name: product.name,
      price: product.price,
      currency: business.currency,
      description: product.description,
      imageUrl: product.imageUrl,
      shopName: business.name,
      shopUrl: ProductShare.boutiqueUrl(business.publicRef),
      productUrl: ProductShare.productUrl(business.publicRef, product.id),
    );
