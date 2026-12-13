import { supabase } from './client';
import { fetchAllRows } from './fetch-all';
import type { AnalyticsSummary, DailyStat, TopProduct } from '../../types';
import { addDays, format, subDays } from 'date-fns';
import { fr } from 'date-fns/locale';

// --- Période des stats ----------------------------------------------------------

/**
 * Période d'une requête de stats : un nombre = jours à remonter (de `today - n`
 * 00:00 jusqu'à maintenant, 0 = aujourd'hui) ; ou des bornes explicites, `end`
 * EXCLUSIF (YYYY-MM-DD), pour une période close comme « mois dernier ».
 */
export type StatsPeriod = number | { start: string; end?: string | null };

/** Borne de fin « ouverte » : les périodes glissantes vont jusqu'à maintenant. */
const OPEN_END = '9999-12-31';

export function periodBounds(p: StatsPeriod, now = new Date()): { start: string; end: string } {
  if (typeof p === 'number') return { start: format(subDays(now, p), 'yyyy-MM-dd'), end: OPEN_END };
  return { start: p.start, end: p.end ?? OPEN_END };
}

export async function getAnalyticsSummary(
  businessId: string,
  days: StatsPeriod = 30
): Promise<AnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);

  // Paginé (fetchAllRows) : au-delà de 1000 lignes PostgREST tronque sans erreur.
  // Tri par created_at (indexé avec business_id) + id pour un ordre total : trier
  // sur id seul faisait parcourir la clé primaire de TOUTES les entreprises →
  // statement timeout sur un vrai volume. Lignes et paiements sont embarqués
  // dans chaque commande (le plafond de 1000 ne porte que sur les commandes),
  // au lieu d'interroger order_items / payments, qui n'ont pas de business_id.
  const [orderRows, serviceOrderRows] = await Promise.all([
    fetchAllRows((from, to) => supabase
      .from('orders')
      .select(`
        id, total, amount_paid, status, source, created_at,
        items:order_items(product_id, name, quantity, total, product:products(cost_price)),
        payments(method, amount)
      `)
      .eq('business_id', businessId)
      .in('status', ['paid', 'pending'])
      .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`)
      .order('created_at')
      .order('id')
      .range(from, to)),

    // Prestations payées (datées au paiement) + terminées non soldées (datées à la création)
    fetchAllRows((from, to) => supabase
      .from('service_orders')
      .select(`
        id, status, total, paid_amount, paid_at, created_at,
        items:service_order_items(service_id, name, quantity, total)
      `)
      .eq('business_id', businessId)
      .or(`and(status.eq.paye,paid_at.gte.${startDate},paid_at.lt.${endDate}),and(status.eq.termine,created_at.gte.${startDate},created_at.lt.${endDate})`)
      .order('created_at')
      .order('id')
      .range(from, to)),
  ]);

  type OrderItemRow   = { product_id: string; name: string; quantity: number; total: number; product: { cost_price: number | null } | null };
  type ServiceItemRow = { service_id: string | null; name: string; quantity: number; total: number };
  type PaymentRow     = { method: string | null; amount: number };
  const ordersFull   = orderRows as unknown as Array<BilledOrderRow & { items: OrderItemRow[] | null; payments: PaymentRow[] | null }>;
  const servicesFull = serviceOrderRows as unknown as Array<BilledServiceRow & { items: ServiceItemRow[] | null }>;

  const { orders: billedOrders, services: billedServices } = splitBilled(ordersFull, servicesFull);
  const orders        = billedOrders.filter((o) => o.status === 'paid');
  const serviceOrders = billedServices.filter((o) => o.status === 'paye');

  const total_sales = orders.reduce((sum, o) => sum + Number(o.total), 0) +
    serviceOrders.reduce((sum, o) => sum + Number(o.paid_amount ?? o.total), 0);
  const order_count = orders.length + serviceOrders.length;
  const avg_order_value = order_count > 0 ? total_sales / order_count : 0;

  // Build daily stats
  const dailyMap = new Map<string, DailyStat>();
  const day = (date: string) => {
    let s = dailyMap.get(date);
    if (!s) {
      s = { date, total_sales: 0, order_count: 0, avg_order_value: 0, billed_sales: 0, collected_sales: 0, billed_count: 0, billed_services: 0 };
      dailyMap.set(date, s);
    }
    return s;
  };
  for (const o of billedOrders) {
    const s = day(o.created_at.slice(0, 10));
    s.billed_sales!    += Number(o.total);
    s.collected_sales! += orderCollected(o);
    s.billed_count!    += 1;
    if (o.status === 'paid') { s.total_sales += Number(o.total); s.order_count += 1; }
  }
  for (const o of billedServices) {
    const paid = o.status === 'paye';
    const s = day(((paid ? o.paid_at : null) ?? o.created_at).slice(0, 10));
    s.billed_sales!    += Number(o.total);
    s.collected_sales! += serviceCollected(o);
    s.billed_count!    += 1;
    s.billed_services! += Number(o.total);
    if (paid) { s.total_sales += Number(o.paid_amount ?? o.total); s.order_count += 1; }
  }

  const billed_total    = Array.from(dailyMap.values()).reduce((s, d) => s + (d.billed_sales ?? 0), 0);
  const collected_total = Array.from(dailyMap.values()).reduce((s, d) => s + (d.collected_sales ?? 0), 0);
  const billed_count    = billedOrders.length + billedServices.length;

  const daily_stats: DailyStat[] = Array.from(dailyMap.values())
    .map((s) => ({
      ...s,
      avg_order_value: s.order_count > 0 ? s.total_sales / s.order_count : 0,
    }))
    .sort((a, b) => a.date.localeCompare(b.date));

  // Build top products
  // Top produits / marge : ventes finalisées seulement (comme avant).
  const itemRows = (orders as typeof ordersFull).flatMap((o) => o.items ?? []);
  const serviceItemRows = (serviceOrders as typeof servicesFull).flatMap((o) => o.items ?? []);
  const productMap = new Map<string, TopProduct>();
  const gross_margin = { revenue_with_cost: 0, cost: 0, revenue_total: 0 };
  for (const item of itemRows) {
    const unitCost = item.product?.cost_price ?? null;
    gross_margin.revenue_total += Number(item.total);
    if (unitCost != null) {
      gross_margin.revenue_with_cost += Number(item.total);
      gross_margin.cost += Number(item.quantity) * Number(unitCost);
    }
    const existing = productMap.get(item.product_id) ?? {
      product_id: item.product_id,
      name: item.name,
      quantity_sold: 0,
      revenue: 0,
      unit_cost: unitCost == null ? null : Number(unitCost),
    };
    existing.quantity_sold += item.quantity;
    existing.revenue += item.total;
    productMap.set(item.product_id, existing);
  }
  for (const item of serviceItemRows) {
    const key = item.service_id ? `service:${item.service_id}` : `service:${item.name}`;
    const existing = productMap.get(key) ?? {
      product_id: key,
      name: item.name,
      quantity_sold: 0,
      revenue: 0,
    };
    existing.quantity_sold += item.quantity;
    existing.revenue += item.total;
    productMap.set(key, existing);
  }

  // Classement par QUANTITÉ vendue (pas par montant) : un article 10× plus cher ne
  // doit pas passer devant un article plus vendu — et c'est ce qui guide le stock.
  const top_products = Array.from(productMap.values())
    .sort((a, b) => b.quantity_sold - a.quantity_sold || b.revenue - a.revenue)
    .slice(0, 10);

  // Encaissements par moyen de paiement, sur les mêmes ventes que « Encaissé ».
  const methodMap = new Map<string, PaymentMethodStat>();
  for (const o of billedOrders as typeof ordersFull) {
    for (const pay of o.payments ?? []) {
      const method = pay.method || 'autre';
      const e = methodMap.get(method) ?? { method, amount: 0, count: 0 };
      e.amount += Number(pay.amount);
      e.count  += 1;
      methodMap.set(method, e);
    }
  }
  const payment_methods = Array.from(methodMap.values()).filter((m) => m.amount > 0).sort((x, y) => y.amount - x.amount);

  return {
    total_sales, order_count, avg_order_value,
    billed_total, collected_total, billed_count, gross_margin, payment_methods,
    top_products, daily_stats,
  };
}

// --- Répartition des encaissements par moyen de paiement --------------------

export interface PaymentMethodStat {
  method: string;
  amount: number;
  count:  number;
}

// --- CA facturé / encaissé — règles partagées (période courante + précédente) --

type BilledOrderRow   = { total: number; amount_paid: number | null; status: string; source: string | null; created_at: string };
type BilledServiceRow = { status: string; total: number; paid_amount: number | null; paid_at: string | null; created_at: string };

/** Commandes en ligne en attente = pas encore une vente (même critère que les acomptes, migration 158). */
const ONLINE_SOURCES = ['whatsapp', 'boutique'];

/**
 * Garde les ventes qui comptent dans le CA facturé : commandes payées, commandes
 * en attente hors canaux en ligne (acompte / vente à crédit), prestations payées
 * ou terminées.
 */
function splitBilled(orders: BilledOrderRow[], services: BilledServiceRow[]) {
  return {
    orders:   orders.filter((o) => o.status === 'paid' || !ONLINE_SOURCES.includes(o.source ?? '')),
    services,
  };
}

/** Une commande payée est soldée ; sinon `amount_paid` (maintenu par trigger, migration 112), plafonné au total. */
function orderCollected(o: BilledOrderRow): number {
  const total = Number(o.total);
  return o.status === 'paid' ? total : Math.min(total, Number(o.amount_paid ?? 0));
}

function serviceCollected(o: BilledServiceRow): number {
  const total = Number(o.total);
  if (o.status === 'paye') return Number(o.paid_amount ?? total);
  return Math.min(total, Number(o.paid_amount ?? 0));
}

// --- Ventes d'un produit sur une période ------------------------------------

export interface ProductSalesResult {
  quantity_sold: number;
  revenue:       number;
  order_count:   number;
}

/**
 * Quantité vendue + CA + nombre de commandes pour UN produit entre deux dates
 * (bornes calendaires locales incluses). Ne compte que les ventes finalisées
 * (orders.status = 'paid'), cohérent avec le reste des stats.
 */
export async function getProductSales(
  businessId: string,
  productId:  string,
  fromDate:   string,   // 'YYYY-MM-DD' (locale)
  toDate:     string,   // 'YYYY-MM-DD' (locale, borne incluse)
): Promise<ProductSalesResult> {
  const startISO = new Date(`${fromDate}T00:00:00`).toISOString();
  const endISO   = new Date(`${toDate}T23:59:59.999`).toISOString();

  const { data, error } = await supabase
    .from('order_items')
    .select('quantity, total, order_id, order:orders!inner(business_id, status, created_at)')
    .eq('product_id', productId)
    .eq('order.business_id', businessId)
    .eq('order.status', 'paid')
    .gte('order.created_at' as never, startISO)
    .lte('order.created_at' as never, endISO);

  if (error) throw new Error(error.message);

  const rows = (data ?? []) as Array<{ quantity: number; total: number; order_id: string }>;
  return {
    quantity_sold: rows.reduce((s, r) => s + Number(r.quantity), 0),
    revenue:       rows.reduce((s, r) => s + Number(r.total), 0),
    order_count:   new Set(rows.map((r) => r.order_id)).size,
  };
}

// --- Reseller stats ----------------------------------------------------------

export interface ResellerStat {
  reseller_id: string;
  name: string;
  revenue: number;
  order_count: number;
}

export interface ResellerClientStat {
  client_id: string;
  name: string;
  reseller_name: string;
  revenue: number;
  order_count: number;
}

export async function getResellerStats(
  businessId: string,
  days: StatsPeriod = 30
): Promise<ResellerStat[]> {
  const { start: startDate, end: endDate } = periodBounds(days);

  const { data, error } = await supabase
    .from('orders')
    .select('total, reseller_id, reseller:resellers!reseller_id(name)')
    .eq('business_id', businessId)
    .eq('status', 'paid')
    .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`)
    .not('reseller_id', 'is', null) as unknown as {
      data: Array<{ total: number; reseller_id: string; reseller: { name: string } | null }> | null;
      error: unknown;
    };

  if (error) throw error;

  const map = new Map<string, ResellerStat>();
  for (const row of data ?? []) {
    if (!row.reseller_id || !row.reseller) continue;
    const existing = map.get(row.reseller_id) ?? {
      reseller_id: row.reseller_id,
      name: row.reseller.name,
      revenue: 0,
      order_count: 0,
    };
    existing.revenue += row.total;
    existing.order_count += 1;
    map.set(row.reseller_id, existing);
  }

  return Array.from(map.values()).sort((a, b) => b.revenue - a.revenue);
}

export async function getResellerClientStats(
  businessId: string,
  days: StatsPeriod = 30
): Promise<ResellerClientStat[]> {
  const { start: startDate, end: endDate } = periodBounds(days);

  const { data, error } = await supabase
    .from('orders')
    .select(`
      total,
      reseller_client_id,
      client:reseller_clients!reseller_client_id(name),
      reseller:resellers!reseller_id(name)
    `)
    .eq('business_id', businessId)
    .eq('status', 'paid')
    .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`)
    .not('reseller_client_id', 'is', null) as unknown as {
      data: Array<{
        total: number;
        reseller_client_id: string;
        client: { name: string } | null;
        reseller: { name: string } | null;
      }> | null;
      error: unknown;
    };

  if (error) throw error;

  const map = new Map<string, ResellerClientStat>();
  for (const row of data ?? []) {
    if (!row.reseller_client_id || !row.client) continue;
    const existing = map.get(row.reseller_client_id) ?? {
      client_id: row.reseller_client_id,
      name: row.client.name,
      reseller_name: row.reseller?.name ?? '-',
      revenue: 0,
      order_count: 0,
    };
    existing.revenue += row.total;
    existing.order_count += 1;
    map.set(row.reseller_client_id, existing);
  }

  return Array.from(map.values()).sort((a, b) => b.revenue - a.revenue);
}

// --- Coupon / promo stats -----------------------------------------------------

export interface CouponUsageDetail {
  order_id: string;
  created_at: string;
  /** Phrase complète en français décrivant cette utilisation (qui, pour qui, quoi, combien) */
  description: string;
}

export interface CouponStat {
  coupon_code: string;
  usage_count: number;
  /** Quantité d'articles offerts (coupons de type free_item uniquement) */
  offered_quantity: number;
  /** Unité de vente du produit offert (carton, pièce, etc.) */
  offered_unit: string | null;
  /** Valeur monétaire de la remise : quantité offerte × prix de vente du produit
   *  (ou somme de discount_amount pour les coupons %/montant fixe) */
  total_discount: number;
  revenue: number;
  /** Étiquette courte affichée sous le montant (ex: "Ventes de MAGGI TABLETTE") —
   *  affichée en permanence pour qu'on n'ait pas à deviner ce que "revenue" mesure ici. */
  revenue_label: string;
  /** Phrase complète expliquant ce que représente `revenue` pour ce coupon précis
   *  (le calcul diffère selon le type de coupon — éviter toute ambiguïté sur "CA") */
  revenue_description: string;
  /** Détail de chaque commande ayant utilisé ce coupon, la plus récente en premier */
  usages: CouponUsageDetail[];
}

interface CouponOrderRow {
  id: string;
  created_at: string;
  coupon_code: string;
  coupon_codes: string[] | null;
  discount_amount: number;
  total: number;
  customer_name: string | null;
  cashier: { full_name: string } | null;
}

function formatFcfa(n: number): string {
  return `${Math.round(n).toLocaleString('fr-FR')} FCFA`;
}

export async function getCouponStats(
  businessId: string,
  days: StatsPeriod = 30
): Promise<CouponStat[]> {
  const { start: startDate, end: endDate } = periodBounds(days);

  const { data, error } = await supabase
    .from('orders')
    .select('id, created_at, coupon_code, coupon_codes, discount_amount, total, customer_name, cashier:users!cashier_id(full_name)')
    .eq('business_id', businessId)
    .eq('status', 'paid')
    .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`)
    .not('coupon_code', 'is', null) as unknown as {
      data: CouponOrderRow[] | null;
      error: unknown;
    };

  if (error) throw error;
  const orders = data ?? [];
  if (orders.length === 0) return [];

  const map = new Map<string, CouponStat>();
  const orderIdsByCode = new Map<string, string[]>();
  const orderById = new Map(orders.map((o) => [o.id, o]));

  for (const row of orders) {
    const codes = new Set<string>(row.coupon_codes ?? []);
    if (row.coupon_code) codes.add(row.coupon_code);

    for (const code of codes) {
      const existing = map.get(code) ?? {
        coupon_code: code,
        usage_count: 0,
        offered_quantity: 0,
        offered_unit: null,
        total_discount: 0, // filled in below — offered_quantity × prix de vente for free_item coupons
        revenue: 0, // filled in below — either from the linked product's sales, or the order totals as fallback
        revenue_label: '',
        revenue_description: '',
        usages: [],
      };
      existing.usage_count += 1;
      existing.total_discount += row.discount_amount ?? 0;
      map.set(code, existing);

      const ids = orderIdsByCode.get(code) ?? [];
      ids.push(row.id);
      orderIdsByCode.set(code, ids);
    }
  }

  // Coupons of type "free_item" tie a revenue figure to their linked product's actual
  // sales, not the total of orders that happened to use them (those orders often bundle
  // unrelated products, e.g. a wholesale order redeeming a "free item" promo alongside
  // other unrelated purchases).
  const { data: couponRows } = await supabase
    .from('coupons')
    .select('code, type, free_item_product_id')
    .eq('business_id', businessId)
    .in('code', Array.from(map.keys())) as unknown as {
      data: Array<{ code: string; type: string; free_item_product_id: string | null }> | null;
    };
  const couponByCode = new Map((couponRows ?? []).map((c) => [c.code, c]));

  const productScoped: Array<{ code: string; productId: string; orderIds: string[] }> = [];
  for (const [code, orderIds] of orderIdsByCode) {
    const coupon = couponByCode.get(code);
    if (coupon?.type === 'free_item' && coupon.free_item_product_id) {
      productScoped.push({ code, productId: coupon.free_item_product_id, orderIds });
    } else {
      const stat = map.get(code)!;
      stat.revenue = orderIds.reduce((sum, id) => sum + (orderById.get(id)?.total ?? 0), 0);
      stat.revenue_label = 'Total des commandes concernées';
      stat.revenue_description = `Montant total (TTC) des ${orderIds.length} commande${orderIds.length > 1 ? 's' : ''} ayant utilisé le coupon ${code} — ce n'est pas la valeur de la remise, mais le total payé par les clients sur ces commandes, articles hors coupon compris.`;
      stat.usages = orderIds.map((id): CouponUsageDetail => {
        const o = orderById.get(id)!;
        const who = o.cashier?.full_name ?? 'un caissier inconnu';
        const forWhom = o.customer_name ? `pour ${o.customer_name}` : 'pour un client non renseigné';
        const dateStr = format(new Date(o.created_at), "d MMM yyyy 'à' HH:mm", { locale: fr });
        const ref = id.slice(0, 8).toUpperCase();
        const remisePart = o.discount_amount > 0
          ? `, avec une remise de ${formatFcfa(o.discount_amount)} appliquée grâce au coupon ${code}`
          : ` (le coupon ${code} était appliqué mais n'a réduit aucun montant sur cette commande)`;
        return {
          order_id: id,
          created_at: o.created_at,
          description: `Le ${dateStr}, commande #${ref} vendue par ${who} ${forWhom} : ${formatFcfa(o.total)} d'achats${remisePart}.`,
        };
      }).sort((a, b) => b.created_at.localeCompare(a.created_at));
    }
  }

  if (productScoped.length > 0) {
    const allOrderIds = Array.from(new Set(productScoped.flatMap((p) => p.orderIds)));
    const productIds = Array.from(new Set(productScoped.map((p) => p.productId)));

    const [{ data: items }, { data: products }] = await Promise.all([
      supabase
        .from('order_items')
        .select('order_id, product_id, quantity, price, total')
        .in('order_id', allOrderIds) as unknown as Promise<{
          data: Array<{ order_id: string; product_id: string; quantity: number; price: number; total: number }> | null;
        }>,
      supabase
        .from('products')
        .select('id, name, price, unit')
        .in('id', productIds) as unknown as Promise<{
          data: Array<{ id: string; name: string; price: number; unit: string | null }> | null;
        }>,
    ]);

    const itemsByOrder = new Map<string, Array<{ product_id: string; quantity: number; price: number; total: number }>>();
    for (const item of items ?? []) {
      const arr = itemsByOrder.get(item.order_id) ?? [];
      arr.push(item);
      itemsByOrder.set(item.order_id, arr);
    }
    const productById = new Map((products ?? []).map((p) => [p.id, p]));

    for (const { code, productId, orderIds } of productScoped) {
      const product = productById.get(productId);
      const productName = product?.name ?? 'ce produit';
      const salePrice = product?.price ?? 0;
      const unit = product?.unit ?? 'unité';

      let revenue = 0;
      let offeredQuantity = 0;
      const usages: CouponUsageDetail[] = [];

      for (const orderId of orderIds) {
        let paidQuantity = 0;
        let paidRevenue = 0;
        let paidUnitPrice = 0; // prix unitaire réellement facturé lors de cette commande (peut différer du prix catalogue actuel)
        let orderOfferedQuantity = 0;
        for (const line of itemsByOrder.get(orderId) ?? []) {
          if (line.product_id !== productId) continue;
          revenue += line.total;
          // Les articles offerts sont ajoutés au panier à prix 0 (voir cart.ts addFreeItem)
          if (line.price === 0) {
            orderOfferedQuantity += line.quantity;
          } else {
            paidQuantity += line.quantity;
            paidRevenue += line.total;
            paidUnitPrice = line.price;
          }
        }
        offeredQuantity += orderOfferedQuantity;

        const o = orderById.get(orderId)!;
        const who = o.cashier?.full_name ?? 'un caissier inconnu';
        const forWhom = o.customer_name ? `pour ${o.customer_name}` : 'pour un client non renseigné';
        const dateStr = format(new Date(o.created_at), "d MMM yyyy 'à' HH:mm", { locale: fr });
        const ref = orderId.slice(0, 8).toUpperCase();
        const plural = (n: number) => (n > 1 ? 's' : '');

        const achatPart = paidQuantity > 0
          ? `${paidQuantity} ${unit}${plural(paidQuantity)} de ${productName} acheté${plural(paidQuantity)} à ${formatFcfa(paidUnitPrice)}/${unit} pour ${formatFcfa(paidRevenue)} au total`
          : `aucun achat payant de ${productName}`;
        const offertPart = orderOfferedQuantity > 0
          ? `, dont ${orderOfferedQuantity} ${unit}${plural(orderOfferedQuantity)} offert${plural(orderOfferedQuantity)} gratuitement grâce au coupon ${code} (valorisé${plural(orderOfferedQuantity)} à ${formatFcfa(salePrice)}/${unit}, soit ${formatFcfa(orderOfferedQuantity * salePrice)})`
          : ` (aucun ${unit} offert sur cette commande malgré le coupon ${code})`;

        usages.push({
          order_id: orderId,
          created_at: o.created_at,
          description: `Le ${dateStr}, commande #${ref} vendue par ${who} ${forWhom} : ${achatPart}${offertPart}.`,
        });
      }

      const stat = map.get(code)!;
      stat.revenue = revenue;
      stat.offered_quantity = offeredQuantity;
      stat.offered_unit = unit;
      stat.total_discount = offeredQuantity * salePrice;
      stat.revenue_label = `Ventes payées de ${productName}`;
      stat.revenue_description = `Ventes réellement payées de ${productName} (${unit}s achetés à prix normal) sur les commandes ayant utilisé le coupon ${code} — n'inclut ni les ${unit}s offerts (0 FCFA), ni la valeur des autres produits présents dans ces commandes.`;
      stat.usages = usages.sort((a, b) => b.created_at.localeCompare(a.created_at));
    }
  }

  return Array.from(map.values()).sort((a, b) => b.usage_count - a.usage_count);
}

// --- Wholesale detail (per order-item) ---------------------------------------

export interface WholesaleOrderItem {
  order_id: string;
  reseller_id: string;
  reseller_name: string;
  client_id: string | null;
  client_name: string | null;
  product_id: string;
  product_name: string;
  quantity: number;
  revenue: number;
}

export async function getResellerDetailStats(
  businessId: string,
  days: StatsPeriod = 30
): Promise<WholesaleOrderItem[]> {
  const { start: startDate, end: endDate } = periodBounds(days);

  type OrderRow = {
    id: string;
    reseller_id: string;
    reseller_client_id: string | null;
    reseller: { id: string; name: string };
    client: { id: string; name: string } | null;
    items: { product_id: string; name: string; quantity: number; total: number }[];
  };

  const { data, error } = await supabase
    .from('orders')
    .select(`
      id,
      reseller_id,
      reseller_client_id,
      reseller:resellers!reseller_id(id, name),
      client:reseller_clients!reseller_client_id(id, name),
      items:order_items(product_id, name, quantity, total)
    `)
    .eq('business_id', businessId)
    .eq('status', 'paid')
    .not('reseller_id', 'is', null)
    .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`) as unknown as {
      data: OrderRow[] | null;
      error: unknown;
    };

  if (error) throw error;

  const result: WholesaleOrderItem[] = [];
  for (const order of data ?? []) {
    if (!order.reseller) continue;
    for (const item of order.items ?? []) {
      result.push({
        order_id:      order.id,
        reseller_id:   order.reseller_id,
        reseller_name: order.reseller.name,
        client_id:     order.reseller_client_id,
        client_name:   order.client?.name ?? null,
        product_id:    item.product_id,
        product_name:  item.name,
        quantity:      item.quantity,
        revenue:       item.total,
      });
    }
  }
  return result;
}

// --- Daily sales --------------------------------------------------------------

export async function getDailySales(
  businessId: string,
  date: string
): Promise<{ total: number; count: number }> {
  const [{ data, error }, serviceRes] = await Promise.all([
    supabase
    .from('orders')
    .select('total')
    .eq('business_id', businessId)
    .eq('status', 'paid')
    .gte('created_at', `${date}T00:00:00Z`)
    .lte('created_at', `${date}T23:59:59Z`),
    supabase
      .from('service_orders')
      .select('paid_amount, total')
      .eq('business_id', businessId)
      .eq('status', 'paye')
      .gte('paid_at', `${date}T00:00:00Z`)
      .lte('paid_at', `${date}T23:59:59Z`),
  ]);

  if (error) throw new Error(error.message);
  if (serviceRes.error) throw new Error(serviceRes.error.message);

  const serviceOrders = (serviceRes.data ?? []) as Array<{ paid_amount: number; total: number }>;

  return {
    total: ((data ?? []) as Array<{ total: number }>).reduce((sum, o) => sum + o.total, 0) +
      serviceOrders.reduce((sum, o) => sum + Number(o.paid_amount ?? o.total), 0),
    count: (data ?? []).length + serviceOrders.length,
  };
}

// --- Hotel analytics ----------------------------------------------------------

export interface HotelRoomStat {
  room_id:     string;
  room_number: string;
  room_type:   string;
  checkouts:   number;
  revenue:     number;
  nights:      number;
}

export interface HotelAnalyticsSummary {
  total_revenue:          number;
  total_room_revenue:     number;
  total_services_revenue: number;
  total_checkouts:        number;
  avg_stay_value:         number;
  avg_nights:             number;
  outstanding_balance:    number;
  occupancy_rate:         number;
  occupied_rooms:         number;
  room_stats:             HotelRoomStat[];
  daily_revenue:          Array<{ date: string; total: number }>;
}

export async function getHotelAnalytics(
  businessId: string,
  days: StatsPeriod = 30
): Promise<HotelAnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);

  const [resResult, roomsResult] = await Promise.all([
    supabase
      .from('hotel_reservations')
      .select('*, room:hotel_rooms(number, type)')
      .eq('business_id', businessId)
      .eq('status', 'checked_out')
      .gte('actual_check_out', `${startDate}T00:00:00Z`).lt('actual_check_out', `${endDate}T00:00:00Z`),
    supabase
      .from('hotel_rooms')
      .select('status')
      .eq('business_id', businessId)
      .eq('is_active', true)
  ]);

  if (resResult.error) throw new Error(resResult.error.message);
  if (roomsResult.error) throw new Error(roomsResult.error.message);

  const reservations = (resResult.data ?? []) as Array<{
    id: string; room_id: string;
    total: number; total_room: number; total_services: number; paid_amount: number;
    check_in: string; check_out: string;
    room: { number: string; type: string } | null;
  }>;

  const rooms = (roomsResult.data ?? []) as Array<{ status: string }>;
  const occupied_rooms = rooms.filter(r => r.status === 'occupied').length;
  const occupancy_rate = rooms.length > 0 ? Math.round((occupied_rooms / rooms.length) * 100) : 0;

  const total_revenue          = reservations.reduce((s, r) => s + Number(r.total), 0);
  const total_room_revenue     = reservations.reduce((s, r) => s + Number(r.total_room), 0);
  const total_services_revenue = reservations.reduce((s, r) => s + Number(r.total_services), 0);
  const total_checkouts        = reservations.length;
  const avg_stay_value         = total_checkouts > 0 ? total_revenue / total_checkouts : 0;
  const outstanding_balance    = reservations.reduce((s, r) => s + Math.max(0, Number(r.total) - Number(r.paid_amount)), 0);
  const nightsTotal = reservations.reduce((s, r) => s + Math.max(1, Math.round((new Date(r.check_out).getTime() - new Date(r.check_in).getTime()) / 86_400_000)), 0);
  const avg_nights = total_checkouts > 0 ? nightsTotal / total_checkouts : 0;

  const roomMap = new Map<string, HotelRoomStat>();
  const dayMap  = new Map<string, number>();
  for (const r of reservations) {
    const nights = Math.max(1, Math.round((new Date(r.check_out).getTime() - new Date(r.check_in).getTime()) / 86_400_000));
    const existing = roomMap.get(r.room_id);
    if (existing) { existing.checkouts++; existing.revenue += Number(r.total); existing.nights += nights; }
    else roomMap.set(r.room_id, { room_id: r.room_id, room_number: r.room?.number ?? '?', room_type: r.room?.type ?? '?', checkouts: 1, revenue: Number(r.total), nights });
    // daily
    const d = (r as any).actual_check_out?.slice(0, 10) ?? r.check_out?.slice(0, 10);
    if (d) dayMap.set(d, (dayMap.get(d) ?? 0) + Number(r.total));
  }
  const room_stats    = Array.from(roomMap.values()).sort((a, b) => b.revenue - a.revenue);
  const daily_revenue = Array.from(dayMap.entries()).map(([date, total]) => ({ date, total })).sort((a, b) => a.date.localeCompare(b.date));

  return {
    total_revenue, total_room_revenue, total_services_revenue, total_checkouts,
    avg_stay_value, avg_nights, outstanding_balance, room_stats,
    occupancy_rate, occupied_rooms, daily_revenue,
  };
}

// --- Juridique analytics ------------------------------------------------------

export interface JuridiqueAnalyticsSummary {
  total_fees:          number;
  total_paid:          number;
  total_pending:       number;
  total_dossiers:      number;
  active_dossiers:     number;
  upcoming_audiences:  number;
  fees_by_type:        Array<{ type: string; amount: number; count: number }>;
  dossiers_by_status:  Array<{ status: string; count: number }>;
  daily_fees:          Array<{ date: string; amount: number }>;
  monthly_fees:        Array<{ month: string; amount: number }>;
}

export async function getJuridiqueAnalytics(
  businessId: string,
  days: StatsPeriod = 30
): Promise<JuridiqueAnalyticsSummary> {
  const { format: fmt2, subDays: sub2, startOfMonth, endOfMonth } = await import('date-fns');
  const { start: startDate, end: endDate } = periodBounds(days);
  const sixMonthsAgo = fmt2(sub2(new Date(), 180), 'yyyy-MM-01');

  const [dossiersRes, feesRes, allDossiersRes, historyRes] = await Promise.all([
    supabase
      .from('dossiers')
      .select('*')
      .eq('business_id', businessId)
      .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`),
    supabase
      .from('honoraires_cabinet')
      .select('*')
      .eq('business_id', businessId)
      .gte('date_facture', startDate).lt('date_facture', endDate),
    supabase
      .from('dossiers')
      .select('status')
      .eq('business_id', businessId),
    supabase
      .from('honoraires_cabinet')
      .select('montant, date_facture')
      .eq('business_id', businessId)
      .gte('date_facture', sixMonthsAgo),
  ]);

  if (dossiersRes.error) throw new Error(dossiersRes.error.message);
  if (feesRes.error) throw new Error(feesRes.error.message);
  if (allDossiersRes.error) throw new Error(allDossiersRes.error.message);
  if (historyRes.error) throw new Error(historyRes.error.message);

  const dossiers = dossiersRes.data ?? [];
  const fees     = feesRes.data ?? [];
  const allDossiers = allDossiersRes.data ?? [];
  const history = historyRes.data ?? [];

  const total_fees    = fees.reduce((s: number, f: any) => s + Number(f.montant), 0);
  const total_paid    = fees.reduce((s: number, f: any) => s + Number(f.montant_paye), 0);
  const total_pending = total_fees - total_paid;

  const total_dossiers   = allDossiers.length;
  const active_dossiers  = allDossiers.filter((d: any) => !['clôturé', 'archivé'].includes(d.status)).length;
  const todayStr = new Date().toISOString().split('T')[0];
  
  const { data: upcomingRes } = await supabase
    .from('dossiers')
    .select('id')
    .eq('business_id', businessId)
    .gte('date_audience', todayStr);
  const upcoming_audiences = upcomingRes?.length ?? 0;

  const statusMap = new Map<string, number>();
  for (const d of (allDossiers as any[])) {
    statusMap.set(d.status, (statusMap.get(d.status) ?? 0) + 1);
  }
  const dossiers_by_status = Array.from(statusMap.entries()).map(([status, count]) => ({ status, count }));

  const typeMap = new Map<string, { amount: number; count: number }>();
  const dayMap = new Map<string, number>();
  for (const f of (fees as any[])) {
    const existing = typeMap.get(f.type_prestation) ?? { amount: 0, count: 0 };
    existing.amount += Number(f.montant);
    existing.count  += 1;
    typeMap.set(f.type_prestation, existing);

    const d = f.date_facture;
    dayMap.set(d, (dayMap.get(d) ?? 0) + Number(f.montant));
  }

  const fees_by_type = Array.from(typeMap.entries())
    .map(([type, stats]) => ({ type, ...stats }))
    .sort((a, b) => b.amount - a.amount);

  const daily_fees = Array.from(dayMap.entries())
    .map(([date, amount]) => ({ date, amount }))
    .sort((a, b) => a.date.localeCompare(b.date));

  // Monthly breakdown for growth
  const monthMap = new Map<string, number>();
  for (const f of (history as any[])) {
    const m = f.date_facture.slice(0, 7); // YYYY-MM
    monthMap.set(m, (monthMap.get(m) ?? 0) + Number(f.montant));
  }
  const monthly_fees = Array.from(monthMap.entries())
    .map(([month, amount]) => ({ month, amount }))
    .sort((a, b) => a.month.localeCompare(b.month));

  return {
    total_fees, total_paid, total_pending,
    total_dossiers, active_dossiers, upcoming_audiences,
    fees_by_type, dossiers_by_status, daily_fees, monthly_fees,
  };
}

// --- RH analytics (organisations "RH / SIRH uniquement") ---------------------

export interface RHAnalyticsSummary {
  total_payroll:      number; // masse salariale versée (paiements "payés") sur la période
  active_staff_count: number; // effectif actif (indépendant de la période)
  present_today:      number; // présents/demi-journée aujourd'hui, sur l'effectif actif
  pending_leaves:     number; // demandes de congé en attente
}

export async function getRHAnalytics(
  businessId: string,
  days: StatsPeriod = 30
): Promise<RHAnalyticsSummary> {
  const { format: fmt2 } = await import('date-fns');
  const { start: startDate, end: endDate } = periodBounds(days);
  const todayStr  = fmt2(new Date(), 'yyyy-MM-dd');

  const [paymentsRes, staffRes, attendanceRes, leavesRes] = await Promise.all([
    supabase
      .from('staff_payments')
      .select('net_amount')
      .eq('business_id', businessId)
      .eq('status', 'paid')
      .gte('payment_date', startDate).lt('payment_date', endDate),
    supabase
      .from('staff')
      .select('id')
      .eq('business_id', businessId)
      .eq('status', 'active'),
    supabase
      .from('staff_attendance')
      .select('status')
      .eq('business_id', businessId)
      .eq('date', todayStr),
    supabase
      .from('leave_requests')
      .select('id')
      .eq('business_id', businessId)
      .eq('status', 'pending'),
  ]);

  if (paymentsRes.error) throw new Error(paymentsRes.error.message);
  if (staffRes.error) throw new Error(staffRes.error.message);
  if (attendanceRes.error) throw new Error(attendanceRes.error.message);
  if (leavesRes.error) throw new Error(leavesRes.error.message);

  const total_payroll = (paymentsRes.data ?? []).reduce((s: number, p: any) => s + Number(p.net_amount ?? 0), 0);
  const active_staff_count = (staffRes.data ?? []).length;
  const present_today = (attendanceRes.data ?? []).filter((a: any) => a.status === 'present' || a.status === 'half_day').length;
  const pending_leaves = (leavesRes.data ?? []).length;

  return { total_payroll, active_staff_count, present_today, pending_leaves };
}

// --- Voitures analytics -------------------------------------------------------

export interface VoituresAnalyticsSummary {
  ca_voitures:       number;
  vendus_count:      number;
  leads_total:       number;
  leads_nouveaux:    number;
  leads_convertis:   number;
  parc_total:        number;
  parc_disponible:   number;
  recent_ventes:     Array<{ id: string; marque: string; modele: string; annee: number | null; prix: number; updated_at: string }>;
}

export async function getVoituresAnalytics(
  businessId: string,
  days: StatsPeriod = 30,
): Promise<VoituresAnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);
  const db = supabase;

  const [parcResult, venteResult, leadsResult] = await Promise.all([
    supabase.from('voitures').select('statut').eq('business_id', businessId),
    supabase.from('voitures')
      .select('id, marque, modele, annee, prix, updated_at')
      .eq('business_id', businessId)
      .eq('statut', 'vendu')
      .gte('updated_at', `${startDate}T00:00:00Z`).lt('updated_at', `${endDate}T00:00:00Z`)
      .order('updated_at', { ascending: false }),
    supabase.from('voiture_leads')
      .select('statut')
      .eq('business_id', businessId)
      .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`),
  ]);

  const parc        = (parcResult.data ?? []) as Array<{ statut: string }>;
  const ventes      = (venteResult.data ?? []) as Array<{ id: string; marque: string; modele: string; annee: number | null; prix: number; updated_at: string }>;
  const leads       = (leadsResult.data ?? []) as Array<{ statut: string }>;

  return {
    ca_voitures:     ventes.reduce((s, v) => s + v.prix, 0),
    vendus_count:    ventes.length,
    leads_total:     leads.length,
    leads_nouveaux:  leads.filter(l => l.statut === 'nouveau').length,
    leads_convertis: leads.filter(l => l.statut === 'converti').length,
    parc_total:      parc.length,
    parc_disponible: parc.filter(v => v.statut === 'disponible').length,
    recent_ventes:   ventes.slice(0, 10),
  };
}

// --- Période précédente (comparaison) -----------------------------------------

export interface PrevPeriodCA {
  /** Ventes finalisées (commandes payées + prestations payées). */
  total_sales: number;
  total_fees:  number;
  total_hotel: number;
  order_count: number;
  /** Mêmes règles que `AnalyticsSummary.billed_total` / `collected_total`. */
  billed_total:    number;
  collected_total: number;
  billed_count:    number;
  fees_paid:       number;
  hotel_paid:      number;
  /** CA facturé par jour (ventes + prestations + honoraires + hôtel), jours sans activité à 0. */
  daily: Array<{ date: string; total: number }>;
}

/**
 * Bornes de la période de comparaison : même durée que la période courante,
 * juste avant elle, sans chevauchement. La période courante des stats démarre à
 * `today - days` 00:00 (donc `days + 1` jours calendaires, aujourd'hui inclus) ;
 * `days = 0` = aujourd'hui seul, comparé à hier.
 */
export function prevPeriodBounds(days: number, now = new Date()): { start: string; end: string } {
  const len = days === 0 ? 1 : days + 1;
  const curStart = days === 0 ? now : subDays(now, days);
  return {
    start: format(subDays(curStart, len), 'yyyy-MM-dd'),
    end:   format(curStart, 'yyyy-MM-dd'), // exclusif
  };
}

/** `bounds` : période de comparaison, `end` exclusif (cf. prevPeriodBounds). */
export async function getPrevPeriodCA(
  businessId: string,
  bounds: { start: string; end: string },
  hasHotel: boolean,
  hasJuridique: boolean,
): Promise<PrevPeriodCA> {
  const { start, end } = bounds;
  const none = <T,>() => Promise.resolve([] as T[]);
  const [orderRows, serviceRows, feeRows, hotelRows] = await Promise.all([
    fetchAllRows((from, to) => supabase
      .from('orders')
      .select('id, total, amount_paid, status, source, created_at')
      .eq('business_id', businessId)
      .in('status', ['paid', 'pending'])
      .gte('created_at', `${start}T00:00:00Z`)
      .lt('created_at',  `${end}T00:00:00Z`)
      .order('created_at')
      .order('id')
      .range(from, to)),
    fetchAllRows((from, to) => supabase.from('service_orders')
      .select('id, status, total, paid_amount, paid_at, created_at')
      .eq('business_id', businessId)
      .or(`and(status.eq.paye,paid_at.gte.${start},paid_at.lt.${end}),and(status.eq.termine,created_at.gte.${start},created_at.lt.${end})`)
      .order('created_at')
      .order('id')
      .range(from, to)),
    hasJuridique
      ? fetchAllRows((from, to) => supabase.from('honoraires_cabinet').select('id, montant, montant_paye, date_facture')
          .eq('business_id', businessId)
          .gte('date_facture', start).lt('date_facture', end)
          .order('date_facture')
          .order('id')
          .range(from, to))
      : none<{ montant: number; montant_paye: number | null; date_facture: string }>(),
    hasHotel
      ? fetchAllRows((from, to) => supabase.from('hotel_reservations').select('id, total, paid_amount, actual_check_out')
          .eq('business_id', businessId).eq('status', 'checked_out')
          .gte('actual_check_out', `${start}T00:00:00Z`)
          .lt('actual_check_out',  `${end}T00:00:00Z`)
          .order('actual_check_out')
          .order('id')
          .range(from, to))
      : none<{ total: number; paid_amount: number | null; actual_check_out: string | null }>(),
  ]);

  const { orders, services } = splitBilled(
    orderRows as unknown as BilledOrderRow[],
    serviceRows as unknown as BilledServiceRow[],
  );
  const paidOrders   = orders.filter((o) => o.status === 'paid');
  const paidServices = services.filter((o) => o.status === 'paye');
  const fees  = feeRows as Array<{ montant: number; montant_paye: number | null; date_facture: string }>;
  const hotel = hotelRows as Array<{ total: number; paid_amount: number | null; actual_check_out: string | null }>;

  const dayMap = new Map<string, number>();
  for (let d = new Date(`${start}T00:00:00`); format(d, 'yyyy-MM-dd') < end; d = addDays(d, 1)) {
    dayMap.set(format(d, 'yyyy-MM-dd'), 0);
  }
  const add = (date: string | null | undefined, n: number) => {
    const k = date?.slice(0, 10);
    if (k && dayMap.has(k)) dayMap.set(k, dayMap.get(k)! + n);
  };
  orders.forEach((o) => add(o.created_at, Number(o.total)));
  services.forEach((o) => add(o.status === 'paye' ? (o.paid_at ?? o.created_at) : o.created_at, Number(o.total)));
  fees.forEach((f) => add(f.date_facture, Number(f.montant)));
  hotel.forEach((r) => add(r.actual_check_out, Number(r.total)));

  return {
    total_sales: paidOrders.reduce((s, o) => s + Number(o.total), 0) +
      paidServices.reduce((s, o) => s + Number(o.paid_amount ?? o.total), 0),
    order_count: paidOrders.length + paidServices.length,
    billed_total: orders.reduce((s, o) => s + Number(o.total), 0) +
      services.reduce((s, o) => s + Number(o.total), 0),
    collected_total: orders.reduce((s, o) => s + orderCollected(o), 0) +
      services.reduce((s, o) => s + serviceCollected(o), 0),
    billed_count: orders.length + services.length,
    total_fees:  fees.reduce((s, f) => s + Number(f.montant), 0),
    fees_paid:   fees.reduce((s, f) => s + Number(f.montant_paye ?? 0), 0),
    total_hotel: hotel.reduce((s, r) => s + Number(r.total), 0),
    hotel_paid:  hotel.reduce((s, r) => s + Math.min(Number(r.total), Number(r.paid_amount ?? 0)), 0),
    daily: Array.from(dayMap, ([date, total]) => ({ date, total })),
  };
}

// --- Revendeurs analytics (KPI summary) ----------------------------------------

export interface RevendeursAnalyticsSummary {
  total_ca:      number;
  total_orders:  number;
  top_resellers: Array<{ id: string; name: string; revenue: number; order_count: number; type: string; zone: string | null }>;
  by_type:       Array<{ type: string; revenue: number; count: number }>;
  by_zone:       Array<{ zone: string; revenue: number; count: number }>;
}

export async function getRevendeursAnalytics(
  businessId: string,
  days: StatsPeriod = 30,
): Promise<RevendeursAnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);

  const { data, error } = await supabase
    .from('orders')
    .select('total, reseller_id, reseller:resellers!reseller_id(id, name, type, zone)')
    .eq('business_id', businessId)
    .eq('status', 'paid')
    .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`)
    .not('reseller_id', 'is', null) as unknown as {
      data: Array<{
        total: number;
        reseller_id: string;
        reseller: { id: string; name: string; type: string; zone: string | null } | null;
      }> | null;
      error: unknown;
    };

  if (error) throw error;

  const resellerMap = new Map<string, { id: string; name: string; revenue: number; order_count: number; type: string; zone: string | null }>();
  const typeMap     = new Map<string, { revenue: number; count: number }>();
  const zoneMap     = new Map<string, { revenue: number; count: number }>();
  let total_ca = 0, total_orders = 0;

  for (const row of data ?? []) {
    if (!row.reseller) continue;
    total_ca += row.total;
    total_orders++;

    const r = resellerMap.get(row.reseller_id) ?? { id: row.reseller.id, name: row.reseller.name, revenue: 0, order_count: 0, type: row.reseller.type ?? 'gros', zone: row.reseller.zone };
    r.revenue += row.total; r.order_count++;
    resellerMap.set(row.reseller_id, r);

    const t = row.reseller.type ?? 'gros';
    const et = typeMap.get(t) ?? { revenue: 0, count: 0 };
    et.revenue += row.total; et.count++;
    typeMap.set(t, et);

    if (row.reseller.zone) {
      const ez = zoneMap.get(row.reseller.zone) ?? { revenue: 0, count: 0 };
      ez.revenue += row.total; ez.count++;
      zoneMap.set(row.reseller.zone, ez);
    }
  }

  return {
    total_ca,
    total_orders,
    top_resellers: Array.from(resellerMap.values()).sort((a, b) => b.revenue - a.revenue).slice(0, 10),
    by_type: Array.from(typeMap.entries()).map(([type, s]) => ({ type, ...s })).sort((a, b) => b.revenue - a.revenue),
    by_zone: Array.from(zoneMap.entries()).map(([zone, s]) => ({ zone, ...s })).sort((a, b) => b.revenue - a.revenue),
  };
}

// --- Services analytics -------------------------------------------------------

export interface ServicesAnalyticsSummary {
  ca_paye:         number;
  ca_pending:      number;
  count_paye:      number;
  count_en_cours:  number;
  count_attente:   number;
  count_termine:   number;
  count_annule:    number;
  completion_rate: number;
  avg_order_value: number;
  top_services:    Array<{ name: string; count: number; revenue: number }>;
  daily_revenue:   Array<{ date: string; total: number; count: number }>;
}

export async function getServicesAnalytics(
  businessId: string,
  days: StatsPeriod = 30,
): Promise<ServicesAnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);
  const [ordersRes, itemsRes] = await Promise.all([
    supabase
      .from('service_orders')
      .select('id, total, paid_amount, status, created_at, paid_at')
      .eq('business_id', businessId)
      .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`),
    supabase
      .from('service_order_items')
      .select('name, quantity, total, order:service_orders!inner(business_id, status, paid_at)')
      .eq('order.business_id', businessId)
      .eq('order.status', 'paye')
      .gte('order.paid_at', `${startDate}T00:00:00Z`).lt('order.paid_at', `${endDate}T00:00:00Z`),
  ]);

  if (ordersRes.error) throw new Error(ordersRes.error.message);
  if (itemsRes.error)  throw new Error(itemsRes.error.message);

  type OrderRow = { id: string; total: number; paid_amount: number; status: string; created_at: string; paid_at: string | null };
  const orders = (ordersRes.data ?? []) as OrderRow[];

  const count_paye     = orders.filter(o => o.status === 'paye').length;
  const count_en_cours = orders.filter(o => o.status === 'en_cours').length;
  const count_attente  = orders.filter(o => o.status === 'attente').length;
  const count_termine  = orders.filter(o => o.status === 'termine').length;
  const count_annule   = orders.filter(o => o.status === 'annule').length;
  const total_excl_annule = orders.length - count_annule;

  const ca_paye    = orders.filter(o => o.status === 'paye').reduce((s, o) => s + Number(o.paid_amount ?? o.total), 0);
  const ca_pending = orders.filter(o => ['attente', 'en_cours', 'termine'].includes(o.status)).reduce((s, o) => s + Number(o.total), 0);
  const completion_rate  = total_excl_annule > 0 ? Math.round(((count_paye + count_termine) / total_excl_annule) * 100) : 0;
  const avg_order_value  = count_paye > 0 ? ca_paye / count_paye : 0;

  const dayMap = new Map<string, { total: number; count: number }>();
  for (const o of orders.filter(o => o.status === 'paye')) {
    const d = (o.paid_at ?? o.created_at).slice(0, 10);
    const e = dayMap.get(d) ?? { total: 0, count: 0 };
    e.total += Number(o.paid_amount ?? o.total);
    e.count++;
    dayMap.set(d, e);
  }
  const daily_revenue = Array.from(dayMap.entries())
    .map(([date, v]) => ({ date, ...v }))
    .sort((a, b) => a.date.localeCompare(b.date));

  type ItemRow = { name: string; quantity: number; total: number };
  const serviceMap = new Map<string, { name: string; count: number; revenue: number }>();
  for (const item of (itemsRes.data ?? []) as ItemRow[]) {
    const existing = serviceMap.get(item.name) ?? { name: item.name, count: 0, revenue: 0 };
    existing.count   += item.quantity;
    existing.revenue += item.total;
    serviceMap.set(item.name, existing);
  }
  const top_services = Array.from(serviceMap.values())
    .sort((a, b) => b.revenue - a.revenue)
    .slice(0, 10);

  return {
    ca_paye, ca_pending,
    count_paye, count_en_cours, count_attente, count_termine, count_annule,
    completion_rate, avg_order_value,
    top_services, daily_revenue,
  };
}

// --- Approvisionnement analytics -----------------------------------------------

export interface ApprovAnalyticsSummary {
  total_depense:  number;
  total_entries:  number;
  po_received:    number;
  top_suppliers:  Array<{ name: string; total: number; entries: number }>;
  top_products:   Array<{ product_id: string; name: string; quantity: number; cost: number }>;
  monthly:        Array<{ month: string; total: number; entries: number }>;
}

export async function getApprovisionnementAnalytics(
  businessId: string,
  days: StatsPeriod = 30,
): Promise<ApprovAnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);
  const [entriesRes, poRes] = await Promise.all([
    supabase.from('stock_entries')
      .select('quantity, cost_per_unit, supplier, created_at, product:products(id, name)')
      .eq('business_id', businessId)
      .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`),
    supabase.from('purchase_orders')
      .select('id')
      .eq('business_id', businessId)
      .eq('status', 'received')
      .gte('received_at', `${startDate}T00:00:00Z`).lt('received_at', `${endDate}T00:00:00Z`),
  ]);

  if (entriesRes.error) throw new Error(entriesRes.error.message);

  const entries = (entriesRes.data ?? []) as Array<{
    quantity: number; cost_per_unit: number | null; supplier: string | null;
    created_at: string; product: { id: string; name: string } | null;
  }>;

  let total_depense = 0;
  const supplierMap = new Map<string, { total: number; entries: number }>();
  const productMap  = new Map<string, { product_id: string; name: string; quantity: number; cost: number }>();
  const monthMap    = new Map<string, { total: number; entries: number }>();

  for (const e of entries) {
    const cost = e.cost_per_unit != null ? e.quantity * e.cost_per_unit : 0;
    total_depense += cost;

    const month = e.created_at.slice(0, 7);
    const me = monthMap.get(month) ?? { total: 0, entries: 0 };
    me.total += cost; me.entries++;
    monthMap.set(month, me);

    if (e.supplier) {
      const se = supplierMap.get(e.supplier) ?? { total: 0, entries: 0 };
      se.total += cost; se.entries++;
      supplierMap.set(e.supplier, se);
    }

    if (e.product) {
      const pe = productMap.get(e.product.id) ?? { product_id: e.product.id, name: e.product.name, quantity: 0, cost: 0 };
      pe.quantity += e.quantity; pe.cost += cost;
      productMap.set(e.product.id, pe);
    }
  }

  return {
    total_depense,
    total_entries: entries.length,
    po_received:   (poRes.data ?? []).length,
    top_suppliers: Array.from(supplierMap.entries()).map(([name, s]) => ({ name, ...s })).sort((a, b) => b.total - a.total).slice(0, 10),
    top_products:  Array.from(productMap.values()).sort((a, b) => b.cost - a.cost).slice(0, 10),
    monthly:       Array.from(monthMap.entries()).map(([month, s]) => ({ month, ...s })).sort((a, b) => a.month.localeCompare(b.month)),
  };
}

// --- Vendeurs (caissiers) --------------------------------------------------

export interface SellerStat {
  id: string;
  name: string;
  revenue: number;
  order_count: number;
  item_count: number;
  avg_order: number;
}

export interface VendeursAnalyticsSummary {
  total_ca: number;          // CA attribué à un caissier
  total_orders: number;      // commandes attribuées à un caissier
  active_sellers: number;
  avg_order: number;
  top_seller_name: string | null;
  unassigned_ca: number;     // ventes POS sans caissier (API, imports…)
  unassigned_orders: number;
  sellers: SellerStat[];     // triés par CA décroissant, caissiers réels uniquement
}

const UNASSIGNED_KEY = 'inconnu';

export async function getVendeursAnalytics(
  businessId: string,
  days: StatsPeriod = 30
): Promise<VendeursAnalyticsSummary> {
  const { start: startDate, end: endDate } = periodBounds(days);

  const [ordersRes, itemsRes] = await Promise.all([
    supabase
      .from('orders')
      .select('total, cashier_id, cashier:users!cashier_id(full_name)')
      .eq('business_id', businessId)
      .eq('status', 'paid')
      .gte('created_at', `${startDate}T00:00:00Z`).lt('created_at', `${endDate}T00:00:00Z`),
    supabase
      .from('order_items')
      .select('quantity, order:orders!inner(business_id, status, cashier_id, created_at)')
      .eq('order.business_id', businessId)
      .eq('order.status', 'paid')
      .gte('order.created_at' as never, `${startDate}T00:00:00Z`).lt('order.created_at' as never, `${endDate}T00:00:00Z`),
  ]);
  if (ordersRes.error) throw new Error(ordersRes.error.message);
  if (itemsRes.error)  throw new Error(itemsRes.error.message);

  const orders = (ordersRes.data ?? []) as unknown as Array<{
    total: number; cashier_id: string | null; cashier: { full_name: string } | null;
  }>;
  const items = (itemsRes.data ?? []) as unknown as Array<{
    quantity: number; order: { cashier_id: string | null } | null;
  }>;

  const map = new Map<string, SellerStat>();
  const keyOf = (id: string | null) => id ?? UNASSIGNED_KEY;

  for (const o of orders) {
    const k = keyOf(o.cashier_id);
    const s = map.get(k) ?? { id: k, name: o.cashier?.full_name ?? 'Sans caissier', revenue: 0, order_count: 0, item_count: 0, avg_order: 0 };
    s.revenue += Number(o.total) || 0;
    s.order_count += 1;
    if (o.cashier?.full_name) s.name = o.cashier.full_name;
    map.set(k, s);
  }
  for (const it of items) {
    const s = map.get(keyOf(it.order?.cashier_id ?? null));
    if (s) s.item_count += Number(it.quantity) || 0;
  }

  const unassigned = map.get(UNASSIGNED_KEY);

  const sellers = [...map.values()]
    .filter((s) => s.id !== UNASSIGNED_KEY)
    .map((s) => ({ ...s, avg_order: s.order_count > 0 ? s.revenue / s.order_count : 0 }))
    .sort((a, b) => b.revenue - a.revenue);

  const total_ca     = sellers.reduce((n, s) => n + s.revenue, 0);
  const total_orders = sellers.reduce((n, s) => n + s.order_count, 0);

  return {
    total_ca,
    total_orders,
    active_sellers: sellers.length,
    avg_order: total_orders > 0 ? total_ca / total_orders : 0,
    top_seller_name: sellers[0]?.name ?? null,
    unassigned_ca: unassigned?.revenue ?? 0,
    unassigned_orders: unassigned?.order_count ?? 0,
    sellers,
  };
}
