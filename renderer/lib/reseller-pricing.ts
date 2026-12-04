import type { PriceType } from '@services/supabase/resellers';

/**
 * Tarification revendeur active au POS (portée par le WholesaleContext du panier).
 * Champs optionnels : un contexte persisté avant leur ajout reste lisible
 * (comportement d'alors : prix détail pour les articles ajoutés ensuite).
 */
export interface ResellerPricing {
  /** Prix appliqué au panier : gros ou détail. */
  priceMode?: PriceType;
  /** product_id → prix de gros (produits qui en ont un). */
  wholesalePrices?: Record<string, number>;
  /** false = prix détail désactivé pour ce revendeur. */
  detailAllowed?: boolean;
}

/**
 * Prix de base (hors modificateur de variante) d'un produit pour le revendeur
 * actif. `null` : aucun prix autorisé — l'article ne peut pas être vendu à ce
 * revendeur. Sans contexte revendeur : prix détail.
 */
export function resellerBasePrice(
  ctx: ResellerPricing | null | undefined,
  productId: string,
  retailPrice: number,
): number | null {
  if (!ctx || ctx.priceMode !== 'gros') return retailPrice;
  const wholesale = ctx.wholesalePrices?.[productId];
  if (wholesale != null) return wholesale;
  return ctx.detailAllowed === false ? null : retailPrice;
}
