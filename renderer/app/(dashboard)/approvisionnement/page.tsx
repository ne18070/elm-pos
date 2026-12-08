'use client';
import { toUserError } from '@/lib/user-error';

import { useState, useEffect, useCallback, useMemo } from 'react';
import { useUrlTab } from '@/hooks/useUrlTab';
import {
  Plus, RefreshCw, Package, TrendingUp, Search, Filter,
  AlertTriangle, Download, Building2, ClipboardList, Pencil, Printer,
} from 'lucide-react';
import { format, startOfDay, startOfWeek, startOfMonth } from 'date-fns';
import { fr } from 'date-fns/locale';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { useCan } from '@/hooks/usePermission';
import { formatCurrency, cn } from '@/lib/utils';
import { getStockEntries, STOCK_ENTRIES_LIMIT, STOCK_ENTRIES_RANGE_LIMIT } from '@services/supabase/stock';
import { getSuppliers } from '@services/supabase/suppliers';
import { getPurchaseOrders, updatePOStatus, receivePurchaseOrder } from '@services/supabase/purchase-orders';
import { StockEntryModal } from '@/components/stock/StockEntryModal';
import { EditStockEntryModal } from '@/components/stock/EditStockEntryModal';
import { POModal } from '@/components/stock/POModal';
import { SuppliersPanel } from '@/components/stock/SuppliersPanel';
import { useLowStockAlerts, LOW_STOCK_THRESHOLD } from '@/hooks/useLowStockAlerts';
import type { StockEntry } from '@services/supabase/stock';
import type { Supplier } from '@services/supabase/suppliers';
import type { PurchaseOrder, POStatus } from '@services/supabase/purchase-orders';

// --- Types -------------------------------------------------------------------

type PageTab   = 'historique' | 'commandes';
type Period    = 'all' | 'today' | 'week' | 'month' | 'custom';

const PERIOD_LABELS: Record<Period, string> = {
  all: 'Tout', today: "Auj.", week: 'Semaine', month: 'Mois', custom: 'Dates',
};

const PO_STATUS_CFG: Record<POStatus, { label: string; color: string }> = {
  draft:     { label: 'Brouillon', color: 'bg-surface-input text-content-secondary border-surface-border' },
  ordered:   { label: 'Commandé',  color: 'bg-badge-brand text-content-brand border-brand-500/30' },
  received:  { label: 'Reçu',      color: 'bg-badge-success text-status-success border-status-success/30' },
  cancelled: { label: 'Annulé',    color: 'bg-badge-error text-status-error border-status-error/30' },
};

function cutoffForPeriod(period: Period): Date | null {
  if (period === 'all' || period === 'custom') return null;
  const now = new Date();
  if (period === 'today') return startOfDay(now);
  if (period === 'week')  return startOfWeek(now, { weekStartsOn: 1 });
  return startOfMonth(now);
}

// --- CSV export --------------------------------------------------------------

/** Échappe une cellule CSV et neutralise l'injection de formule (Excel/Sheets). */
function csvCell(value: unknown): string {
  let s = value == null ? '' : String(value);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
}

function exportCSV(entries: StockEntry[]) {
  const headers = ['Date', 'Produit', 'Quantité', 'Unité', 'Fournisseur', 'Coût unitaire', 'Coût total', 'Notes'];
  const rows = entries.map(e => [
    format(new Date(e.created_at), 'dd/MM/yyyy HH:mm'),
    e.product?.name ?? '',
    e.quantity,
    e.product?.unit ?? 'pièce',
    e.supplier ?? '',
    e.cost_per_unit ?? '',
    e.cost_per_unit ? e.cost_per_unit * e.quantity : '',
    e.notes ?? '',
  ]);
  const csv = [headers, ...rows].map(r => r.map(csvCell).join(',')).join('\n');
  const blob = new Blob(['﻿' + csv], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = `approvisionnements_${format(new Date(), 'yyyy-MM-dd')}.csv`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// --- Impression -------------------------------------------------------------

/** Échappe le HTML avant injection dans la fenêtre d'impression. */
function esc(value: unknown): string {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

const PRINT_CSS = `
  * { box-sizing: border-box; }
  body { font-family: -apple-system, "Segoe UI", Roboto, sans-serif; color: #1a202c; margin: 24px; }
  h1 { font-size: 16px; margin: 0 0 2px; }
  h2 { font-size: 13px; margin: 18px 0 6px; }
  .meta { font-size: 11px; color: #718096; margin-bottom: 14px; }
  table { width: 100%; border-collapse: collapse; font-size: 11px; }
  th, td { text-align: left; padding: 5px 8px; border-bottom: 1px solid #e2e8f0; vertical-align: top; }
  th { background: #f7fafc; text-transform: uppercase; font-size: 9px; letter-spacing: .04em; color: #4a5568; border-bottom: 1.5px solid #cbd5e0; }
  th.num, td.num { text-align: right; white-space: nowrap; }
  td.nowrap { white-space: nowrap; }
  .note { font-size: 10px; color: #718096; margin-top: 2px; }
  tfoot td { font-weight: 700; border-top: 1.5px solid #cbd5e0; border-bottom: none; padding-top: 8px; }
  thead { display: table-header-group; }
  tr { page-break-inside: avoid; }
  .head { display: flex; justify-content: space-between; gap: 24px; margin-bottom: 18px; }
  .party { font-size: 11px; line-height: 1.5; }
  .party .label { font-size: 9px; text-transform: uppercase; letter-spacing: .04em; color: #718096; }
  .party strong { font-size: 13px; }
  .notes { font-size: 11px; margin-top: 14px; padding: 8px 10px; border: 1px solid #e2e8f0; border-radius: 6px; }
  .sign { display: flex; justify-content: space-between; margin-top: 40px; font-size: 10px; color: #718096; }
  .sign div { width: 40%; border-top: 1px solid #cbd5e0; padding-top: 4px; }
  @media print { body { margin: 12mm; } th { background: #f7fafc !important; -webkit-print-color-adjust: exact; } }
`;

/** Ouvre une fenêtre d'impression. Renvoie false si le navigateur bloque la fenêtre. */
function openPrintWindow(title: string, body: string): boolean {
  const html = `<!DOCTYPE html><html lang="fr"><head><meta charset="utf-8">
<title>${esc(title)}</title><style>${PRINT_CSS}</style></head><body>
${body}
<script>window.onload = function () { window.print(); };<\/script>
</body></html>`;
  const win = window.open('', '_blank', 'width=1000,height=750');
  if (!win) return false;
  win.document.open();
  win.document.write(html);
  win.document.close();
  return true;
}

const POPUP_BLOCKED = 'Impossible d\u2019ouvrir la fenêtre d\u2019impression. Autorisez les pop-ups pour ce site.';

const poTotal = (o: PurchaseOrder) =>
  o.items?.reduce((s, i) => s + i.quantity_ordered * (i.cost_per_unit ?? 0), 0) ?? 0;

// --- Page --------------------------------------------------------------------

export default function ApprovisionnementPage() {
  const { business, user }       = useAuthStore();
  const { error: notifError, success: notifOk } = useNotificationStore();
  const can = useCan();
  const canManage        = can('manage_inventory');
  const canSeeFinancials = can('view_financials');

  const [entries, setEntries]       = useState<StockEntry[]>([]);
  const [suppliers, setSuppliers]   = useState<Supplier[]>([]);
  const [orders, setOrders]         = useState<PurchaseOrder[]>([]);
  const [loading, setLoading]       = useState(true);

  const [activeTab, setActiveTab]   = useUrlTab<PageTab>('historique', ['historique', 'commandes']);
  const [showModal, setShowModal]   = useState(false);
  const [showPOModal, setShowPOModal] = useState(false);
  const [showSupplierPanel, setShowSupplierPanel] = useState(false);
  const [pendingOrderId, setPendingOrderId] = useState<string | null>(null);
  const [editingEntry, setEditingEntry] = useState<StockEntry | null>(null);

  const [search, setSearch]         = useState('');
  const [period, setPeriod]         = useState<Period>('month');
  const [supplierFilter, setSupplierFilter] = useState('');
  // Période « Dates » : plage libre, interrogée côté serveur (la liste
  // principale ne contient que les STOCK_ENTRIES_LIMIT dernières entrées).
  const [dateFrom, setDateFrom]     = useState('');
  const [dateTo, setDateTo]         = useState('');
  const [rangeEntries, setRangeEntries] = useState<StockEntry[] | null>(null);
  const [rangeLoading, setRangeLoading] = useState(false);

  const { lowStock } = useLowStockAlerts(business?.id ?? '');

  const fetchAll = useCallback(async (silent = false) => {
    if (!business?.id) return;
    if (!silent) setLoading(true);
    try {
      const [e, s, o] = await Promise.all([
        getStockEntries(business.id),
        getSuppliers(business.id),
        getPurchaseOrders(business.id),
      ]);
      setEntries(e);
      setSuppliers(s);
      setOrders(o);
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      if (!silent) setLoading(false);
    }
  }, [business?.id]);

  useEffect(() => { fetchAll(); }, [fetchAll]);

  // Recharge aussi après un ajout/une correction (`entries` change via fetchAll).
  const hasRange = period === 'custom' && !!(dateFrom || dateTo);
  useEffect(() => {
    if (!business?.id || !hasRange) { setRangeEntries(null); return; }
    let stale = false;
    setRangeLoading(true);
    getStockEntries(business.id, undefined, { dateFrom: dateFrom || undefined, dateTo: dateTo || undefined })
      .then((list) => { if (!stale) setRangeEntries(list); })
      .catch((err) => { if (!stale) notifError(toUserError(err)); })
      .finally(() => { if (!stale) setRangeLoading(false); });
    return () => { stale = true; };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [business?.id, hasRange, dateFrom, dateTo, entries]);
  const rangeTruncated = hasRange && (rangeEntries?.length ?? 0) >= STOCK_ENTRIES_RANGE_LIMIT;

  // Stats
  const thisMonthEntries = useMemo(() => {
    const cutoff = startOfMonth(new Date());
    return entries.filter(e => new Date(e.created_at) >= cutoff);
  }, [entries]);

  const entryCost = (e: StockEntry) => (e.cost_per_unit ? e.cost_per_unit * e.quantity : 0);

  const spendThisMonth = useMemo(() =>
    thisMonthEntries.reduce((s, e) => s + entryCost(e), 0),
    [thisMonthEntries]
  );

  /** Total dépensé sur l'ensemble des entrées chargées (voir STOCK_ENTRIES_LIMIT). */
  const totalSpend = useMemo(() =>
    entries.reduce((s, e) => s + entryCost(e), 0),
    [entries]
  );

  /** Nombre d'entrées de ce mois sans coût renseigné — la dépense est alors sous-estimée. */
  const monthEntriesMissingCost = useMemo(
    () => thisMonthEntries.filter(e => !e.cost_per_unit).length,
    [thisMonthEntries]
  );

  // Fournisseur principal : classé par dépense totale (et non par nb d'entrées).
  const topSupplier = useMemo(() => {
    const agg: Record<string, { spend: number; count: number }> = {};
    entries.forEach(e => {
      if (!e.supplier) return;
      const a = (agg[e.supplier] ??= { spend: 0, count: 0 });
      a.spend += entryCost(e);
      a.count += 1;
    });
    const top = Object.entries(agg).sort((a, b) => b[1].spend - a[1].spend || b[1].count - a[1].count)[0];
    return top ? { name: top[0], spend: top[1].spend, count: top[1].count } : null;
  }, [entries]);

  // Produit top : classé par quantité totale réapprovisionnée.
  const topProduct = useMemo(() => {
    const agg: Record<string, { name: string; qty: number; count: number }> = {};
    entries.forEach(e => {
      if (!e.product_id) return;
      const a = (agg[e.product_id] ??= { name: e.product?.name ?? '?', qty: 0, count: 0 });
      a.qty   += e.quantity;
      a.count += 1;
    });
    return Object.values(agg).sort((a, b) => b.qty - a.qty || b.count - a.count)[0] ?? null;
  }, [entries]);

  const supplierOptions = useMemo(() =>
    Array.from(new Set(entries.map(e => e.supplier).filter(Boolean) as string[])).sort(),
    [entries]
  );

  // Filtered history list
  const filtered = useMemo(() => {
    const cutoff = cutoffForPeriod(period);
    let list = hasRange
      ? [...(rangeEntries ?? [])]
      : cutoff ? entries.filter(e => new Date(e.created_at) >= cutoff) : [...entries];
    if (supplierFilter) list = list.filter(e => e.supplier === supplierFilter);
    if (search) {
      const q = search.toLowerCase();
      list = list.filter(e =>
        e.product?.name.toLowerCase().includes(q) ||
        e.supplier?.toLowerCase().includes(q) ||
        e.notes?.toLowerCase().includes(q)
      );
    }
    return list;
  }, [entries, rangeEntries, hasRange, period, supplierFilter, search]);

  const hasActiveFilter = search !== '' || supplierFilter !== '' || period !== 'all';
  const clearFilters = () => { setSearch(''); setSupplierFilter(''); setPeriod('all'); setDateFrom(''); setDateTo(''); };

  /** Total du « Coût total » pour les entrées actuellement affichées (après filtres). */
  const filteredTotalCost = useMemo(() =>
    filtered.reduce((s, e) => s + entryCost(e), 0),
    [filtered]
  );

  /** Libellé des filtres actifs, repris en tête du document imprimé. */
  function filtersLabel(): string {
    const parts: string[] = [];
    if (period === 'custom') {
      const d = (v: string) => format(new Date(`${v}T00:00:00`), 'dd/MM/yyyy');
      if (dateFrom && dateTo) parts.push(`Du ${d(dateFrom)} au ${d(dateTo)}`);
      else if (dateFrom)      parts.push(`Depuis le ${d(dateFrom)}`);
      else if (dateTo)        parts.push(`Jusqu'au ${d(dateTo)}`);
    } else {
      parts.push(({ all: 'Toutes les dates', today: "Aujourd'hui", week: 'Cette semaine', month: 'Ce mois' } as const)[period]);
    }
    if (supplierFilter) parts.push(`Fournisseur : ${supplierFilter}`);
    if (search)         parts.push(`Recherche : « ${search} »`);
    return parts.join(' · ');
  }

  function printHistory() {
    const cur = business?.currency;
    const now = format(new Date(), "d MMMM yyyy 'à' HH:mm", { locale: fr });
    const title = `Historique des approvisionnements \u2014 ${business?.name ?? ''}`.trim();
    const n = filtered.length;
    const totalQty = filtered.reduce((s, e) => s + e.quantity, 0);

    const rows = filtered.map((e) => {
      const unit = e.product?.unit ?? 'pièce';
      const pack = e.packaging_qty && e.packaging_size
        ? `${e.packaging_qty} ${esc(e.packaging_unit ?? 'colis')} \u00D7 ${e.packaging_size} ${esc(unit)}`
        : '\u2014';
      const by = (e.creator as { full_name?: string } | null)?.full_name;
      const cost = entryCost(e);
      return `<tr>
        <td class="nowrap">${esc(format(new Date(e.created_at), 'dd/MM/yyyy HH:mm'))}</td>
        <td>${esc(e.product?.name ?? '\u2014')}${e.notes ? `<div class="note">${esc(e.notes)}</div>` : ''}</td>
        <td>${pack}</td>
        <td class="num">+${e.quantity} ${esc(unit)}</td>
        <td>${esc(e.supplier ?? '\u2014')}</td>
        ${canSeeFinancials ? `<td class="num">${e.cost_per_unit ? esc(formatCurrency(e.cost_per_unit, cur)) : '\u2014'}</td>
        <td class="num">${cost ? esc(formatCurrency(cost, cur)) : '\u2014'}</td>` : ''}
        <td>${esc(by ?? '\u2014')}</td>
      </tr>`;
    }).join('');

    const body = `  <h1>${esc(title)}</h1>
  <div class="meta">${esc(filtersLabel())} \u00B7 ${n} entrée${n !== 1 ? 's' : ''} \u00B7 Imprimé le ${esc(now)}</div>
  <table>
    <thead><tr>
      <th>Date</th><th>Produit</th><th>Conditionnement</th><th class="num">Qté reçue</th><th>Fournisseur</th>
      ${canSeeFinancials ? '<th class="num">Coût unitaire</th><th class="num">Coût total</th>' : ''}
      <th>Par</th>
    </tr></thead>
    <tbody>${rows}</tbody>
    <tfoot><tr>
      <td colspan="3">Total (${n} entrée${n !== 1 ? 's' : ''})</td>
      <td class="num">+${totalQty}</td>
      <td></td>
      ${canSeeFinancials ? `<td></td><td class="num">${esc(formatCurrency(filteredTotalCost, cur))}</td>` : ''}
      <td></td>
    </tr></tfoot>
  </table>
`;

    if (!openPrintWindow(title, body)) notifError(POPUP_BLOCKED);
  }

  /** Liste de tous les bons de commande. */
  function printOrders() {
    const cur = business?.currency;
    const now = format(new Date(), "d MMMM yyyy 'à' HH:mm", { locale: fr });
    const title = `Bons de commande \u2014 ${business?.name ?? ''}`.trim();
    const n = orders.length;
    const rows = orders.map((o) => {
      const items = (o.items ?? [])
        .map(i => `${esc(i.product?.name ?? '?')} \u00D7 ${i.quantity_ordered}`)
        .join(', ') || '\u2014';
      const total = poTotal(o);
      return `<tr>
        <td class="nowrap">${esc(format(new Date(o.created_at), 'dd/MM/yyyy'))}</td>
        <td>${esc(o.reference ?? '\u2014')}</td>
        <td>${esc(o.supplier_name ?? o.supplier?.name ?? '\u2014')}</td>
        <td>${items}${o.notes ? `<div class="note">${esc(o.notes)}</div>` : ''}</td>
        <td>${esc(PO_STATUS_CFG[o.status].label)}</td>
        ${canSeeFinancials ? `<td class="num">${total ? esc(formatCurrency(total, cur)) : '\u2014'}</td>` : ''}
      </tr>`;
    }).join('');
    const grand = orders.filter(o => o.status !== 'cancelled').reduce((s, o) => s + poTotal(o), 0);
    const body = `
  <h1>${esc(title)}</h1>
  <div class="meta">${n} bon${n !== 1 ? 's' : ''} de commande \u00B7 Imprimé le ${esc(now)}</div>
  <table>
    <thead><tr>
      <th>Date</th><th>Référence</th><th>Fournisseur</th><th>Articles</th><th>Statut</th>
      ${canSeeFinancials ? '<th class="num">Montant</th>' : ''}
    </tr></thead>
    <tbody>${rows}</tbody>
    ${canSeeFinancials ? `<tfoot><tr>
      <td colspan="5">Total hors commandes annulées</td>
      <td class="num">${esc(formatCurrency(grand, cur))}</td>
    </tr></tfoot>` : ''}
  </table>`;
    if (!openPrintWindow(title, body)) notifError(POPUP_BLOCKED);
  }

  /** Un bon de commande, à remettre au fournisseur. */
  function printOrder(o: PurchaseOrder) {
    const cur = business?.currency;
    const supplierName = o.supplier_name ?? o.supplier?.name ?? '\u2014';
    const title = `Bon de commande${o.reference ? ` ${o.reference}` : ''} \u2014 ${supplierName}`;
    const showReceived = o.status === 'received';
    const items = o.items ?? [];
    const rows = items.map((i) => {
      const unit = i.product?.unit ?? 'pièce';
      const pack = i.packaging_qty && i.packaging_size
        ? `${i.packaging_qty} ${esc(i.packaging_unit ?? 'colis')} \u00D7 ${i.packaging_size} ${esc(unit)}`
        : '\u2014';
      const line = i.quantity_ordered * (i.cost_per_unit ?? 0);
      return `<tr>
        <td>${esc(i.product?.name ?? '?')}</td>
        <td>${pack}</td>
        <td class="num">${i.quantity_ordered} ${esc(unit)}</td>
        ${showReceived ? `<td class="num">${i.quantity_received ?? '\u2014'}</td>` : ''}
        ${canSeeFinancials ? `<td class="num">${i.cost_per_unit ? esc(formatCurrency(i.cost_per_unit, cur)) : '\u2014'}</td>
        <td class="num">${line ? esc(formatCurrency(line, cur)) : '\u2014'}</td>` : ''}
      </tr>`;
    }).join('');
    const dates = [
      `Créé le ${format(new Date(o.created_at), 'dd/MM/yyyy')}`,
      o.ordered_at  ? `commandé le ${format(new Date(o.ordered_at), 'dd/MM/yyyy')}`   : '',
      o.received_at ? `reçu le ${format(new Date(o.received_at), 'dd/MM/yyyy')}`     : '',
    ].filter(Boolean).join(' \u00B7 ');
    const body = `
  <h1>Bon de commande${o.reference ? ` n° ${esc(o.reference)}` : ''}</h1>
  <div class="meta">${esc(dates)} \u00B7 Statut : ${esc(PO_STATUS_CFG[o.status].label)}</div>
  <div class="head">
    <div class="party">
      <div class="label">Client</div>
      <strong>${esc(business?.name ?? '')}</strong>
      ${business?.address ? `<div>${esc(business.address)}</div>` : ''}
      ${business?.phone ? `<div>${esc(business.phone)}</div>` : ''}
      ${business?.email ? `<div>${esc(business.email)}</div>` : ''}
    </div>
    <div class="party" style="text-align:right">
      <div class="label">Fournisseur</div>
      <strong>${esc(supplierName)}</strong>
    </div>
  </div>
  <table>
    <thead><tr>
      <th>Produit</th><th>Conditionnement</th><th class="num">Qté commandée</th>
      ${showReceived ? '<th class="num">Qté reçue</th>' : ''}
      ${canSeeFinancials ? '<th class="num">Coût unitaire</th><th class="num">Total</th>' : ''}
    </tr></thead>
    <tbody>${rows}</tbody>
    ${canSeeFinancials ? `<tfoot><tr>
      <td colspan="${showReceived ? 5 : 4}">Total (${items.length} article${items.length !== 1 ? 's' : ''})</td>
      <td class="num">${esc(formatCurrency(poTotal(o), cur))}</td>
    </tr></tfoot>` : ''}
  </table>
  ${o.notes ? `<div class="notes"><strong>Notes :</strong> ${esc(o.notes)}</div>` : ''}
  <div class="sign"><div>Signature client</div><div>Signature fournisseur</div></div>`;
    if (!openPrintWindow(title, body)) notifError(POPUP_BLOCKED);
  }

  const pendingOrders = orders.filter(o => o.status === 'draft' || o.status === 'ordered').length;

  async function handlePOStatus(order: PurchaseOrder, status: POStatus) {
    if (!business || !user) return;
    if (!canManage) { notifError("Vous n'avez pas la permission de gérer les commandes."); return; }
    if (pendingOrderId) return;               // une opération déjà en cours — anti double-clic
    setPendingOrderId(order.id);
    try {
      if (status === 'received') {
        await receivePurchaseOrder(business.id, order, user.id);
        notifOk(`Commande réceptionnée — stock mis à jour`);
      } else {
        await updatePOStatus(order.id, status, order.status);
      }
      await fetchAll(true);
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setPendingOrderId(null);
    }
  }

  return (
    <div className="flex flex-col h-full overflow-hidden">

      {/* Header */}
      <div className="px-4 sm:px-6 py-4 border-b border-surface-border space-y-4 shrink-0">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h1 className="text-xl font-bold text-content-primary flex items-center gap-2">
              <TrendingUp className="w-5 h-5 text-content-brand" />
              Approvisionnements
            </h1>
            <p className="text-xs text-content-muted mt-0.5">
              {entries.length} entrée{entries.length !== 1 ? 's' : ''} — {new Set(entries.map(e => e.product_id)).size} produit{new Set(entries.map(e => e.product_id)).size !== 1 ? 's' : ''}
              {entries.length >= STOCK_ENTRIES_LIMIT && (
                <span className="text-status-warning"> · {STOCK_ENTRIES_LIMIT} dernières seulement — stats partielles</span>
              )}
            </p>
          </div>
          <div className="flex gap-2 shrink-0">
            {activeTab === 'historique' ? (
              <button
                onClick={printHistory}
                disabled={loading || filtered.length === 0}
                className="btn-secondary p-2.5 disabled:opacity-40" title="Imprimer l'historique (filtres appliqués)"
                aria-label="Imprimer l'historique"
              >
                <Printer className="w-4 h-4" />
              </button>
            ) : (
              <button
                onClick={printOrders}
                disabled={loading || orders.length === 0}
                className="btn-secondary p-2.5 disabled:opacity-40" title="Imprimer la liste des commandes"
                aria-label="Imprimer la liste des commandes"
              >
                <Printer className="w-4 h-4" />
              </button>
            )}
            {canSeeFinancials && (
              <button
                onClick={() => exportCSV(filtered)}
                className="btn-secondary p-2.5" title="Exporter CSV"
              >
                <Download className="w-4 h-4" />
              </button>
            )}
            <button
              onClick={() => setShowSupplierPanel(true)}
              className="btn-secondary p-2.5" title="Gérer les fournisseurs"
            >
              <Building2 className="w-4 h-4" />
            </button>
            <button
              onClick={() => fetchAll(true)}
              className="btn-secondary p-2.5" title="Actualiser"
            >
              <RefreshCw className={`w-4 h-4 ${loading ? 'animate-spin' : ''}`} />
            </button>
            {canManage && (
              <button
                onClick={() => activeTab === 'commandes' ? setShowPOModal(true) : setShowModal(true)}
                className="btn-primary flex items-center gap-2 h-10 px-4"
              >
                <Plus className="w-4 h-4" />
                <span className="hidden sm:inline">
                  {activeTab === 'commandes' ? 'Nouvelle commande' : 'Nouvel approvisionnement'}
                </span>
                <span className="sm:hidden">Nouveau</span>
              </button>
            )}
          </div>
        </div>

        {/* Stats cards */}
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-2 sm:gap-3">
          {canSeeFinancials && (
            <div className="bg-surface-input rounded-xl p-3 border border-surface-border">
              <p className="text-[10px] text-content-muted uppercase tracking-wide font-semibold mb-1">Total approvisionnements</p>
              <p className="text-base font-black text-content-primary leading-tight truncate">
                {totalSpend > 0 ? formatCurrency(totalSpend, business?.currency) : '—'}
              </p>
              <p className="text-[10px] text-content-muted mt-0.5">
                {entries.length} entrée{entries.length !== 1 ? 's' : ''} au total
              </p>
            </div>
          )}
          {canSeeFinancials && (
            <div className="bg-surface-input rounded-xl p-3 border border-surface-border">
              <p className="text-[10px] text-content-muted uppercase tracking-wide font-semibold mb-1">Dépense ce mois</p>
              <p className="text-base font-black text-content-primary leading-tight truncate">
                {spendThisMonth > 0 ? formatCurrency(spendThisMonth, business?.currency) : '—'}
              </p>
              <p className="text-[10px] text-content-muted mt-0.5">
                {thisMonthEntries.length} entrée{thisMonthEntries.length !== 1 ? 's' : ''}
                {monthEntriesMissingCost > 0 && (
                  <span className="text-status-warning"> · {monthEntriesMissingCost} sans coût</span>
                )}
              </p>
            </div>
          )}
          <div className="bg-surface-input rounded-xl p-3 border border-surface-border">
            <p className="text-[10px] text-content-muted uppercase tracking-wide font-semibold mb-1">Fournisseur principal</p>
            <p className="text-base font-black text-content-primary leading-tight truncate">
              {topSupplier?.name ?? '—'}
            </p>
            <p className="text-[10px] text-content-muted mt-0.5">
              {topSupplier
                ? (canSeeFinancials
                    ? `${formatCurrency(topSupplier.spend, business?.currency)} · ${topSupplier.count} entrée${topSupplier.count > 1 ? 's' : ''}`
                    : `${topSupplier.count} entrée${topSupplier.count > 1 ? 's' : ''}`)
                : 'Aucun renseigné'}
            </p>
          </div>
          <div className="bg-surface-input rounded-xl p-3 border border-surface-border">
            <p className="text-[10px] text-content-muted uppercase tracking-wide font-semibold mb-1">Produit top</p>
            <p className="text-base font-black text-content-primary leading-tight truncate">
              {topProduct?.name ?? '—'}
            </p>
            <p className="text-[10px] text-content-muted mt-0.5">
              {topProduct
                ? `${topProduct.qty} ${topProduct.qty > 1 ? 'unités' : 'unité'} · ${topProduct.count} entrée${topProduct.count > 1 ? 's' : ''}`
                : 'Aucune entrée'}
            </p>
          </div>
          <div className={`rounded-xl p-3 border ${lowStock.length > 0 ? 'bg-badge-error border-status-error/30' : 'bg-surface-input border-surface-border'}`}>
            <p className="text-[10px] text-content-muted uppercase tracking-wide font-semibold mb-1">Stock bas</p>
            <p className={`text-base font-black leading-tight ${lowStock.length > 0 ? 'text-status-error' : 'text-content-primary'}`}>
              {lowStock.length > 0 ? lowStock.length : '—'}
            </p>
            <p className="text-[10px] text-content-muted mt-0.5">
              {lowStock.length === 0 ? 'Tout est OK' : `produit${lowStock.length > 1 ? 's' : ''} à réapprovisionner`}
            </p>
          </div>
        </div>

        {/* Low stock alert */}
        {lowStock.length > 0 && (
          <div className="flex items-start gap-2 px-4 py-3 rounded-xl border border-status-error bg-badge-error text-sm">
            <AlertTriangle className="w-4 h-4 text-status-error shrink-0 mt-0.5" />
            <div>
              <p className="font-medium text-status-error">
                {lowStock.filter(p => (p.stock ?? 0) <= 0).length > 0
                  ? `${lowStock.filter(p => (p.stock ?? 0) <= 0).length} produit(s) en rupture totale`
                  : `${lowStock.length} produit(s) avec stock bas (≤ ${LOW_STOCK_THRESHOLD})`}
              </p>
              <p className="text-xs text-content-secondary mt-0.5">
                {lowStock.slice(0, 3).map(p => p.name).join(', ')}
                {lowStock.length > 3 ? ` et ${lowStock.length - 3} autres…` : ''}
              </p>
            </div>
          </div>
        )}

        {/* Tabs */}
        <div className="flex gap-1 border-b -mb-4 border-surface-border">
          {([
            { id: 'historique', icon: Package,      label: 'Historique', desc: 'Entrées de stock reçues',           badge: 0 },
            { id: 'commandes',  icon: ClipboardList, label: 'Commandes',  desc: 'Bons de commande fournisseur', badge: pendingOrders },
          ] as const).map(({ id, icon: Icon, label, desc, badge }) => (
            <button
              key={id}
              onClick={() => setActiveTab(id)}
              className={cn(
                'relative px-4 py-2.5 text-left transition-colors flex items-start gap-2.5',
                activeTab === id
                  ? 'text-content-brand border-b-2 border-brand-500'
                  : 'text-content-secondary hover:text-content-primary'
              )}
            >
              <Icon className="w-4 h-4 mt-0.5 flex-shrink-0" />
              <div>
                <p className="text-sm font-bold leading-tight flex items-center gap-1.5">
                  {label}
                  {badge > 0 && (
                    <span className="bg-brand-500 text-white text-[10px] font-black px-1.5 py-0.5 rounded-full leading-none">
                      {badge}
                    </span>
                  )}
                </p>
                <p className="text-[11px] opacity-60 leading-tight mt-0.5 hidden sm:block">{desc}</p>
              </div>
            </button>
          ))}
        </div>
      </div>

      {/* --- Historique tab --- */}
      {activeTab === 'historique' && (
        <>
          {/* Context hint */}
          <div className="px-4 sm:px-6 pt-3 pb-0 shrink-0">
            <p className="text-[11px] text-content-secondary flex items-center gap-1.5">
              <Package className="w-3.5 h-3.5 flex-shrink-0" />
              Chaque ligne est un approvisionnement reçu. Le stock produit est mis à jour automatiquement à chaque entrée.
            </p>
          </div>
          {/* Filters */}
          <div className="px-4 sm:px-6 pt-3 pb-3 flex flex-col sm:flex-row gap-2 shrink-0">
            <div className="relative flex-1">
              <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-content-secondary" />
              <input type="text" placeholder="Produit, fournisseur, notes…"
                value={search} onChange={e => setSearch(e.target.value)}
                className="input pl-10 w-full" />
            </div>
            <div className="flex gap-1 bg-surface-input rounded-xl p-1 border border-surface-border shrink-0">
              {(Object.keys(PERIOD_LABELS) as Period[]).map(p => (
                <button key={p} onClick={() => setPeriod(p)}
                  className={`px-3 py-1.5 rounded-lg text-xs font-bold transition-colors ${
                    period === p ? 'bg-brand-500 text-white' : 'text-content-secondary hover:text-content-primary'
                  }`}
                >
                  {PERIOD_LABELS[p]}
                </button>
              ))}
            </div>
            {supplierOptions.length > 0 && (
              <select value={supplierFilter} onChange={e => setSupplierFilter(e.target.value)}
                className="input shrink-0 text-sm"
              >
                <option value="">Tous les fournisseurs</option>
                {supplierOptions.map(s => <option key={s} value={s}>{s}</option>)}
              </select>
            )}
          </div>
          {period === 'custom' && (
            <div className="px-4 sm:px-6 pb-3 flex items-center gap-2 flex-wrap shrink-0">
              <label className="flex items-center gap-1.5 text-xs text-content-secondary">
                Du
                <input
                  type="date"
                  value={dateFrom}
                  max={dateTo || undefined}
                  onChange={(e) => setDateFrom(e.target.value)}
                  className="input h-8 text-sm py-0"
                />
              </label>
              <label className="flex items-center gap-1.5 text-xs text-content-secondary">
                Au
                <input
                  type="date"
                  value={dateTo}
                  min={dateFrom || undefined}
                  onChange={(e) => setDateTo(e.target.value)}
                  className="input h-8 text-sm py-0"
                />
              </label>
              {!hasRange && (
                <span className="text-xs text-content-muted">Choisissez une date de début et/ou de fin.</span>
              )}
              {rangeTruncated && (
                <span className="text-xs text-status-warning">
                  {STOCK_ENTRIES_RANGE_LIMIT} entrées les plus récentes seulement — réduisez la plage.
                </span>
              )}
            </div>
          )}

          <div className="flex-1 overflow-y-auto">
            {loading || (hasRange && rangeLoading && rangeEntries === null) ? (
              <div className="flex items-center justify-center h-32 text-content-secondary text-sm">Chargement…</div>
            ) : filtered.length === 0 ? (
              <div className="flex flex-col items-center justify-center h-48 text-content-primary gap-3">
                <Filter className="w-10 h-10 opacity-30" />
                <p className="font-medium">
                  {hasActiveFilter ? 'Aucun résultat pour ces filtres' : 'Aucun approvisionnement enregistré'}
                </p>
                {hasActiveFilter ? (
                  <button onClick={clearFilters}
                    className="btn-secondary text-sm">Effacer les filtres</button>
                ) : canManage ? (
                  <button onClick={() => setShowModal(true)} className="btn-primary flex items-center gap-2 mt-2">
                    <Plus className="w-4 h-4" /> Premier approvisionnement
                  </button>
                ) : null}
              </div>
            ) : (
              <>
                {/* Mobile cards */}
                <div className="md:hidden divide-y divide-surface-border">
                  {filtered.map(entry => {
                    const unit      = entry.product?.unit ?? 'pièce';
                    const totalCost = entry.cost_per_unit ? entry.cost_per_unit * entry.quantity : null;
                    const hasPack   = entry.packaging_qty && entry.packaging_size;
                    return (
                      <div key={entry.id} className="px-4 py-3 space-y-1.5">
                        <div className="flex items-start justify-between gap-2">
                          <div className="flex items-center gap-2.5 min-w-0">
                            <div className="w-8 h-8 rounded-lg bg-surface-input flex items-center justify-center shrink-0">
                              <Package className="w-4 h-4 text-content-brand" />
                            </div>
                            <div className="min-w-0">
                              <p className="text-sm font-bold text-content-primary truncate">{entry.product?.name ?? '—'}</p>
                              {entry.supplier && <p className="text-xs text-content-muted truncate">{entry.supplier}</p>}
                            </div>
                          </div>
                          <div className="flex items-center gap-1 shrink-0">
                            <span className="text-sm font-black text-status-success whitespace-nowrap">
                              +{entry.quantity} {unit}
                            </span>
                            {canManage && (
                              <button
                                onClick={() => setEditingEntry(entry)}
                                className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover transition-colors"
                                title="Modifier"
                              >
                                <Pencil className="w-3.5 h-3.5" />
                              </button>
                            )}
                          </div>
                        </div>
                        <div className="flex items-center justify-between pl-10">
                          <div className="flex items-center gap-3">
                            {hasPack && (
                              <span className="text-[10px] text-content-muted">
                                {entry.packaging_qty} {entry.packaging_unit ?? 'colis'} × {entry.packaging_size} {unit}
                              </span>
                            )}
                            {totalCost != null && canSeeFinancials && (
                              <span className="text-xs font-semibold text-content-primary">
                                {formatCurrency(totalCost, business?.currency)}
                              </span>
                            )}
                          </div>
                          <span className="text-[10px] text-content-muted">
                            {format(new Date(entry.created_at), 'dd MMM yy', { locale: fr })}
                          </span>
                        </div>
                      </div>
                    );
                  })}
                </div>

                {/* Desktop table */}
                <table className="hidden md:table w-full">
                  <thead className="sticky top-0 bg-surface-card border-b border-surface-border z-10">
                    <tr className="text-left text-xs text-content-secondary uppercase tracking-wide">
                      <th className="px-4 py-3 whitespace-nowrap">Date</th>
                      <th className="px-4 py-3 whitespace-nowrap">Produit</th>
                      <th className="px-4 py-3 whitespace-nowrap hidden lg:table-cell">Conditionnement</th>
                      <th className="px-4 py-3 whitespace-nowrap">Qté reçue</th>
                      <th className="px-4 py-3 whitespace-nowrap">Fournisseur</th>
                      {canSeeFinancials && <th className="px-4 py-3 whitespace-nowrap">Coût total</th>}
                      <th className="px-4 py-3 whitespace-nowrap hidden lg:table-cell">Par</th>
                      {canManage && <th className="px-4 py-3 whitespace-nowrap" />}
                    </tr>
                  </thead>
                  <tbody>
                    {filtered.map(entry => {
                      const unit      = entry.product?.unit ?? 'pièce';
                      const totalCost = entry.cost_per_unit ? entry.cost_per_unit * entry.quantity : null;
                      const hasPack   = entry.packaging_qty && entry.packaging_size;
                      return (
                        <tr key={entry.id} className="border-b border-surface-border hover:bg-surface-hover transition-colors">
                          <td className="px-4 py-3 text-xs text-content-secondary whitespace-nowrap">
                            {format(new Date(entry.created_at), 'dd MMM yy', { locale: fr })}
                            <br /><span className="text-content-muted">{format(new Date(entry.created_at), 'HH:mm')}</span>
                          </td>
                          <td className="px-4 py-3 max-w-[180px]">
                            <div className="flex items-center gap-2 min-w-0">
                              <div className="w-7 h-7 rounded-lg bg-surface-input flex items-center justify-center shrink-0">
                                <Package className="w-3.5 h-3.5 text-content-primary" />
                              </div>
                              <span className="text-sm font-medium text-content-primary truncate">{entry.product?.name ?? '—'}</span>
                            </div>
                          </td>
                          <td className="px-4 py-3 text-sm text-content-secondary hidden lg:table-cell whitespace-nowrap">
                            {hasPack
                              ? <span>{entry.packaging_qty} {entry.packaging_unit ?? 'colis'} — {entry.packaging_size} {unit}</span>
                              : <span className="text-content-muted">—</span>}
                          </td>
                          <td className="px-4 py-3 whitespace-nowrap">
                            <span className="text-sm font-bold text-status-success">+{entry.quantity} {unit}</span>
                          </td>
                          <td className="px-4 py-3 text-sm text-content-secondary max-w-[140px]">
                            <span className="truncate block">{entry.supplier ?? <span className="text-content-muted">—</span>}</span>
                          </td>
                          {canSeeFinancials && (
                            <td className="px-4 py-3 text-sm whitespace-nowrap">
                              {totalCost != null
                                ? <span className="text-content-primary font-medium">{formatCurrency(totalCost, business?.currency)}</span>
                                : <span className="text-content-muted">—</span>}
                            </td>
                          )}
                          <td className="px-4 py-3 text-xs text-content-primary hidden lg:table-cell max-w-[120px]">
                            <span className="truncate block">
                              {(entry.creator as { full_name?: string } | null)?.full_name ?? '—'}
                            </span>
                          </td>
                          {canManage && (
                            <td className="px-4 py-3 whitespace-nowrap">
                              <button
                                onClick={() => setEditingEntry(entry)}
                                className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover transition-colors"
                                title="Modifier"
                              >
                                <Pencil className="w-3.5 h-3.5" />
                              </button>
                            </td>
                          )}
                        </tr>
                      );
                    })}
                  </tbody>
                  {canSeeFinancials && (
                    <tfoot className="sticky bottom-0 bg-surface-card border-t border-surface-border">
                      <tr>
                        <td className="px-4 py-3" />
                        <td className="px-4 py-3" />
                        <td className="px-4 py-3 hidden lg:table-cell" />
                        <td className="px-4 py-3" />
                        <td className="px-4 py-3 text-xs font-bold text-content-secondary uppercase tracking-wide text-right">
                          Total ({filtered.length})
                        </td>
                        <td className="px-4 py-3 whitespace-nowrap">
                          <span className="text-sm font-black text-content-primary">
                            {formatCurrency(filteredTotalCost, business?.currency)}
                          </span>
                        </td>
                        <td className="px-4 py-3 hidden lg:table-cell" />
                        {canManage && <td className="px-4 py-3" />}
                      </tr>
                    </tfoot>
                  )}
                </table>
              </>
            )}
          </div>
          {/* Mobile total footer */}
          {!loading && filtered.length > 0 && canSeeFinancials && (
            <div className="md:hidden px-4 py-3 border-t border-surface-border flex items-center justify-between shrink-0">
              <span className="text-xs font-bold text-content-secondary uppercase tracking-wide">
                Total ({filtered.length})
              </span>
              <span className="text-sm font-black text-content-primary">
                {formatCurrency(filteredTotalCost, business?.currency)}
              </span>
            </div>
          )}
        </>
      )}

      {/* --- Commandes tab --- */}
      {activeTab === 'commandes' && (
        <div className="flex-1 overflow-y-auto px-4 sm:px-6 py-4">
          <p className="text-[11px] text-content-secondary flex items-center gap-1 flex-wrap mb-4">
            <ClipboardList className="w-3.5 h-3.5 flex-shrink-0" />
            Flux&nbsp;:
            <span className="text-content-secondary font-semibold">Brouillon</span>
            <span>→</span>
            <span className="text-content-brand font-semibold">Commandé</span>
            <span>→</span>
            <span className="text-status-success font-semibold">Reçu</span>
            <span className="opacity-50 ml-1">· La réception met le stock à jour automatiquement</span>
          </p>
          {loading ? (
            <div className="flex items-center justify-center h-32 text-content-secondary text-sm">Chargement…</div>
          ) : orders.length === 0 ? (
            <div className="flex flex-col items-center justify-center h-48 text-content-muted gap-3">
              <ClipboardList className="w-10 h-10 opacity-30" />
              <p className="text-sm font-medium">Aucun bon de commande</p>
              {canManage && (
                <button onClick={() => setShowPOModal(true)} className="btn-primary flex items-center gap-2">
                  <Plus className="w-4 h-4" /> Première commande
                </button>
              )}
            </div>
          ) : (
            <div className="space-y-3">
              {orders.map(order => {
                const cfg          = PO_STATUS_CFG[order.status];
                const supplierName = order.supplier_name ?? order.supplier?.name ?? '—';
                const itemCount    = order.items?.length ?? 0;
                const totalEstim   = poTotal(order);
                return (
                  <div key={order.id} className="bg-surface-card rounded-2xl border border-surface-border p-4 space-y-3">
                    <div className="flex items-start justify-between gap-3">
                      <div className="min-w-0">
                        <div className="flex items-center gap-2 flex-wrap">
                          <p className="font-bold text-content-primary text-sm">{supplierName}</p>
                          {order.reference && (
                            <span className="text-xs text-content-muted bg-surface-input px-2 py-0.5 rounded-full">
                              {order.reference}
                            </span>
                          )}
                        </div>
                        <p className="text-xs text-content-muted mt-0.5">
                          {itemCount} article{itemCount > 1 ? 's' : ''}
                          {totalEstim > 0 && canSeeFinancials ? ` · ${formatCurrency(totalEstim, business?.currency)}` : ''}
                          {' · '}{format(new Date(order.created_at), 'dd MMM yy', { locale: fr })}
                        </p>
                        {order.notes && <p className="text-xs text-content-muted italic mt-0.5 truncate">{order.notes}</p>}
                        {/* Items preview */}
                        {order.items && order.items.length > 0 && (
                          <div className="flex flex-wrap gap-1 mt-2">
                            {order.items.slice(0, 4).map(item => (
                              <span key={item.id} className="text-[10px] bg-surface-input text-content-secondary px-2 py-0.5 rounded-full">
                                {item.product?.name ?? '?'} × {item.quantity_ordered}
                              </span>
                            ))}
                            {order.items.length > 4 && (
                              <span className="text-[10px] text-content-muted px-1">+{order.items.length - 4} autres</span>
                            )}
                          </div>
                        )}
                      </div>
                      <div className="flex items-center gap-1 shrink-0">
                        <span className={`text-[10px] font-bold px-2 py-1 rounded-full border ${cfg.color}`}>
                          {cfg.label}
                        </span>
                        <button
                          onClick={() => printOrder(order)}
                          className="p-2 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover transition-colors"
                          title="Imprimer le bon de commande"
                          aria-label="Imprimer le bon de commande"
                        >
                          <Printer className="w-4 h-4" />
                        </button>
                      </div>
                    </div>

                    {/* Action buttons */}
                    {canManage && (order.status === 'draft' || order.status === 'ordered') && (() => {
                      const busy = pendingOrderId === order.id;
                      const anyBusy = pendingOrderId !== null;
                      return (
                        <div className="flex gap-2 pt-2 border-t border-surface-border">
                          {order.status === 'draft' && (
                            <button
                              onClick={() => handlePOStatus(order, 'ordered')}
                              disabled={anyBusy}
                              className="flex-1 py-2 rounded-xl border border-brand-500/30 bg-badge-brand text-content-brand text-xs font-bold hover:bg-brand-500/20 transition-colors disabled:opacity-50 disabled:cursor-not-allowed"
                            >
                              {busy ? 'Traitement…' : 'Marquer commandé'}
                            </button>
                          )}
                          {order.status === 'ordered' && (
                            <button
                              onClick={() => handlePOStatus(order, 'received')}
                              disabled={anyBusy}
                              className="flex-1 py-2 rounded-xl border border-status-success/30 bg-badge-success text-status-success text-xs font-bold hover:bg-status-success/20 transition-colors disabled:opacity-50 disabled:cursor-not-allowed"
                            >
                              {busy ? 'Réception…' : 'Réceptionner'}
                            </button>
                          )}
                          <button
                            onClick={() => handlePOStatus(order, 'cancelled')}
                            disabled={anyBusy}
                            className="px-3 py-2 rounded-xl border border-surface-border text-content-secondary text-xs font-bold hover:text-status-error hover:border-status-error/30 hover:bg-badge-error transition-colors disabled:opacity-50 disabled:cursor-not-allowed"
                          >
                            Annuler
                          </button>
                        </div>
                      );
                    })()}
                  </div>
                );
              })}
            </div>
          )}
        </div>
      )}

      {/* Modals */}
      {showModal && (
        <StockEntryModal
          suppliers={suppliers}
          onClose={() => setShowModal(false)}
          onSuccess={() => { setShowModal(false); fetchAll(true); }}
        />
      )}
      {editingEntry && (
        <EditStockEntryModal
          entry={editingEntry}
          currency={business?.currency}
          onClose={() => setEditingEntry(null)}
          onSuccess={() => { setEditingEntry(null); fetchAll(true); }}
        />
      )}
      {showPOModal && (
        <POModal
          suppliers={suppliers}
          onClose={() => setShowPOModal(false)}
          onSuccess={() => { setShowPOModal(false); fetchAll(true); }}
        />
      )}
      {showSupplierPanel && business?.id && (
        <SuppliersPanel
          businessId={business.id}
          suppliers={suppliers}
          onClose={() => setShowSupplierPanel(false)}
          onRefresh={() => fetchAll(true)}
        />
      )}
    </div>
  );
}
