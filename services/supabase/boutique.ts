import { supabase } from './client';
import { findPublicBusinessWithOptional } from './public-business-ref';
import { supabasePublic } from './public-client';

// eslint-disable-next-line @typescript-eslint/no-explicit-any

// ─── Types ────────────────────────────────────────────────────────────────────

export interface BoutiqueInfo {
  id: string;
  name: string;
  logo_url: string | null;
  currency: string;
  phone: string | null;
  address: string | null;
  /** Position sur la carte (migration 214) ; null = pas indiquée */
  latitude?: number | null;
  longitude?: number | null;
  /** Présentation saisie par le partenaire (migration 181) — absente avant */
  description?: string | null;
  /** Frais de livraison (migration 212) : null / absent = pas réglé, 0 = gratuit */
  delivery_fee?: number | null;
  /** Livraison gratuite à partir de ce sous-total */
  delivery_free_from?: number | null;
  /** Frais par distance, du plus proche au plus loin (migration 216) ; null = montant unique */
  delivery_zones?: DeliveryZone[] | null;
  /** Restaurant : pas de commande hors horaires (isRestaurant, domain/opening-hours) */
  type?: string | null;
  types?: string[] | null;
  timezone?: string | null;
  /** Horaires (migration 264) : à lire avec parseOpeningHours */
  opening_hours?: unknown;
}

/** « Jusqu'à km : fee » (migration 216) */
export interface DeliveryZone { km: number; fee: number }
export interface DeliveryLocation { latitude: number; longitude: number }

type DeliveryPricing = Pick<BoutiqueInfo,
  'delivery_fee' | 'delivery_free_from' | 'delivery_zones' | 'latitude' | 'longitude'>;

/** Frais selon la distance : il faut aussi la position de la boutique */
export function hasDeliveryZones(info: DeliveryPricing): boolean {
  return !!info.delivery_zones?.length && info.latitude != null && info.longitude != null;
}

/** Distance à vol d'oiseau en mètres, même formule et même arrondi que `_distance_m` (214) */
export function deliveryDistance(info: DeliveryPricing, to: DeliveryLocation | null): number | null {
  if (!to || info.latitude == null || info.longitude == null) return null;
  const rad = (degrees: number) => (degrees * Math.PI) / 180;
  const h = Math.sin(rad(to.latitude - info.latitude) / 2) ** 2
    + Math.cos(rad(info.latitude)) * Math.cos(rad(to.latitude)) * Math.sin(rad(to.longitude - info.longitude) / 2) ** 2;
  return Math.round(2 * 6371000 * Math.asin(Math.min(1, Math.sqrt(h))));
}

/** Tarif de la distance ; null = plus loin, position inconnue, ou montant unique */
export function deliveryZoneFor(info: DeliveryPricing, to: DeliveryLocation | null): DeliveryZone | null {
  const distance = hasDeliveryZones(info) ? deliveryDistance(info, to) : null;
  if (distance == null) return null;
  return info.delivery_zones!.find((z) => distance <= Math.round(z.km * 1000)) ?? null;
}

/**
 * La boutique livre : frais indiqués (0 = gratuite). Sans frais, retrait seulement —
 * create_boutique_order refuse la livraison (hint delivery_unavailable, migration 244).
 */
export function offersDelivery(info: DeliveryPricing): boolean {
  return info.delivery_fee != null;
}

/**
 * Frais de livraison pour ce panier, même règle que `_boutique_delivery_fee`
 * (migrations 212 et 216). null = position nécessaire, ou boutique sans livraison.
 */
export function boutiqueDeliveryFee(
  info: DeliveryPricing, subtotal: number, to: DeliveryLocation | null = null,
): number | null {
  const flat = info.delivery_fee == null ? null : Number(info.delivery_fee);
  const zone = deliveryZoneFor(info, to);
  // Hors des distances réglées, la livraison n'est jamais offerte
  if (hasDeliveryZones(info) && !zone) return flat;
  if (info.delivery_free_from != null && subtotal >= Number(info.delivery_free_from)) return 0;
  return zone ? zone.fee : flat;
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
  /** Unités du stock du produit prises par article vendu (pack de 6 → 6) ; 1 par défaut */
  stock_consumption?: number | null;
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
  /** Identifiant de cet envoi : renvoyé tel quel, il retrouve la commande déjà créée (migration 255) */
  request_id?: string;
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
  /** Total des articles affiché au client : le serveur refuse si des prix ont changé (PRIX_MODIFIES, migration 241) */
  expected_subtotal?: number;
  /** Position de livraison, si le client l'a donnée (migration 208) */
  delivery_location?: DeliveryLocation;
  /** Code ELM du livreur choisi par le client (« LV-XXXXXX », migration 232) : pas de frais boutique, payé d'avance */
  livreur_code?: string;
  /** Livreur sans l'appli (migration 233) : la commande l'attend jusqu'à sa connexion avec ce numéro */
  livreur_phone?: string;
  livreur_name?: string;
}

export interface BoutiqueOrderResult {
  id: string;
  payment_token: string;
  /** Commande déjà reçue, avec un autre contenu : c'est elle qui fait foi (migration 255) */
  changed?: boolean;
}

export interface BoutiqueOrderDetail {
  id: string;
  status: string;
  subtotal: number;
  /** Compris dans total (migration 212) */
  delivery_fee?: number;
  /** La boutique doit encore fixer les frais (migration 217) : le total va changer */
  delivery_fee_pending?: boolean;
  total: number;
  customer_name: string | null;
  customer_phone: string | null;
  delivery_address: string | null;
  delivery_type: string | null;
  delivery_status: string;
  /** Code à donner au livreur (migration 213) ; null une fois la commande livrée */
  delivery_code?: string | null;
  /** Livreur choisi par le client : à payer avant la livraison (migration 255) */
  own_livreur?: boolean;
  /** Moyen de paiement choisi à la commande (migration 255) */
  payment_method?: 'cash' | 'mobile_money' | 'lien_paiement' | null;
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
    'id, name, logo_url, currency, phone, address, type, types, timezone',
    ['description', 'delivery_fee, delivery_free_from', 'latitude, longitude', 'delivery_zones', 'opening_hours'],
  );
}

/**
 * Catalogue public. Toujours en anonyme : la lecture publique des produits est `TO anon`
 * (013) ; avec la session d'un compte ELM ouvert dans ce navigateur (commerçant,
 * équipe, livreur), RLS ne montrerait que ses propres boutiques → catalogue vide et
 * « produit plus en vente » à tort. Une erreur est levée, jamais un catalogue vide.
 */
export async function getBoutiqueProducts(businessId: string): Promise<BoutiqueProduct[]> {
  const { data, error } = await supabasePublic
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
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as BoutiqueProduct[];
}

/** Code livreur saisi (« lv 7k3q9p », « 7K3Q9P ») au format « LV-XXXXXX » ; null s'il est incomplet */
export function normalizeLivreurCode(input: string): string | null {
  let code = input.toUpperCase().replace(/[^A-Z0-9]/g, '');
  if (code.length === 8 && code.startsWith('LV')) code = code.slice(2);
  return /^[A-HJ-NP-Z2-9]{6}$/.test(code) ? `LV-${code}` : null;
}

/** La boutique prend-elle des demandes en ligne (abonnement en cours, migration 253) ?
 *  Lecture impossible : true — le serveur tranche à la commande */
export async function shopTakesOrders(businessId: string): Promise<boolean> {
  const { data, error } = await supabase.rpc('shop_takes_orders', { p_business_id: businessId });
  return error ? true : data !== false;
}

export async function createBoutiqueOrder(
  input: CreateBoutiqueOrderInput,
): Promise<BoutiqueOrderResult> {
  const { data, error } = await supabase.rpc('create_boutique_order', {
    order_data: {
      ...(input.request_id ? { request_id: input.request_id } : {}),
      business_id:      input.business_id,
      customer_name:    input.customer_name,
      customer_phone:   input.customer_phone,
      delivery_address: input.delivery_address ?? null,
      delivery_type:    input.delivery_type,
      payment_method:   input.payment_method,
      // delivery_fee_by_distance : cette page connaît les frais par distance (migration 216)
      ...(input.delivery_fee != null ? { delivery_fee: input.delivery_fee, delivery_fee_by_distance: true } : {}),
      ...(input.expected_subtotal != null ? { expected_subtotal: input.expected_subtotal } : {}),
      ...(input.delivery_location ? { delivery_location: { ...input.delivery_location } } : {}),
      ...(input.livreur_code ? { livreur_code: input.livreur_code } : {}),
      ...(input.livreur_phone ? { livreur_phone: input.livreur_phone, livreur_name: input.livreur_name ?? null } : {}),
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
  // hint : reconnaît le refus sans code dans le message (migration 254)
  if (error) throw Object.assign(new Error(error.message), { hint: error.hint });
  return data as unknown as BoutiqueOrderResult;
}

/** null : aucune commande avec ce jeton. Réseau ou serveur en panne : une erreur est levée. */
export async function getBoutiqueOrder(
  token: string,
): Promise<BoutiqueOrderDetail | null> {
  const { data, error } = await supabase.rpc('get_boutique_order', {
    p_token: token,
  });
  // 22P02 : jeton mal formé (lien tronqué), réessayer n'y changerait rien
  if (error?.code === '22P02') return null;
  if (error) throw new Error(error.message);
  return (data ?? null) as unknown as BoutiqueOrderDetail | null;
}
