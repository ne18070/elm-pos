import { supabase } from './client';
// eslint-disable-next-line @typescript-eslint/no-explicit-any
import { logAction } from './logger';
import { q } from './q';
import { calculateDiscount, isCouponEligible } from '../pricing';
import type { Order, Cart, PaymentMethod, Coupon, Refund } from '../../types';

export interface CreateOrderInput {
  business_id: string;
  cashier_id: string;
  cart: Cart;
  payment_method: PaymentMethod;
  payment_amount: number;
  tax_rate: number;
  tax_inclusive?: boolean;
  coupons?: Coupon[];
  notes?: string;
  /** Informations client (obligatoires pour les acomptes) */
  customer_name?: string;
  customer_phone?: string;
  hotel_reservation_id?: string;
  table_id?: string;
  /** Vente de gros : revendeur lié et, optionnellement, son client */
  reseller_id?: string | null;
  reseller_client_id?: string | null;
  /** Lignes de paiement (une par mode). Acompte : payment_method 'partial' (commande en attente)
   *  + la ligne avec le mode réel, sinon la caisse et la comptabilité ne le connaissent pas. */
  payments?: Array<{ method: string; amount: number }>;
  order_channel?: 'salle' | 'emporter' | 'livraison';
  delivery_address?: string;
  /** UUID généré par le client AVANT l'appel — rend un rejeu (file offline,
   *  double clic, réponse réseau perdue) idempotent côté `create_order`. */
  client_order_id?: string;
  /** Rachat de points fidélité — débité DANS `create_order`, même transaction
   *  que la commande (l'ancien flux débitait après coup, hors transaction). */
  loyalty_redeem?: {
    client_name: string;
    client_phone?: string | null;
    points: number;      // points à débiter (= remise appliquée / valeur du point)
    cash_value: number;  // montant de la remise fidélité portée par la commande
  } | null;
}

export async function createOrder(input: CreateOrderInput): Promise<Order> {
  const rawCoupons = input.coupons ?? input.cart.coupons ?? [];
  const subtotal = input.cart.items.reduce(
    (sum, item) => sum + item.price * item.quantity,
    0
  );
  const itemCount = input.cart.items.reduce((n, item) => n + item.quantity, 0);
  // On n'envoie au serveur que les coupons encore éligibles (le panier a pu
  // rétrécir sous le minimum requis depuis l'application du code). `create_order`
  // revalide de son côté et rejetterait la commande sinon.
  const coupons = rawCoupons.filter((c) => isCouponEligible(c, subtotal, itemCount));
  const discount = coupons.length > 0
    ? calculateDiscount(coupons, subtotal, itemCount)
    : input.cart.discount_amount;
  const taxable = subtotal - discount;
  let tax: number;
  let total: number;
  if (input.tax_inclusive) {
    tax   = input.tax_rate > 0 ? Math.round(taxable * input.tax_rate / (100 + input.tax_rate) * 100) / 100 : 0;
    total = taxable;
  } else {
    tax   = Math.round(taxable * input.tax_rate) / 100;
    total = taxable + tax;
  }

  // Premier coupon (backward compat)
  const firstCoupon = coupons[0] ?? null;
  // Notes du premier coupon free_item
  const couponNotes = coupons.find((c) => c.type === 'free_item')?.free_item_label ?? null;

  const order = await q<Order>(supabase.rpc('create_order', {
    order_data: {
      business_id: input.business_id,
      cashier_id:  input.cashier_id,
      client_order_id: input.client_order_id ?? null,
      hotel_reservation_id: input.hotel_reservation_id ?? null,
      items: input.cart.items.map((item) => ({
        product_id:       item.product_id,
        variant_id:       item.variant_id ?? null,
        name:             item.name,
        price:            item.price,
        quantity:         item.quantity,
        discount_amount:  0,
        total:            item.price * item.quantity,
        notes:            item.notes ?? null,
        stock_consumption: item.stock_consumption ?? 1,
      })),
      payment: {
        method: input.payment_method,
        amount: input.payment_amount,
      },
      ...(input.payments ? { payments: input.payments } : {}),
      loyalty_redeem: input.loyalty_redeem ?? null,
      subtotal,
      tax_amount:      tax,
      discount_amount: discount,
      total,
      coupon_id:      firstCoupon?.id   ?? null,
      coupon_code:    firstCoupon?.code ?? null,
      coupon_notes:   couponNotes,
      coupon_ids:     coupons.map((c) => c.id),
      coupon_codes:   coupons.map((c) => c.code),
      notes:            input.notes            ?? null,
      customer_name:    input.customer_name    ?? null,
      customer_phone:   input.customer_phone   ?? null,
      table_id:         input.table_id         ?? null,
      reseller_id:        input.reseller_id        ?? null,
      reseller_client_id: input.reseller_client_id ?? null,
      order_channel:    input.order_channel    ?? 'salle',
      delivery_address: input.delivery_address ?? null,
    },
  }) as never);

  logAction({
    business_id: input.business_id,
    action:      'order.created',
    entity_type: 'order',
    entity_id:   order.id,
    user_id:     input.cashier_id,
    metadata: {
      total:          order.total,
      items_count:    input.cart.items.length,
      payment_method: input.payment_method,
    },
  });
  return order;
}

/** Nettoie un terme de recherche pour un usage sûr dans .or()/.ilike() : retire
 *  le `#` de tête (l'ID est affiché "#A1B2C3D4" mais absent de la valeur uuid),
 *  la liste COMPLÈTE des caractères réservés de la grammaire de filtre
 *  PostgREST — `,` `.` `:` `*` `(` `)` `"` (non entourés de guillemets ici,
 *  donc à neutraliser plutôt qu'à échapper — cf. doc PostgREST "Reserved
 *  Characters") — et échappe les métacaractères ILIKE (%, _, \) pour que le
 *  terme soit matché littéralement. Toute recherche non nettoyée par cette
 *  fonction (id/customer_name/customer_phone dans getOrders) fait échouer
 *  .or() côté PostgREST (PGRST100) dès qu'un caractère réservé est présent —
 *  ex. un numéro de téléphone formaté "05.12.34.56.78" — et ce, sur TOUS les
 *  onglets de la page Commandes puisque la barre de recherche est partagée
 *  entre onglets (le filtre `search` s'applique quel que soit `tab`). */
function toIlikeTerm(raw: string): string {
  return raw.trim().replace(/^#+/, '').replace(/[,().:*"]/g, ' ').replace(/[\\%_]/g, (c) => '\\' + c);
}

// Jointures complètes, y compris le SKU produit de chaque ligne (facture
// distributeur). Le sous-select `products` par ligne de commande est coûteux :
// à réserver aux petits lots (une page de 50).
const ORDERS_FULL_SELECT =
  `*, items:order_items(*, product:products(sku)), payments(*), cashier:cashier_id(id, full_name, email), reseller:resellers!reseller_id(id, name, type), reseller_client:reseller_clients!reseller_client_id(id, name, phone)`;
// Comme FULL mais sans la jointure `products` — supprime un sous-select par
// ligne d'article. Suffit pour l'export historique (niveau commande) ; à
// utiliser pour les gros lots qui sinon dépassent le statement_timeout (57014).
const ORDERS_LIST_SELECT =
  `*, items:order_items(*), payments(*), cashier:cashier_id(id, full_name, email), reseller:resellers!reseller_id(id, name, type), reseller_client:reseller_clients!reseller_client_id(id, name, phone)`;

const ORDERS_SELECT: Record<'full' | 'list', string> = {
  full: ORDERS_FULL_SELECT,
  list: ORDERS_LIST_SELECT,
};

type GetOrdersOptions = {
  status?:   string;
  limit?:    number;
  offset?:   number;
  /** Un seul jour (YYYY-MM-DD) — ignoré si dateFrom/dateTo est fourni. */
  date?:     string;
  /** Plage de dates (YYYY-MM-DD, bornes incluses). */
  dateFrom?: string;
  dateTo?:   string;
  search?:   string;
  /** Restreint aux commandes encaissées par ce caissier (son user id). */
  cashierId?: string;
  /** Plancher absolu sur created_at (ISO) — cumulé avec date/dateFrom/dateTo,
   *  jamais élargi par l'utilisateur. Sert à borner la vue d'un caissier. */
  createdAfter?: string;
  /** Acomptes uniquement : solde restant dû > 0, hors annulées/remboursées et
   *  hors demandes WhatsApp et commandes boutique (non encaissées, pas des
   *  acomptes). Filtré et paginé côté SQL via la colonne générée
   *  `orders.balance_due` + l'index partiel `idx_orders_acompte` (migration
   *  112) — aucun filtrage ni pagination en mémoire côté client. */
  acompteOnly?: boolean;
  /** Origine de la commande (`orders.source`) : 'boutique' = commandes en
   *  ligne (boutique web + appli ELM Boutique), 'whatsapp', 'pos'… */
  source?: string;
  /** Restreint aux commandes passées pour ce revendeur (`orders.reseller_id`). */
  resellerId?: string;
  /** Demander un count (parcours des lignes correspondantes). Par défaut
   *  true ; passer false quand seule la page compte. */
  withCount?: boolean;
  /** 'full' (défaut) : toutes les jointures + SKU produit. 'list' : idem sans
   *  la jointure produit (gros lots, export). */
  projection?: 'full' | 'list';
};

export async function getOrders(
  businessId: string,
  options?: GetOrdersOptions
): Promise<{ orders: Order[]; count: number }> {
  const withCount = options?.withCount ?? true;
  const selectStr = ORDERS_SELECT[options?.projection ?? 'full'];

  const term = toIlikeTerm(options?.search ?? '');
  if (term) {
    // Chemin dédié (migration 124) : `WHERE ... ILIKE ... ORDER BY created_at
    // LIMIT` laisse Postgres libre de choisir un plan qui ignore les index
    // trigram (122/123) pour un terme peu sélectif à ses yeux — correct pour
    // un mot fréquent, mais un balayage quasi complet (donc un timeout) pour
    // un terme précis ("prénom nom") dont les rares correspondances peuvent
    // être n'importe où dans un gros historique. La RPC `search_order_ids`
    // matérialise l'ensemble des correspondances (fence d'optimisation) avant
    // de trier/paginer, garantissant l'usage de l'index quelle que soit la
    // sélectivité du terme.
    return getOrdersBySearch(businessId, term, options, selectStr, withCount);
  }

  // DEUX ÉTAPES, comme le chemin de recherche : (1) les `id` de la page,
  // seuls, paginés ; (2) hydratation des commandes complètes par `.in('id')`.
  // Une requête unique `select *, items(...), payments(...), … OFFSET n LIMIT
  // 50` oblige Postgres à construire les cinq sous-requêtes latérales
  // (articles + produit, paiements, caissier, revendeur, client revendeur)
  // pour les n + 50 lignes avant d'en jeter n : coût proportionnel à la
  // profondeur de page, statement_timeout (57014) dès la page 9 de l'onglet
  // « Toutes » sur un gros historique. Sur les seuls `id`, la pagination est
  // un simple parcours de l'index (business_id, created_at DESC) ; les
  // jointures ne sont ensuite calculées que pour les 50 commandes affichées.
  let query = supabase
    .from('orders')
    // 'estimated' : count exact tant que le nombre de lignes reste sous le
    // seuil configuré côté PostgREST (db-max-rows), sinon estimation via le
    // planificateur — évite qu'un COUNT(*) exact sur TOUT l'historique d'un
    // business (onglet "Toutes", sans filtre de statut/date/recherche) ne
    // dépasse le statement_timeout et fasse échouer le chargement de la page
    // une fois l'historique volumineux. Négligeable sur les petits lots
    // (badge acompte, onglets filtrés) : le seuil n'est alors jamais atteint
    // et le count reste exact.
    .select('id', withCount ? { count: 'estimated' } : undefined)
    .eq('business_id', businessId)
    .order('created_at', { ascending: false })
    // Tie-break : des commandes importées partagent le même created_at ; sans
    // ordre total, une pagination par offset peut répéter ou sauter une ligne
    // d'une page à l'autre.
    .order('id', { ascending: false });

  if (options?.status && options.status !== 'all') {
    query = query.eq('status', options.status);
  }
  if (options?.source) {
    query = query.eq('source', options.source);
  }
  if (options?.cashierId) {
    query = query.eq('cashier_id', options.cashierId);
  }
  if (options?.resellerId) {
    query = query.eq('reseller_id', options.resellerId);
  }
  if (options?.createdAfter) {
    query = query.gte('created_at', options.createdAfter);
  }
  if (options?.acompteOnly) {
    // Acompte = solde restant dû. `balance_due` (colonne générée = total -
    // amount_paid, migration 112) rend le critère exprimable en SQL, donc
    // paginable et comptable comme n'importe quel autre onglet. 0.005 = même
    // tolérance que le calcul d'affichage (payé < total - 0.01). WhatsApp et
    // boutique en ligne exclus : ce sont des commandes non encaissées, pas des
    // acomptes (même critère que search_order_ids, migration 158).
    query = query
      .gt('balance_due', 0.005)
      .not('status', 'in', '(cancelled,refunded)')
      .not('source', 'in', '(whatsapp,boutique)');
  }
  // `date`/`dateFrom`/`dateTo` sont des dates calendaires locales (YYYY-MM-DD,
  // ex. "aujourd'hui" au fuseau du navigateur) — on les convertit en bornes
  // UTC via un Date local plutôt que de suffixer "Z" directement : un simple
  // `${date}T00:00:00Z` traiterait la date locale comme si elle était déjà en
  // UTC, décalant la fenêtre de l'offset du fuseau (ex. UTC+1 : les commandes
  // passées entre 00h00 et 01h00 locales tombaient hors de la plage "aujourd'hui").
  if (options?.date) {
    query = query
      .gte('created_at', new Date(`${options.date}T00:00:00`).toISOString())
      .lte('created_at', new Date(`${options.date}T23:59:59.999`).toISOString());
  } else {
    if (options?.dateFrom) query = query.gte('created_at', new Date(`${options.dateFrom}T00:00:00`).toISOString());
    if (options?.dateTo)   query = query.lte('created_at', new Date(`${options.dateTo}T23:59:59.999`).toISOString());
  }

  // Pas de recherche ici : `term` non vide part par getOrdersBySearch()
  // ci-dessus, avant la construction de cette requête.

  // .range() seul pour la pagination — ne jamais combiner avec .limit() sur
  // la même requête (l'un des deux écrase silencieusement l'effet de l'autre
  // selon l'ordre d'appel, cause du bug historique où offset=0 ignorait
  // totalement la pagination car `if (options?.offset)` traite 0 comme faux).
  if (options?.limit) {
    const offset = options.offset ?? 0;
    query = query.range(offset, offset + options.limit - 1);
  }

  const { data, error, count } = await query;
  if (error) throw new Error(error.message);
  const ids = ((data ?? []) as unknown as Array<{ id: string }>).map((r) => r.id);
  return { orders: await hydrateOrders(ids, selectStr), count: count ?? 0 };
}

/** Hydrate des commandes complètes (jointures items/payments/cashier/reseller)
 *  à partir d'ids déjà triés/paginés — requête triviale sur un lot ≤ limit.
 *  Par lots de 200 : l'export d'historique (handlePrintHistory) peut demander
 *  jusqu'à HISTORY_PRINT_LIMIT lignes, et un `.in('id', ids)` unique avec des
 *  milliers d'UUID construirait une URL de requête excessive. `.in()` ne
 *  garantit pas l'ordre : on retrie selon l'ordre des ids reçus. */
async function hydrateOrders(ids: string[], selectStr: string): Promise<Order[]> {
  if (ids.length === 0) return [];
  const CHUNK_SIZE = 200;
  const chunks: string[][] = [];
  for (let i = 0; i < ids.length; i += CHUNK_SIZE) chunks.push(ids.slice(i, i + CHUNK_SIZE));
  const results = await Promise.all(
    chunks.map((chunk) => supabase.from('orders').select(selectStr).in('id', chunk)),
  );
  for (const r of results) if (r.error) throw new Error(r.error.message);
  const data = results.flatMap((r) => r.data ?? []);
  const byId = new Map((data as unknown as Order[]).map((o) => [o.id, o]));
  return ids.map((id) => byId.get(id)).filter((o): o is Order => o != null);
}

/** Chemin de recherche de getOrders (migration 124) : la RPC `search_order_ids`
 *  matérialise et pagine les `id` correspondants (fence d'optimisation
 *  garantissant l'usage des index trigram quelle que soit la sélectivité du
 *  terme), puis hydrateOrders() charge les commandes complètes. */
async function getOrdersBySearch(
  businessId: string,
  term: string,
  options: GetOrdersOptions | undefined,
  selectStr: string,
  withCount: boolean,
): Promise<{ orders: Order[]; count: number }> {
  const limit  = options?.limit ?? 50;
  const offset = options?.offset ?? 0;
  const { dateFromIso, dateToIso } = toUtcBounds(options);

  const { data: idRows, error: idError } = await supabase.rpc('search_order_ids' as never, {
    p_business_id:    businessId,
    p_search:         term,
    p_status:         options?.status && options.status !== 'all' ? options.status : undefined,
    p_acompte_only:   options?.acompteOnly ?? false,
    p_date_from:      dateFromIso,
    p_date_to:        dateToIso,
    p_cashier_id:     options?.cashierId ?? undefined,
    p_created_after:  options?.createdAfter ?? undefined,
    p_limit:          limit,
    p_offset:         offset,
    // Omis hors onglet « En ligne » : la signature sans p_source (migration
    // 124) reste ainsi appelable tant que la 158 n'est pas appliquée.
    ...(options?.source ? { p_source: options.source } : {}),
    // Idem pour le filtre revendeur (migration 165).
    ...(options?.resellerId ? { p_reseller_id: options.resellerId } : {}),
  } as never);
  if (idError) throw new Error(idError.message);

  const rows = (idRows ?? []) as unknown as Array<{ id: string; total_count: number }>;
  if (rows.length === 0) return { orders: [], count: 0 };

  const orders = await hydrateOrders(rows.map((r) => r.id), selectStr);
  return { orders, count: withCount ? rows[0].total_count : orders.length };
}

/** Même précédence et même conversion locale→UTC que le chemin non-recherche
 *  de getOrders (`date` prime sur `dateFrom`/`dateTo` s'il est fourni). */
function toUtcBounds(options: GetOrdersOptions | undefined): { dateFromIso?: string; dateToIso?: string } {
  const dateFromIso = options?.date
    ? new Date(`${options.date}T00:00:00`).toISOString()
    : options?.dateFrom ? new Date(`${options.dateFrom}T00:00:00`).toISOString() : undefined;
  const dateToIso = options?.date
    ? new Date(`${options.date}T23:59:59.999`).toISOString()
    : options?.dateTo ? new Date(`${options.dateTo}T23:59:59.999`).toISOString() : undefined;
  return { dateFromIso, dateToIso };
}

export interface OrderFilterTotals {
  count:      number;
  total:      number;
  amountPaid: number;
  balanceDue: number;
}

/** Totaux de TOUTES les commandes correspondant aux mêmes filtres que
 *  getOrders (pas seulement la page chargée) — RPC `order_filter_totals`,
 *  migration 165. Annulées/remboursées exclues hors filtre de statut. */
export async function getOrderFilterTotals(
  businessId: string,
  options?: Omit<GetOrdersOptions, 'limit' | 'offset' | 'withCount' | 'projection'>,
): Promise<OrderFilterTotals> {
  const { dateFromIso, dateToIso } = toUtcBounds(options);
  const { data, error } = await supabase.rpc('order_filter_totals' as never, {
    p_business_id:   businessId,
    p_search:        toIlikeTerm(options?.search ?? '') || undefined,
    p_status:        options?.status && options.status !== 'all' ? options.status : undefined,
    p_acompte_only:  options?.acompteOnly ?? false,
    p_date_from:     dateFromIso,
    p_date_to:       dateToIso,
    p_cashier_id:    options?.cashierId ?? undefined,
    p_created_after: options?.createdAfter ?? undefined,
    p_source:        options?.source ?? undefined,
    p_reseller_id:   options?.resellerId ?? undefined,
  } as never);
  if (error) throw new Error(error.message);
  const row = ((data ?? []) as unknown as Array<{ order_count: number; total: number; amount_paid: number; balance_due: number }>)[0];
  return {
    count:      Number(row?.order_count ?? 0),
    total:      Number(row?.total ?? 0),
    amountPaid: Number(row?.amount_paid ?? 0),
    balanceDue: Number(row?.balance_due ?? 0),
  };
}

export async function getOrderById(id: string): Promise<Order> {
  return q<Order>(
    supabase
      .from('orders')
      .select(`*, items:order_items(*, product:products(sku)), payments(*), cashier:cashier_id(id, full_name, email), reseller:resellers!reseller_id(id, name, type), reseller_client:reseller_clients!reseller_client_id(id, name, phone)`)
      .eq('id', id)
      .single() as never,
  );
}

// ─── Annulation (restaure stock + coupon en transaction) ─────────────────────

/** Les paiements ont changé depuis que l'écran a chargé la commande : rien n'est enregistré, l'écran doit la relire. */
export class OrderChangedError extends Error {}

/**
 * `seenPaid` : total déjà payé affiché à l'écran. Un versement encaissé entre-temps serait compté
 * comme rendu au client sans que personne n'ait dit de le rendre (migration 228).
 */
export async function cancelOrder(orderId: string, seenPaid: number): Promise<void> {
  const { error } = await supabase.rpc('cancel_order', { p_order_id: orderId, p_seen_paid: seenPaid });
  if (error?.hint === 'order_changed') throw new OrderChangedError(error.message);
  if (error) throw new Error(error.message);
}

// ─── Édition d'une commande NON encaissée (pending, 0 paiement) ──────────────

export interface UpdatePendingOrderInput {
  items: Array<{
    product_id: string;
    variant_id?: string | null;
    name: string;
    price: number;
    quantity: number;
    notes?: string | null;
  }>;
  tax_rate: number;
  tax_inclusive?: boolean;
  customer_name?: string | null;
  customer_phone?: string | null;
  notes?: string | null;
  /** Remplace la remise de la commande (0 pour la retirer). Omis = inchangée. */
  discount_amount?: number;
  /** Détache le coupon appliqué (code, notes, compteur d'utilisation libéré). */
  remove_coupon?: boolean;
}

export async function updatePendingOrder(orderId: string, input: UpdatePendingOrderInput): Promise<Order> {
  return q<Order>(supabase.rpc('update_pending_order', {
    p_order_id:        orderId,
    p_items:           input.items as never,
    p_tax_rate:        input.tax_rate,
    p_tax_inclusive:   input.tax_inclusive ?? false,
    p_customer_name:   input.customer_name  ?? undefined,
    p_customer_phone:  input.customer_phone ?? undefined,
    p_notes:           input.notes          ?? undefined,
    p_discount_amount: input.discount_amount ?? undefined,
    p_remove_coupon:   input.remove_coupon    ?? false,
  }) as never);
}

// ─── Remboursement ───────────────────────────────────────────────────────────

export interface RefundInput {
  orderId: string;
  amount: number;
  reason?: string;
  refundedBy?: string;
}

export async function refundOrder(input: RefundInput): Promise<void> {
  await q(supabase.rpc('refund_order', {
    p_order_id:    input.orderId,
    p_amount:      input.amount,
    p_reason:      input.reason ?? undefined,
    p_refunded_by: input.refundedBy ?? undefined,
  }));
}

export async function getRefundsForOrder(orderId: string): Promise<Refund[]> {
  return q<Refund[]>(
    supabase.from('refunds').select('*').eq('order_id', orderId).order('refunded_at', { ascending: false }),
  );
}

export interface OverdueAcompte {
  id:             string;
  created_at:     string;
  balance_due:    number;
  total:          number;
  customer_name:  string | null;
  customer_phone: string | null;
  reseller_id:    string | null;
  days_old:       number;
  /** Comment le rapprochement a été fait : 'reseller' | 'reseller_client' | 'phone' | 'name'. */
  matched_on:     'reseller' | 'reseller_client' | 'phone' | 'name';
}

/**
 * Le plus ancien acompte impayé rattaché à cette partie (client rapproché par
 * téléphone puis par nom exact ; revendeur / client de revendeur rapproché par
 * id), créé il y a plus de `days` jours. Passe par la RPC SECURITY DEFINER
 * `overdue_acompte_for_customer` (migrations 114-115) pour voir aussi les
 * acomptes pris par un autre caissier. Renvoie `null` si aucun.
 */
export async function findOverdueAcompte(
  businessId: string,
  party: {
    name?: string | null;
    phone?: string | null;
    resellerId?: string | null;
    resellerClientId?: string | null;
  },
  days = 7,
): Promise<OverdueAcompte | null> {
  const name             = (party.name  ?? '').trim();
  const phone            = (party.phone ?? '').trim();
  const resellerId       = party.resellerId       ?? undefined;
  const resellerClientId = party.resellerClientId ?? undefined;
  if (!name && !phone && !resellerId && !resellerClientId) return null;

  const { data, error } = await supabase.rpc('overdue_acompte_for_customer' as never, {
    p_business_id:        businessId,
    p_name:              name  || undefined,
    p_phone:             phone || undefined,
    p_reseller_id:        resellerId,
    p_reseller_client_id: resellerClientId,
    p_days:              days,
  } as never);
  if (error) throw new Error((error as { message?: string }).message ?? 'Erreur lors de la vérification des acomptes');
  const rows = (data ?? []) as unknown as OverdueAcompte[];
  return rows[0] ?? null;
}

// ─── Livraison / Picking ─────────────────────────────────────────────────────

/**
 * Seulement les commandes qui ont réellement quelque chose à remettre : une
 * vente comptoir (le client repart avec) garde delivery_status 'pending' par
 * défaut et noierait la file. Livraison = commande rapide / canal livraison,
 * commandes boutique (retrait ou livraison), WhatsApp, ou livreur assigné.
 */
const DELIVERY_QUEUE_FILTER =
  'order_channel.eq.livraison,delivery_type.not.is.null,livreur_id.not.is.null,source.in.(boutique,public,whatsapp)';

/**
 * Taille de la file de livraison et date de la plus ancienne commande en
 * attente — pour le badge de navigation et le rappel à la clôture de caisse.
 * Même périmètre que `getOrdersForDelivery`, sans charger les articles.
 */
export async function getDeliveryQueueSummary(
  businessId: string,
  opts?: { since?: string; sinceDays?: number },
): Promise<{ count: number; oldestAt: string | null }> {
  const since = opts?.since
    ?? new Date(Date.now() - (opts?.sinceDays ?? 60) * 86_400_000).toISOString();
  const { data, count, error } = await supabase
    .from('orders')
    .select('created_at', { count: 'exact' })
    .eq('business_id', businessId)
    .in('status', ['paid', 'pending'])
    .neq('delivery_status', 'delivered')
    .neq('source', 'scolarite')
    .or(DELIVERY_QUEUE_FILTER)
    .gte('created_at', since)
    .order('created_at', { ascending: true })
    .limit(1);
  if (error) throw error;
  return { count: count ?? 0, oldestAt: data?.[0]?.created_at ?? null };
}

/**
 * Commandes payées en attente de livraison, avec barcode produit pour le scan.
 *
 * `orders.delivery_status` vaut `'pending'` par défaut sur TOUTE commande (même
 * une vente comptoir sans rien à livrer) : sans bornes, `delivery_status <>
 * 'delivered'` sélectionne tout l'historique des ventes et la jointure
 * order_items+products fait dépasser le statement_timeout (erreur 57014).
 * On borne donc à une fenêtre récente + un plafond de lignes — une file de
 * picking n'a jamais besoin de plus. Index dédié : migration 099.
 */
export async function getOrdersForDelivery(
  businessId: string,
  opts?: { sinceDays?: number; limit?: number },
): Promise<Order[]> {
  const sinceDays = opts?.sinceDays ?? 60;
  const limit     = opts?.limit ?? 500;
  const since     = new Date(Date.now() - sinceDays * 86_400_000).toISOString();
  return q<Order[]>(
    supabase
      .from('orders')
      .select(`
        *,
        cashier:cashier_id(id, full_name),
        items:order_items(
          *,
          product:products(id, barcode, image_url)
        )
      `)
      .eq('business_id', businessId)
      .in('status', ['paid', 'pending'])
      .neq('delivery_status', 'delivered')
      // Frais de scolarité (migration 171) : des commandes sans colis à livrer
      .neq('source', 'scolarite')
      .or(DELIVERY_QUEUE_FILTER)
      .gte('created_at', since)
      .order('created_at', { ascending: true })
      .limit(limit) as never,
  );
}

/**
 * « Mes livraisons » d'un compte livreur (migration 204) : commandes attribuées à
 * ses fiches livreur, à sortir ou en route, + celles livrées depuis 24 h.
 * La RLS (orders_select → is_my_livreur) ne lui renvoie de toute façon que les siennes.
 */
export async function getMyDeliveries(businessId: string, userId: string): Promise<Order[]> {
  const mine = await q<{ id: string }[]>(
    supabase.from('livreurs').select('id').eq('business_id', businessId).eq('user_id', userId) as never,
  );
  const ids = (mine ?? []).map((l) => l.id);
  if (ids.length === 0) return [];
  const since = new Date(Date.now() - 86_400_000).toISOString();
  return q<Order[]>(
    supabase
      .from('orders')
      .select('*, items:order_items(*), payments(*)')
      .eq('business_id', businessId)
      .in('livreur_id', ids)
      .in('status', ['paid', 'pending'])
      .or(`delivery_status.in.(assigned,out_for_delivery,pending,picking),delivered_at.gte.${since}`)
      .order('created_at', { ascending: true })
      .limit(200) as never,
  );
}

/**
 * Ventes de caisse « Emporter » / « Livraison » du jour (`today` : son début), hors annulées et
 * remboursées, + celles de la veille pas encore remises, ou remises depuis minuit.
 */
export async function getTakeawayOrders(businessId: string, today: Date): Promise<Order[]> {
  const yesterday = new Date(today);
  yesterday.setDate(yesterday.getDate() - 1);
  const todayIso = today.toISOString();
  return q<Order[]>(
    supabase
      .from('orders')
      .select('*, items:order_items(*)')
      .eq('business_id', businessId)
      .in('order_channel', ['emporter', 'livraison'])
      .in('status', ['paid', 'pending'])
      .gte('created_at', yesterday.toISOString())
      .or(`created_at.gte.${todayIso},delivery_status.neq.delivered,delivered_at.gte.${todayIso}`)
      .order('created_at', { ascending: false }) as never,
  );
}

/** Commande à emporter / en livraison prête à être remise (migration 228) */
export async function markOrderReady(orderId: string): Promise<void> {
  await q(supabase.rpc('mark_order_ready', { p_order_id: orderId }));
}

export async function startOrderPicking(orderId: string): Promise<void> {
  await q(supabase.rpc('start_order_picking', { p_order_id: orderId }));
}

export async function confirmOrderDelivery(orderId: string, deliveredBy: string): Promise<void> {
  await q(supabase.rpc('confirm_order_delivery', {
    p_order_id:     orderId,
    p_delivered_by: deliveredBy,
  }));
}

/**
 * Frais de livraison fixés par la boutique (migration 217), avant l'encaissement.
 * `client_notified` false : aucun téléphone du client à prévenir.
 */
export async function setOrderDeliveryFee(
  orderId: string, fee: number,
): Promise<{ delivery_fee: number; total: number; client_notified: boolean }> {
  const { data, error } = await supabase.rpc('set_order_delivery_fee', { p_order_id: orderId, p_fee: fee });
  if (error) throw new Error(error.message);
  return data as unknown as { delivery_fee: number; total: number; client_notified: boolean };
}

export interface HandoverResult {
  ok: boolean;
  error?: 'code_required' | 'wrong_code';
  /** 0 : plus d'essai, seule la livraison sans code (avec motif) reste possible */
  attempts_left?: number;
}

/**
 * « Livrée » avec le code du client (migration 213). Sans code ni motif : livre la
 * commande si elle n'a pas de code, sinon répond `code_required`.
 */
export async function confirmOrderHandover(
  orderId: string, deliveredBy: string, proof: { code?: string; noCodeReason?: string } = {},
): Promise<HandoverResult> {
  const { data, error } = await supabase.rpc('confirm_order_handover', {
    p_order_id:       orderId,
    p_code:           proof.code,
    p_no_code_reason: proof.noCodeReason,
  });
  if (!error) return data as unknown as HandoverResult;
  // Migration 213 absente : « Livrée » sans code, comme avant
  if (error.code !== 'PGRST202' && error.code !== '42883') throw new Error(error.message);
  await confirmOrderDelivery(orderId, deliveredBy);
  return { ok: true };
}

/**
 * Où était le livreur à « Livrée » (migration 215), envoyé après la livraison. Un plus :
 * un échec (réseau, migration absente) ne remet pas la livraison en cause.
 */
export async function recordHandoverLocation(
  orderId: string, position: { latitude: number; longitude: number; accuracy: number },
): Promise<void> {
  try {
    await supabase.rpc('record_handover_location', {
      p_order_id:   orderId,
      p_latitude:   position.latitude,
      p_longitude:  position.longitude,
      p_accuracy_m: position.accuracy,
    });
  } catch { /* la commande est déjà livrée */ }
}

// ─── Paiement complémentaire (solde acompte) ─────────────────────────────────

export interface CompletePaymentInput {
  orderId: string;
  method: string;
  amount: number;
}

export async function completeOrderPayment(input: CompletePaymentInput): Promise<void> {
  await q(supabase.rpc('complete_order_payment', {
    p_order_id: input.orderId,
    p_method:   input.method,
    p_amount:   input.amount,
  }));
}

/** État minimal des commandes d'alertes affichées (nettoyage des notifications traitées) */
export interface OrderAlertState {
  id: string;
  status: string;
  delivery_type: string | null;
  delivery_status: string | null;
  livreur_id: string | null;
  delivery_failed_at: string | null;
}

export async function getOrderAlertStates(ids: string[]): Promise<OrderAlertState[]> {
  if (ids.length === 0) return [];
  const { data, error } = await supabase
    .from('orders')
    .select('id, status, delivery_type, delivery_status, livreur_id, delivery_failed_at')
    .in('id', ids);
  if (error) throw error;
  return (data ?? []) as unknown as OrderAlertState[];
}
