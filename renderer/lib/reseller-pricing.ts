import type { Reseller } from '@services/supabase/resellers';

/**
 * Tarification revendeur active au POS (portée par le WholesaleContext du panier).
 * Champs optionnels : un contexte persisté avant leur ajout reste lisible.
 */
export interface ResellerPricing {
  reseller?: Pick<Reseller, 'name' | 'disabled_variants' | 'variant_overrides'> | null;
  /** product_id → prix de gros appliqué (vide / absent = prix détail). */
  wholesalePrices?: Record<string, number>;
}

/** Prix de base (hors modificateur de variante) pour le revendeur actif. */
export function resellerBasePrice(
  ctx: ResellerPricing | null | undefined,
  productId: string,
  retailPrice: number,
): number {
  return ctx?.wholesalePrices?.[productId] ?? retailPrice;
}
