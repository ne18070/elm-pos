/**
 * Écritures comptables des commandes — calcul pur, sans Supabase.
 *
 * Écritures possibles par commande, chacune datée du jour où l'argent ou la
 * marchandise bouge :
 *   · la vente, au jour de la commande. Les paiements du même jour sont dedans, le
 *     reste dû part en 411 (créance client) ;
 *   · un paiement reçu un autre jour, ou après la comptabilisation de la vente : sa
 *     propre écriture, au jour du paiement, qui solde le 411 ;
 *   · le remboursement, au jour du remboursement ;
 *   · l'annulation d'une commande déjà au journal, au jour de l'annulation : tout ce
 *     qu'il contient pour elle est inversé, l'acompte étant rendu au client. Annulée
 *     avant d'être comptabilisée, la commande n'y laisse rien.
 * À part ce dernier cas, le résultat ne dépend pas du moment où l'on clique sur
 * « Synchroniser ».
 */

// ─── Comptes ─────────────────────────────────────────────────────────────────

/** Arrondi comptable à 2 décimales, sans artefact flottant. */
export const round2 = (n: number): number => Math.round((Number(n) + Number.EPSILON) * 100) / 100;

/**
 * Libellé canonique par code de compte. `get_trial_balance` regroupe par
 * (code, nom) : deux libellés différents pour le même code (« Caisse » vs
 * « Caisse / Mobile », « Banques – comptes courants » vs « Banque / Carte »)
 * scindent le compte en deux lignes et faussent le bilan (getBalance() ne lit
 * que la 1re). Toute écriture générée doit passer par acctName().
 */
const ACCT_NAME: Record<string, string> = {
  '101':  'Capital social',
  '161':  'Emprunts',
  '31':   'Marchandises',
  '401':  'Fournisseurs',
  '411':  'Clients',
  '419':  'Clients – avances et acomptes reçus',
  '4441': 'TVA facturée (collectée)',
  '4451': 'TVA récupérable sur achats',
  '521':  'Banques – comptes courants',
  '531':  'Chèques postaux',
  '571':  'Caisse',
  '576':  'Mobile Money',
  '601':  'Achats de marchandises',
  '603':  'Variations des stocks de marchandises',
  '701':  'Ventes de marchandises',
  '706':  'Prestations de services',
  '7061': 'Honoraires',
  '7065': 'Prestations de services',
  '7091': 'RRR accordés sur ventes',
};
export const acctName = (code: string, fallback = ''): string => ACCT_NAME[code] ?? fallback;

/** Compte débité par un paiement de commande. */
function payMethodAccount(method: string): string {
  switch (method) {
    case 'card':         return '521';
    case 'mobile_money': return '576';
    case 'room_charge':  return '411';
    // Rachat de points fidélité : rien n'est encaissé — la part réglée en
    // points est une remise consentie par le commerce (RRR sur ventes), pas
    // de la trésorerie. La débiter en 571 gonflait la caisse d'autant.
    case 'loyalty':      return '7091';
    default:             return '571';
  }
}

// ─── Lignes ──────────────────────────────────────────────────────────────────

export interface DraftLine { account_code: string; account_name: string; debit: number; credit: number }

const debit  = (code: string, amount: number): DraftLine => ({ account_code: code, account_name: acctName(code), debit: amount, credit: 0 });
const credit = (code: string, amount: number): DraftLine => ({ account_code: code, account_name: acctName(code), debit: 0, credit: amount });

/**
 * Absorbe un écart d'ARRONDI (≤ 0,05) dans la plus grosse ligne pour garantir
 * Σ débit = Σ crédit au centime. Au-delà, l'écart est une vraie anomalie : on
 * ne touche à rien et l'appelant rejette l'écriture. Renvoie l'écart résiduel.
 */
export function absorbRoundingGap(lines: DraftLine[]): number {
  const d = round2(lines.reduce((s, l) => s + (Number(l.debit)  || 0), 0));
  const c = round2(lines.reduce((s, l) => s + (Number(l.credit) || 0), 0));
  const gap = round2(d - c);
  if (gap === 0 || Math.abs(gap) > 0.05) return gap;
  // gap > 0 : trop de débit → on augmente un crédit (ou on réduit un débit).
  const side: 'debit' | 'credit' = gap > 0 ? 'credit' : 'debit';
  let target = lines.filter((l) => l[side] > 0).sort((a, b) => b[side] - a[side])[0];
  if (!target) { target = lines.filter((l) => (gap > 0 ? l.debit : l.credit) > 0).sort((a, b) => b[gap > 0 ? 'debit' : 'credit'] - a[gap > 0 ? 'debit' : 'credit'])[0]; }
  if (!target) return gap;
  if (side === 'credit') target.credit = round2(target.credit + Math.abs(gap));
  else                   target.debit  = round2(target.debit  + Math.abs(gap));
  return 0;
}

// ─── Commandes ───────────────────────────────────────────────────────────────

export interface AccountingOrder {
  id: string; created_at: string; updated_at: string;
  status: string; subtotal: number; tax_amount: number;
  discount_amount: number; delivery_fee: number; total: number; order_channel: string;
}
export interface AccountingPayment { id: string; order_id: string; method: string; amount: number; paid_at: string }
export interface AccountingRefund  { order_id: string; amount: number; refunded_at: string }

/** Ce que le journal contient déjà. */
export interface BookedEntries {
  /** Commandes dont la vente est comptabilisée → soldes 411 et 419 de cette écriture. */
  sales: Map<string, { receivable: number; advance: number }>;
  /** Paiements qui ont leur propre écriture (payments.id). */
  payments: { has(paymentId: string): boolean };
  /** Commandes dont le remboursement ou l'annulation est comptabilisé (orders.id). */
  refunds: { has(orderId: string): boolean };
  /** Commandes annulées → toutes leurs lignes au journal (vente et paiements). */
  cancelled: Map<string, DraftLine[]>;
}

export interface EntryDraft {
  source: 'order' | 'refund';
  source_id: string;
  entry_date: string;
  reference: string;
  description: string;
  lines: DraftLine[];
}

export interface OrderEntryDrafts { payments: EntryDraft[]; refunds: EntryDraft[]; sales: EntryDraft[] }

/** En deçà, un écart entre deux montants est un arrondi. */
const TOLERANCE = 0.05;
const day = (iso: string) => iso.slice(0, 10);
const sumAmounts = (rows: { amount: number }[]) => round2(rows.reduce((s, r) => s + (Number(r.amount) || 0), 0));

function groupByOrder<T extends { order_id: string }>(rows: T[]): Map<string, T[]> {
  const map = new Map<string, T[]>();
  for (const r of rows) {
    const list = map.get(r.order_id);
    if (list) list.push(r); else map.set(r.order_id, [r]);
  }
  return map;
}

/** Montants de la vente, TVA « en dedans » ou « en dehors » selon la commande. */
function saleAmounts(o: AccountingOrder) {
  const subtotal = round2(Number(o.subtotal) || 0);          // brut, AVANT remise
  const tax      = round2(Number(o.tax_amount) || 0);
  const discount = round2(Number(o.discount_amount) || 0);
  const total    = round2(Number(o.total) || 0);
  // Frais de livraison facturés au client, compris dans total (migration 212)
  const fee      = round2(Number(o.delivery_fee) || 0);
  // TVA « en dedans » ? total ≈ sub - remise (sinon total ≈ sub - remise + TVA)
  const goods        = round2(total - fee);
  const taxInclusive = tax > 0 && Math.abs((subtotal - discount) - goods) < Math.abs((subtotal - discount + tax) - goods);
  return {
    total, tax, discount, fee,
    revenue:     round2(taxInclusive ? subtotal - tax : subtotal),
    revenueCode: o.order_channel === 'room_service' ? '706' : '701',
  };
}

/** Lignes qui ramènent à zéro chaque compte mouvementé par `lines`. */
function reversalOf(lines: DraftLine[]): DraftLine[] {
  const balances = new Map<string, { name: string; amount: number }>();
  for (const l of lines) {
    const b = balances.get(l.account_code) ?? { name: l.account_name, amount: 0 };
    b.amount = round2(b.amount + Number(l.debit) - Number(l.credit));
    balances.set(l.account_code, b);
  }
  return [...balances].filter(([, b]) => b.amount !== 0).map(([code, b]) => ({
    account_code: code, account_name: acctName(code, b.name),
    debit: Math.max(0, -b.amount), credit: Math.max(0, b.amount),
  }));
}

/** Écriture équilibrée d'au moins 2 lignes, sinon null (signalée en console). */
function finalize(draft: EntryDraft): EntryDraft | null {
  absorbRoundingGap(draft.lines);
  const d = round2(draft.lines.reduce((s, l) => s + l.debit, 0));
  const c = round2(draft.lines.reduce((s, l) => s + l.credit, 0));
  if (draft.lines.length < 2 || Math.abs(d - c) > 0.01) {
    console.warn(`[compta] écriture « ${draft.description} » ignorée — déséquilibre D ${d} ≠ C ${c}`);
    return null;
  }
  return draft;
}

/**
 * Écritures manquantes des commandes données. Rejouable : ce qui est dans `booked`
 * n'est jamais refait.
 *
 * Une vente comptabilisée avant son paiement reste ouverte en 411 : les paiements
 * qu'elle contient déjà (total − 411) sont reconnus du plus ancien au plus récent, les
 * suivants reçoivent leur écriture.
 */
export function buildOrderEntries(
  orders: AccountingOrder[],
  payments: AccountingPayment[],
  refunds: AccountingRefund[],
  booked: BookedEntries,
): OrderEntryDrafts {
  const out: OrderEntryDrafts = { payments: [], refunds: [], sales: [] };
  const add = (list: EntryDraft[], draft: EntryDraft) => { const ok = finalize(draft); if (ok) list.push(ok); };
  const paymentsOf = groupByOrder(payments.filter((p) => p.method !== 'free' && Number(p.amount) > 0));
  const refundsOf  = groupByOrder(refunds);

  for (const o of orders) {
    const ref  = '#' + o.id.slice(0, 8).toUpperCase();

    if (o.status === 'cancelled') {
      const lines = booked.refunds.has(o.id) ? [] : reversalOf(booked.cancelled.get(o.id) ?? []);
      if (lines.length > 0) {
        add(out.refunds, {
          source: 'refund', source_id: o.id, entry_date: day(o.updated_at), reference: ref,
          description: `Annulation ${ref}`, lines,
        });
      }
      continue;
    }

    const sale = saleAmounts(o);
    const pays = (paymentsOf.get(o.id) ?? [])
      .sort((a, b) => Date.parse(a.paid_at) - Date.parse(b.paid_at) || a.id.localeCompare(b.id));
    // « Sur la chambre » : la vente est déjà en 411, rien n'est encaissé
    const money       = pays.filter((p) => p.method !== 'room_charge');
    const alreadyOwn  = money.filter((p) => booked.payments.has(p.id));
    const bookedSale  = booked.sales.get(o.id);
    let   late: { payment: AccountingPayment; amount: number }[];
    let   receivable: number;   // 411 laissé par la vente

    if (bookedSale) {
      receivable = bookedSale.receivable;
      let covered = round2(sale.total - bookedSale.receivable + bookedSale.advance);
      late = [];
      for (const p of money) {
        if (booked.payments.has(p.id)) continue;
        const rest = round2(Number(p.amount) - Math.max(0, covered));
        covered = round2(covered - Number(p.amount));
        if (rest > TOLERANCE) late.push({ payment: p, amount: rest });
      }
    } else {
      const inSale = pays.filter((p) => !booked.payments.has(p.id) && day(p.paid_at) <= day(o.created_at));
      late = money.filter((p) => !booked.payments.has(p.id) && !inSale.includes(p))
        .map((p) => ({ payment: p, amount: round2(Number(p.amount)) }));

      const due = round2(sale.total - sumAmounts(inSale));
      receivable = Math.max(0, due);
      const lines = inSale.map((p) => debit(payMethodAccount(p.method), round2(Number(p.amount))));
      // Solde non encaissé (acompte / vente à crédit) → créance client, JAMAIS de la caisse
      if (due > 0.01)         lines.push(debit('411', due));
      // Trop-perçu → dette envers le client
      if (due < -0.01)        lines.push(credit('419', -due));
      if (sale.discount > 0)  lines.push(debit('7091', sale.discount));
      if (sale.revenue > 0)   lines.push(credit(sale.revenueCode, sale.revenue));
      if (sale.tax > 0)       lines.push(credit('4441', sale.tax));
      if (sale.fee > 0)       lines.push(credit('706', sale.fee));
      add(out.sales, {
        source: 'order', source_id: o.id, entry_date: day(o.created_at), reference: ref,
        description: `${o.order_channel === 'room_service' ? 'Room Service' : 'Vente'} ${ref}`, lines,
      });
    }

    // ── Paiements reçus après la vente : soldent le 411 ──
    let open = round2(receivable - sumAmounts(alreadyOwn));
    for (const { payment, amount } of late) {
      // Au-delà du reste dû : trop-perçu, dette envers le client
      const excess = round2(amount - Math.max(0, open));
      const onDue  = excess > TOLERANCE ? round2(amount - excess) : amount;
      open = round2(open - onDue);
      const lines = [debit(payMethodAccount(payment.method), amount)];
      if (onDue > 0)                  lines.push(credit('411', onDue));
      if (round2(amount - onDue) > 0) lines.push(credit('419', round2(amount - onDue)));
      const rank = pays.indexOf(payment) + 1;
      add(out.payments, {
        source: 'order', source_id: payment.id, entry_date: day(payment.paid_at), reference: ref,
        // Le rang distingue deux versements égaux du même jour (contrôle des doublons du journal)
        description: `Paiement ${ref}${rank > 1 ? ` (${rank}e versement)` : ''}`, lines,
      });
    }

    // ── Remboursement ──
    if (o.status === 'refunded' && !booked.refunds.has(o.id)) {
      const rows     = refundsOf.get(o.id) ?? [];
      const refunded = rows.length > 0 ? sumAmounts(rows) : sale.total;
      const date     = rows.map((r) => r.refunded_at).sort().pop() ?? o.updated_at;
      // Extourne AU PRORATA du montant effectivement remboursé, jamais à 100 % d'office
      const ratio = sale.total > 0 ? Math.min(1, refunded / sale.total) : 1;
      // On ne rend que l'argent reçu : le reste éteint la créance
      const received = Math.max(
        sumAmounts(money),
        bookedSale ? round2(sale.total - bookedSale.receivable + bookedSale.advance) : 0,
      );
      const cash = Math.min(refunded, received);
      const lines: DraftLine[] = [];
      const push = (line: DraftLine) => { if (line.debit > 0 || line.credit > 0) lines.push(line); };
      push(debit(sale.revenueCode, round2(sale.revenue * ratio)));
      push(debit('4441',  round2(sale.tax * ratio)));
      push(debit('706',   round2(sale.fee * ratio)));
      push(credit('7091', round2(sale.discount * ratio)));
      push(credit('571',  round2(cash)));
      push(credit('411',  round2(refunded - cash)));
      add(out.refunds, {
        source: 'refund', source_id: o.id, entry_date: day(date), reference: ref,
        description: `Remboursement ${ref}`, lines,
      });
    }
  }
  return out;
}
