// ─── Authentication & Users ───────────────────────────────────────────────────

export type UserRole = 'admin' | 'owner' | 'staff' | 'manager' | 'livreur';

export interface User {
  id: string;
  email: string;
  full_name: string;
  role: UserRole;
  business_id: string | null;
  avatar_url?: string;
  is_blocked?:    boolean;
  is_superadmin?: boolean;
  /** Permission overrides for the current business: { permissionKey: granted } */
  permissions_overrides?: Record<string, boolean>;
  created_at: string;
}

// ─── Organization ─────────────────────────────────────────────────────────────

export interface Organization {
  id: string;
  legal_name: string;        // Raison sociale
  denomination?: string;     // Dénomination commerciale (si différente)
  rib?: string;
  owner_id?: string;
  currency: string;
  country?: string;
  created_at: string;
}

// ─── Business ─────────────────────────────────────────────────────────────────

export type BusinessType = 'restaurant' | 'retail' | 'service' | 'hotel' | 'juridique' | 'education' | 'rh';

export interface Business {
  id: string;
  name: string;              // Nom de l'établissement
  public_slug?: string;
  /** Visible dans l'annuaire de l'app ELM Boutique (migration 156) */
  directory_listed?: boolean;
  type: BusinessType;
  industry_sector?: string;
  denomination?: string;
  rib?: string;
  brand_config?: Record<string, any>;
  address?: string;
  phone?: string;
  email?: string;
  logo_url?: string;
  currency: string;
  tax_rate: number;
  tax_inclusive: boolean;
  timezone?: string;
  webhook_whitelist?: string[];
  receipt_footer?: string;
  stock_units?: string[];
  whatsapp_routing_code?: string;
  hotel_cancellation_policy?: string | null;
  hotel_deposit_info?: string | null;
  types: string[];
  features: string[];
  onboarding_done?: boolean;
  owner_id?: string;
  organization_id?: string;
  organization_name?: string; // jointure depuis organizations.legal_name
  created_at: string;
}

// ─── Products ─────────────────────────────────────────────────────────────────

export interface Category {
  id: string;
  business_id: string;
  name: string;
  color?: string;
  icon?: string;
  sort_order: number;
  created_at: string;
}

export interface ProductVariant {
  id: string;
  name: string;           // e.g. "Large", "Red"
  price_modifier: number; // added to base price
  sku?: string;
  stock?: number;
  /** How many base units of stock this variant consumes per sale (default 1) */
  stock_consumption?: number;
}

export interface Product {
  id: string;
  business_id: string;
  category_id?: string;
  name: string;
  description?: string;
  price: number;
  /** Dernier coût d'achat unitaire connu (mis à jour à chaque approvisionnement). */
  cost_price?: number;
  image_url?: string;
  barcode?: string;
  sku?: string;
  track_stock: boolean;
  stock?: number;
  /** Base unit of measure for stock (e.g. "kg", "pièce", "litre") */
  unit?: string;
  variants: ProductVariant[];
  is_active: boolean;
  created_at: string;
  updated_at: string;
  // joined
  category?: Category;
}

// ─── Mouvements de stock (ledger) ────────────────────────────────────────────

export type StockMovementReason =
  | 'initial'
  | 'vente'
  | 'approvisionnement'
  | 'ajustement'
  | 'inventaire'
  | 'annulation'
  | 'remboursement'
  | 'modif_commande'
  | (string & {});

export interface StockMovement {
  id: string;
  seq: number;
  business_id: string;
  product_id: string;
  delta: number;
  balance_after: number;
  reason: StockMovementReason;
  source_id?: string | null;
  note?: string | null;
  created_by?: string | null;
  created_at: string;
}

// ─── Orders ───────────────────────────────────────────────────────────────────

export type OrderStatus   = 'pending' | 'paid' | 'cancelled' | 'refunded';
export type DeliveryStatus = 'pending' | 'picking' | 'assigned' | 'out_for_delivery' | 'delivered';
export type PaymentMethod = 'cash' | 'card' | 'mobile_money' | 'partial' | 'room_charge' | 'free' | 'loyalty';

export interface OrderItem {
  id: string;
  order_id: string;
  product_id: string;
  variant_id?: string;
  name: string;
  price: number;
  quantity: number;
  /** Unités de stock décrémentées (quantity × stock_consumption) ; null = historique → quantity */
  stock_qty?: number | null;
  discount_amount: number;
  total: number;
  notes?: string;
  // joined
  product?: Product & { barcode?: string; image_url?: string };
}

export interface Payment {
  id: string;
  order_id: string;
  method: PaymentMethod;
  amount: number;
  reference?: string;      // card/mobile ref
  paid_at: string;
}

export interface Order {
  id: string;
  business_id: string;
  cashier_id: string;
  status: OrderStatus;
  items: OrderItem[];
  payments: Payment[];
  subtotal: number;
  tax_amount: number;
  discount_amount: number;
  total: number;
  /** Total encaissé, dénormalisé (maintenu par trigger sur `payments`). Sert au
   *  filtre SQL de l'onglet "Acompte" ; l'affichage par ligne recalcule depuis
   *  `payments` pour rester cohérent avec les mises à jour optimistes. */
  amount_paid?: number;
  /** Solde restant dû = total - amount_paid (colonne générée). > 0 ⇒ acompte. */
  balance_due?: number;
  coupon_id?: string;
  coupon_code?: string;
  coupon_notes?: string;  // description affichée sur la facture (ex: "1 bouteille offerte")
  notes?: string;
  customer_name?: string;
  customer_phone?: string;
  /** Autre numéro à appeler, donné par le client dans l'appli (migration 211) */
  customer_phone2?: string | null;
  /** Frais de livraison, compris dans total (migration 212) */
  delivery_fee?: number | null;
  /** Frais non annoncés au client en commandant : la boutique les fixe (migration 217) */
  delivery_fee_open?: boolean;
  delivery_fee_set_at?: string | null;
  hotel_reservation_id?: string;
  table_id?: string;
  reseller_id?: string | null;
  reseller_client_id?: string | null;
  created_at: string;
  updated_at: string;
  source?: string;
  order_channel?: 'salle' | 'emporter' | 'livraison' | 'room_service';
  /** À emporter / livraison : prête à être remise (migration 228), null : en préparation */
  ready_at?: string | null;
  // livraison
  delivery_status: DeliveryStatus;
  delivered_by?: string;
  delivered_at?: string;
  /** Preuve de remise (migration 213) : code du client, livrée sans lui (motif dans
   *  handover_note), ou code jamais demandé. null : pas livrée, ou sans code. */
  handover_check?: 'code' | 'no_code' | 'unchecked' | null;
  handover_note?: string | null;
  /** Où était le livreur à « Livrée » (migration 215) et distance au point du client */
  handover_location?: { latitude: number; longitude: number; accuracy?: number } | null;
  handover_distance_m?: number | null;
  /** Dernière livraison non aboutie (migration 218) ; null une fois relancée, le motif
   *  et le nombre de tentatives restent. undefined : migration pas appliquée. */
  delivery_failed_at?: string | null;
  delivery_failed_reason?: 'absent' | 'unreachable' | 'address' | 'refused' | 'postponed' | null;
  delivery_failed_note?: string | null;
  delivery_failed_count?: number;
  /** Livreur choisi par le client au checkout (migration 232) : « Awa D. » et où on en est.
   *  pending : il n'a pas répondu · raised : ✋ prêt · declined : refuse · dismissed : la
   *  boutique livre elle-même · assigned : commande confiée. undefined : migration absente. */
  client_livreur_label?: string | null;
  client_livreur_status?: 'invited' | 'pending' | 'raised' | 'declined' | 'dismissed' | 'assigned' | null;
  /** « J'arrive » envoyé au client pour ce départ */
  delivery_arriving_at?: string | null;
  delivery_type?: 'pickup' | 'delivery' | null;
  delivery_address?: string | null;
  delivery_location?: { latitude: number; longitude: number; name?: string; address?: string } | null;
  livreur_id?: string | null;
  /** Mode de paiement choisi par le client à la commande en ligne (migration 204). */
  requested_payment_method?: 'cash' | 'mobile_money' | 'lien_paiement' | null;
  out_for_delivery_at?: string | null;
  /** ✋ Livreur qui s'est proposé pour cette commande (migration 206) */
  livreur_claim_id?: string | null;
  livreur_claimed_at?: string | null;
  student_id?: string | null;
  // joined
  cashier?: User;
  livreur?: import('../services/supabase/livreurs').Livreur;
  reseller?: { id: string; name: string; type?: string | null } | null;
  reseller_client?: { id: string; name: string; phone?: string | null } | null;
}

// ─── Restaurant & Seating ────────────────────────────────────────────────────

export interface RestaurantFloor {
  id: string;
  business_id: string;
  name: string;
  position: number;
  is_active: boolean;
  created_at: string;
}

export type TableShape = 'square' | 'round' | 'rectangle';
export type TableStatus = 'free' | 'occupied' | 'reserved' | 'cleaning';

export interface RestaurantTable {
  id: string;
  business_id: string;
  floor_id: string;
  name: string;
  capacity: number;
  shape: TableShape;
  pos_x: number;
  pos_y: number;
  width: number;
  height: number;
  rotation: number;
  status: TableStatus;
  current_order_id?: string | null;
  is_active: boolean;
  created_at: string;
  // joined
  floor?: { name: string };
}

// ─── Cart (local state, not persisted to DB) ──────────────────────────────────

export interface CartItem {
  product_id: string;
  variant_id?: string;
  name: string;
  price: number;           // final unit price (base + variant modifier); 0 pour les articles offerts
  quantity: number;
  notes?: string;
  product?: Product;
  /** How many base stock units this item consumes per unit sold (default 1) */
  stock_consumption?: number;
  /** True si cet article a été ajouté automatiquement par un coupon free_item */
  is_free_item?: boolean;
}

export interface Cart {
  items: CartItem[];
  coupons: Coupon[];
  discount_amount: number;
  notes?: string;
}

// ─── Coupons ──────────────────────────────────────────────────────────────────

export type CouponType = 'percentage' | 'fixed' | 'free_item';

export interface Coupon {
  id: string;
  business_id: string;
  code: string;
  type: CouponType;
  value: number;            // percentage (0–100) or fixed amount; 0 for free_item
  // Colonnes facultatives : null quand vides (valeur renvoyée par la base, et
  // valeur à envoyer pour effacer un champ — undefined est ignoré à l'update).
  min_order_amount?: number | null;
  min_quantity?: number | null;         // free_item: nb minimum d'articles dans le panier
  free_item_label?: string | null;      // free_item: description affichée (ex: "1 bouteille")
  free_item_product_id?: string | null; // free_item: produit à offrir (sortie de stock automatique)
  free_item_quantity?: number;          // free_item: quantité offerte (défaut 1, NOT NULL), exprimée dans l'unité offerte
  /** free_item: libellé de l'unité offerte (ex: "tablette"). Vide → unité du produit. */
  free_item_unit_label?: string | null;
  /** free_item: nb d'unités de STOCK consommées par unité offerte.
   *  1 = offert à l'unité de vente ; 1/24 = offert à la pièce (carton de 24). NOT NULL. */
  free_item_stock_consumption?: number;
  max_uses?: number | null;
  uses_count: number;
  per_user_limit?: number | null;
  expires_at?: string | null;
  is_active: boolean;
  created_at: string;
}

// ─── Analytics ────────────────────────────────────────────────────────────────

export interface DailyStat {
  date: string;
  /** Ventes finalisées (commandes payées) — historique, utilisé par les graphiques. */
  total_sales: number;
  order_count: number;
  avg_order_value: number;
  /** CA facturé du jour : commandes payées + ventes avec solde dû (acomptes, crédit). */
  billed_sales?: number;
  /** Encaissé du jour sur ces mêmes ventes. */
  collected_sales?: number;
  billed_count?: number;
  /** Part de `billed_sales` venant des prestations (atelier / services). */
  billed_services?: number;
}

export interface TopProduct {
  product_id: string;
  name: string;
  quantity_sold: number;
  revenue: number;
  /** Prix d'achat courant (products.cost_price) — null si inconnu ou prestation. */
  unit_cost?: number | null;
}

/**
 * Marge brute ESTIMÉE : coût = quantité × prix d'achat courant du produit (pas le
 * coût historique du lot vendu). Seules les ventes de produits au coût connu
 * entrent dans le calcul ; `revenue_total` permet d'afficher la couverture.
 */
export interface GrossMarginEstimate {
  revenue_with_cost: number;
  cost: number;
  revenue_total: number;
}

export interface AnalyticsSummary {
  total_sales: number;
  order_count: number;
  avg_order_value: number;
  /**
   * CA facturé : commandes payées + commandes en attente avec solde dû (acompte,
   * vente à crédit — hors commandes en ligne non encaissées), + prestations
   * payées ou terminées. `total_sales` ne compte que les ventes finalisées.
   */
  billed_total: number;
  /** Montant réellement encaissé sur ces ventes. */
  collected_total: number;
  billed_count: number;
  gross_margin: GrossMarginEstimate;
  /** Paiements reçus sur ces mêmes ventes, par moyen (espèces, carte, mobile money…). */
  payment_methods: Array<{ method: string; amount: number; count: number }>;
  top_products: TopProduct[];
  daily_stats: DailyStat[];
}

// ─── Hardware ─────────────────────────────────────────────────────────────────

export interface PrinterStatus {
  connected: boolean;
  name?: string;
  error?: string;
}

export interface ScannerStatus {
  connected: boolean;
  type: 'hid' | 'usb' | 'none';
}

export interface NfcStatus {
  connected: boolean;
  reader?: string;
}

export interface HardwareStatus {
  printer: PrinterStatus;
  scanner: ScannerStatus;
  nfc: NfcStatus;
}

export interface LoyaltyReceiptData {
  points_used?:   number;  // pts rachetés cette transaction
  discount?:      number;  // valeur CFA des pts rachetés
  points_earned?: number;  // pts gagnés grâce à cet achat
  new_balance?:   number;  // solde après transaction
}

export interface ReceiptData {
  order: Order;
  business: Business;
  cashier_name: string;
  /** Mode grossiste : nom du revendeur (affiché à gauche sur la facture) */
  reseller_name?: string;
  /** Mode grossiste : nom du client du revendeur (affiché à droite) */
  reseller_client_name?: string;
  reseller_client_phone?: string;
  loyalty?: LoyaltyReceiptData;
}

// ─── IPC Channel Types ────────────────────────────────────────────────────────

export type IpcChannel =
  // Hardware
  | 'hardware:printer:print'
  | 'hardware:printer:status'
  | 'hardware:scanner:status'
  | 'hardware:scanner:scan'
  | 'hardware:nfc:status'
  | 'hardware:nfc:read'
  // Offline sync
  | 'sync:queue:add'
  | 'sync:queue:flush'
  | 'sync:status'
  // Orders (local DB)
  | 'orders:create-local'
  | 'orders:get-pending'
  | 'orders:mark-synced';

export interface IpcResponse<T = unknown> {
  success: boolean;
  data?: T;
  error?: string;
}

// ─── Offline Queue ────────────────────────────────────────────────────────────

export type QueueOperation = 'create_order' | 'update_order' | 'create_payment';

export interface QueueItem {
  id: string;
  operation: QueueOperation;
  payload: Record<string, unknown>;
  attempts: number;
  created_at: string;
  last_attempt?: string;
}

// ─── Remboursements ───────────────────────────────────────────────────────────

export interface Refund {
  id: string;
  order_id: string;
  amount: number;
  reason?: string;
  refunded_by?: string;
  refunded_at: string;
}

// ─── Hôtel ────────────────────────────────────────────────────────────────────

export type { RoomType, RoomStatus, ReservationStatus, HotelRoom, HotelGuest, HotelReservation, HotelService } from '../services/supabase/hotel';
export type { Livreur } from '../services/supabase/livreurs';
export type * from './workflow';

// ─── Subscriptions ────────────────────────────────────────────────────────────

export interface SubscriptionRequest {
  id:           string;
  business_id:  string;
  business_name: string;
  plan_id:      string | null;
  plan_label:   string | null;
  plan_price:   number | null;
  plan_currency: string | null;
  receipt_url:  string;
  status:       'pending' | 'approved' | 'rejected';
  note:         string | null;
  created_at:   string;
  processed_at: string | null;
}

export interface PublicSubscriptionRequest {
  id:            string;
  business_name: string;
  denomination:  string | null;
  email:         string;
  full_name:     string | null;
  phone:         string | null;
  plan_id:       string | null;
  plan_label:    string | null;
  plan_price:    number | null;
  plan_currency: string | null;
  receipt_url:   string | null;
  status:        'pending' | 'approved' | 'rejected';
  note:          string | null;
  created_at:    string;
  processed_at:  string | null;
}

// ─── UI State ─────────────────────────────────────────────────────────────────

export interface Notification {
  id: string;
  type: 'success' | 'error' | 'warning' | 'info';
  message: string;
  duration?: number;
}

// ─── Éducation & Formation ────────────────────────────────────────────────────

export interface Classroom {
  id:           string;
  business_id:  string;
  name:         string;
  level?:       string;
  capacity:     number;
  teacher?:     string;
  created_at:   string;
  updated_at:   string;
}

export interface Student {
  id:           string;
  business_id:  string;
  classroom_id?: string | null;
  first_name:   string;
  last_name:    string;
  birth_date?:  string;
  gender?:      string;
  parent_name?: string;
  parent_phone?: string;
  parent_email?: string;
  address?:     string;
  photo_url?:   string;
  status:       'active' | 'suspended' | 'graduated';
  created_at:   string;
  updated_at:   string;
  // joined
  classroom?:   Classroom;
}

export interface Grade {
  id:              string;
  business_id:     string;
  student_id:      string;
  subject:         string;
  score:           number;
  max_score:       number;
  evaluation_date: string;
  term?:           string;
  comment?:        string;
  created_at:      string;
  // joined
  student?:        Student;
}
