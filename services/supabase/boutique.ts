import { supabase } from './client';
import { findPublicBusinessWithOptional } from './public-business-ref';

// eslint-disable-next-line @typescript-eslint/no-explicit-any

// ─── Types ────────────────────────────────────────────────────────────────────

export interface BoutiqueInfo {
  id: string;
  name: string;
  logo_url: string | null;
  currency: string;
  phone: string | null;
  address: string | null;
  /** Présentation saisie par le partenaire (migration 181) — absente avant */
  description?: string | null;
  /** Frais de livraison (migration 212) : null / absent = pas réglé, 0 = gratuit */
  delivery_fee?: number | null;
  /** Livraison gratuite à partir de ce sous-total */
  delivery_free_from?: number | null;
}

/**
 * Frais de livraison pour ce panier, même règle que `_boutique_delivery_fee`
 * (migration 212). null = la boutique ne les a pas indiqués.
 */
export function boutiqueDeliveryFee(
  info: Pick<BoutiqueInfo, 'delivery_fee' | 'delivery_free_from'>,
  subtotal: number,
): number | null {
  if (info.delivery_free_from != null && subtotal >= Number(info.delivery_free_from)) return 0;
  return info.delivery_fee == null ? null : Number(info.delivery_fee);
}

export interface BoutiqueCategory {
  id: string;
  name: string;
  color: string | null;
  sort_order: number;
}

export interface BoutiqueVariant {
  id: string;
  name: string;
  price_modifier: number;
  stock?: number;
}

export interface BoutiqueProduct {
  id: string;
  name: string;
  description: string | null;
  price: number;
  image_url: string | null;
  stock: number | null;
  track_stock: boolean;
  variants: BoutiqueVariant[];
  category_id: string | null;
  category: BoutiqueCategory | null;
}

export interface BoutiqueCartItem {
  product_id: string;
  variant_id?: string;
  name: string;
  price: number;
  quantity: number;
}

export interface CreateBoutiqueOrderInput {
  business_id: string;
  customer_name: string;
  customer_phone: string;
  delivery_address?: string;
  delivery_type: 'pickup' | 'delivery';
  payment_method: 'cash' | 'mobile_money' | 'lien_paiement';
  items: BoutiqueCartItem[];
  notes?: string;
  /** Frais affichés au client : le serveur refuse s'ils ont changé (FRAIS_LIVRAISON_MODIFIES) */
  delivery_fee?: number;
}

export interface BoutiqueOrderResult {
  id: string;
  payment_token: string;
}

export interface BoutiqueOrderDetail {
  id: string;
  status: string;
  subtotal: number;
  /** Compris dans total (migration 212) */
  delivery_fee?: number;
  total: number;
  customer_name: string | null;
  customer_phone: string | null;
  delivery_address: string | null;
  delivery_type: string | null;
  delivery_status: string;
  /** Code à donner au livreur (migration 213) ; null une fois la commande livrée */
  delivery_code?: string | null;
  notes: string | null;
  created_at: string;
  items: Array<{
    name: string;
    price: number;
    quantity: number;
    total: number;
  }>;
}

// ─── Fonctions publiques ──────────────────────────────────────────────────────

export async function getBoutiqueInfo(businessId: string): Promise<BoutiqueInfo | null> {
  return findPublicBusinessWithOptional<BoutiqueInfo>(
    businessId,
    'id, name, logo_url, currency, phone, address',
    ['description', 'delivery_fee, delivery_free_from'],
  );
}

export async function getBoutiqueProducts(businessId: string): Promise<BoutiqueProduct[]> {
  const { data } = await supabase
    .from('products')
    .select(`
      id, name, description, price, image_url,
      stock, track_stock, variants,
      category_id,
      category:categories(id, name, color, sort_order)
    `)
    .eq('business_id', businessId)
    .eq('is_active', true)
    .order('name');
  return (data ?? []) as unknown as BoutiqueProduct[];
}

export async function createBoutiqueOrder(
  input: CreateBoutiqueOrderInput,
): Promise<BoutiqueOrderResult> {
  const { data, error } = await supabase.rpc('create_boutique_order', {
    order_data: {
      business_id:      input.business_id,
      customer_name:    input.customer_name,
      customer_phone:   input.customer_phone,
      delivery_address: input.delivery_address ?? null,
      delivery_type:    input.delivery_type,
      payment_method:   input.payment_method,
      ...(input.delivery_fee != null ? { delivery_fee: input.delivery_fee } : {}),
      notes:            input.notes ?? null,
      items: input.items.map((i) => ({
        product_id: i.product_id,
        variant_id: i.variant_id ?? null,
        name:       i.name,
        price:      i.price,
        quantity:   i.quantity,
      })),
    },
  });
  if (error) throw new Error(error.message);
  return data as unknown as BoutiqueOrderResult;
}

export async function getBoutiqueOrder(
  token: string,
): Promise<BoutiqueOrderDetail | null> {
  const { data, error } = await supabase.rpc('get_boutique_order', {
    p_token: token,
  });
  if (error || !data) return null;
  return data as unknown as BoutiqueOrderDetail;
}
