import type { BoutiqueCartItem, BoutiqueProduct, BoutiqueVariant } from '@services/supabase/boutique';

/**
 * Prix et stock d'un produit de la vitrine. Mêmes règles que l'appli (`BoutiqueProduct`,
 * buyer_app/lib/models/boutique.dart, et `Cart.availableFor`) et que `create_boutique_order` :
 * le stock du produit est partagé par toutes ses options.
 */
export function effectivePrice(product: BoutiqueProduct, variant?: BoutiqueVariant): number {
  return product.price + (variant?.price_modifier ?? 0);
}

/** Unités du stock du produit prises par article (pack de 6 → 6) ; 1 sauf nombre > 0 */
function consumption(variant?: BoutiqueVariant): number {
  const value = variant?.stock_consumption;
  return typeof value === 'number' && value > 0 ? value : 1;
}

/** Combien d'articles peuvent encore s'ajouter à ceux du panier ; null = stock non suivi */
export function availableFor(
  product: BoutiqueProduct,
  variant?: BoutiqueVariant,
  cart: Pick<BoutiqueCartItem, 'product_id' | 'variant_id' | 'quantity'>[] = [],
): number | null {
  if (!product.track_stock) return null;
  const lines = cart.filter((i) => i.product_id === product.id);
  const used = lines.reduce(
    (sum, i) => sum + i.quantity * consumption(product.variants?.find((v) => v.id === i.variant_id)), 0);
  const byProduct = Math.floor(((product.stock ?? 0) - used + 1e-9) / consumption(variant));
  if (variant?.stock == null) return Math.max(0, byProduct);
  const taken = lines.find((i) => i.variant_id === variant.id)?.quantity ?? 0;
  return Math.max(0, Math.min(byProduct, variant.stock - taken));
}

export function isSoldOut(product: BoutiqueProduct, variant?: BoutiqueVariant): boolean {
  return availableFor(product, variant) === 0;
}

/** Prix affiché : l'option la moins chère encore disponible (toutes si aucune ne l'est) */
export function fromPrice(product: BoutiqueProduct): number {
  if (!product.variants?.length) return product.price;
  const inStock = product.variants.filter((v) => !isSoldOut(product, v));
  return Math.min(...(inStock.length ? inStock : product.variants).map((v) => effectivePrice(product, v)));
}

/** Les options n'ont pas toutes le même prix : « À partir de » */
export function priceVaries(product: BoutiqueProduct): boolean {
  return new Set((product.variants ?? []).map((v) => effectivePrice(product, v))).size > 1;
}
