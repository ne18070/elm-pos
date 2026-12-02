import '../models/boutique.dart';
import '../models/my_order.dart';

/// Article d'une ancienne commande → produit (et variante) du catalogue actuel :
/// par identifiant d'abord, sinon par nom (« Produit — Variante » pour une variante).
({BoutiqueProduct product, BoutiqueVariant? variant})? matchReorderItem(
  MyOrderItem item,
  List<BoutiqueProduct> products,
) {
  String norm(String v) => v.trim().toLowerCase();
  BoutiqueProduct? product;
  if (item.productId != null) {
    product = products.where((p) => p.id == item.productId).firstOrNull;
  }
  BoutiqueVariant? variant;
  if (product != null) {
    if (item.variantId != null) {
      variant = product.variants.where((v) => v.id == item.variantId).firstOrNull;
      if (variant == null) return null; // variante retirée
    } else if (product.hasVariants) {
      return null; // variante à choisir : on ne devine pas
    }
    return (product: product, variant: variant);
  }
  // Par nom (commande ancienne, produit recréé)
  for (final p in products) {
    if (norm(p.name) == norm(item.name) && !p.hasVariants) return (product: p, variant: null);
    for (final v in p.variants) {
      if (norm('${p.name} — ${v.name}') == norm(item.name)) return (product: p, variant: v);
    }
  }
  return null;
}
