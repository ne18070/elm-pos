'use client';
import { confirmAsync } from '@/components/shared/ConfirmDialog';
import { toUserError } from '@/lib/user-error';

import { useState, useEffect, useMemo } from 'react';
import { useUrlTab } from '@/hooks/useUrlTab';
import {
  Plus, Search, Phone, MapPin, Users, Pencil, Trash2,
  ChevronRight, Check, Gift, Store, Upload, Loader2, Crown, Printer, X,
} from 'lucide-react';
import type { ResellerType } from '@services/supabase/resellers';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { ImportModal } from '@/components/resellers/ImportModal';
import { VariantExceptions } from '@/components/resellers/VariantExceptions';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { useCan } from '@/hooks/usePermission';
import { displayCurrency } from '@/lib/utils';
import {
  getResellers, createReseller, updateReseller, deleteReseller,
  getResellerClients, createResellerClient, updateResellerClient, deleteResellerClient,
  getBusinessResellerClients, linkResellerClient, unlinkResellerClient,
  getResellerOffers, createResellerOffer, updateResellerOffer, deleteResellerOffer,
  catalogVariantNames,
} from '@services/supabase/resellers';
import type { VariantOverrides } from '@services/supabase/resellers';
import { supabase } from '@/lib/supabase';
import type { Reseller, ResellerClient, ResellerOffer } from '@services/supabase/resellers';
import type { Product } from '@pos-types';
import { generateResellerBonLivraison, printHtml } from '@/lib/invoice-templates';

const TYPE_LABELS: Record<ResellerType, string> = { gros: 'Gros', demi_gros: 'Demi-gros', detaillant: 'Détaillant' };
const TYPE_COLORS: Record<ResellerType, string> = {
  gros:      'bg-purple-500/10 text-purple-700 dark:text-purple-400 border-purple-500/30',
  demi_gros: 'bg-blue-500/10 text-blue-700 dark:text-blue-400 border-blue-500/30',
  detaillant:'bg-emerald-500/10 text-emerald-700 dark:text-emerald-400 border-emerald-500/30',
};

// --- Bon de livraison modal ---------------------------------------------------

interface BLLine { _id: string; product_id: string; qty: string; price: string }
function newBLLine(): BLLine { return { _id: Math.random().toString(36).slice(2), product_id: '', qty: '1', price: '' }; }

function BonLivraisonModal({ reseller, products, business, onClose }: {
  reseller: Reseller;
  products: Product[];
  business: { name: string; address?: string; phone?: string; email?: string; logo_url?: string; currency?: string; receipt_footer?: string };
  onClose:  () => void;
}) {
  const [lines, setLines]     = useState<BLLine[]>([newBLLine()]);
  const [clientName, setClientName] = useState('');
  const [payment, setPayment] = useState('cash');
  const [paid, setPaid]       = useState('');
  const [notes, setNotes]     = useState('');
  const [date, setDate]       = useState(new Date().toISOString().slice(0, 10));

  function updateLine(id: string, patch: Partial<BLLine>) {
    setLines(ls => ls.map(l => l._id === id ? { ...l, ...patch } : l));
  }

  function onProductChange(id: string, productId: string) {
    const product = products.find(p => p.id === productId);
    setLines(ls => ls.map(l => l._id === id
      ? { ...l, product_id: productId, price: product ? String((product as any).wholesale_price ?? product.price ?? '') : l.price }
      : l
    ));
  }

  const validLines = lines.filter(l => l.product_id && parseFloat(l.qty) > 0);
  const subtotal   = validLines.reduce((s, l) => {
    const p = products.find(x => x.id === l.product_id);
    const qty   = parseFloat(l.qty) || 0;
    const price = parseFloat(l.price) || 0;
    return s + qty * price;
  }, 0);

  function handlePrint() {
    if (validLines.length === 0) return;
    const items = validLines.map(l => {
      const p   = products.find(x => x.id === l.product_id)!;
      const qty = parseFloat(l.qty) || 0;
      const price = parseFloat(l.price) || 0;
      return { name: p.name, quantity: qty, unit: (p as any).unit ?? 'pièce', price, total: qty * price };
    });
    const paidAmt = parseFloat(paid) || 0;
    const html = generateResellerBonLivraison({
      id:               crypto.randomUUID(),
      date,
      reseller_name:    reseller.name,
      reseller_phone:   reseller.phone ?? null,
      reseller_address: reseller.address ?? null,
      reseller_zone:    reseller.zone ?? null,
      reseller_type:    reseller.type ?? 'gros',
      client_name:      clientName.trim() || null,
      items,
      subtotal,
      total: subtotal,
      paid:  paidAmt || undefined,
      payment_method: payment,
      notes: notes.trim() || null,
    }, business as any);
    printHtml(html);
    onClose();
  }

  return (
    <div className="fixed inset-0 z-50 bg-black/60 flex items-center justify-center p-4">
      <div className="bg-surface-card rounded-2xl shadow-xl w-full max-w-lg flex flex-col max-h-[90vh]">
        <div className="flex items-center justify-between p-5 border-b border-surface-border shrink-0">
          <div>
            <h2 className="text-content-primary font-semibold">Bon de livraison</h2>
            <p className="text-xs text-content-secondary mt-0.5">{reseller.name}</p>
          </div>
          <button onClick={onClose} className="text-content-secondary hover:text-content-primary"><X className="w-5 h-5" /></button>
        </div>

        <div className="overflow-y-auto p-5 space-y-4">
          <div className="grid grid-cols-2 gap-3">
            <div>
              <label className="label">Date</label>
              <input type="date" className="input" value={date} onChange={e => setDate(e.target.value)} />
            </div>
            <div>
              <label className="label">Mode de paiement</label>
              <select className="input" value={payment} onChange={e => setPayment(e.target.value)}>
                <option value="cash">Espèces</option>
                <option value="mobile">Mobile Money</option>
                <option value="bank">Virement</option>
                <option value="check">Chèque</option>
                <option value="partial">Mixte</option>
              </select>
            </div>
          </div>

          <div>
            <label className="label">Client final (optionnel)</label>
            <input className="input" value={clientName} onChange={e => setClientName(e.target.value)} placeholder="Nom du client livré" />
          </div>

          {/* Lignes produits */}
          <div>
            <label className="label">Produits</label>
            <div className="space-y-2">
              {lines.map((l) => (
                <div key={l._id} className="flex gap-2 items-center">
                  <select
                    className="input flex-1 text-sm"
                    value={l.product_id}
                    onChange={e => onProductChange(l._id, e.target.value)}
                  >
                    <option value="">Choisir…</option>
                    {products.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}
                  </select>
                  <input
                    type="number" min="0" className="input w-16 text-sm text-center" placeholder="Qté"
                    value={l.qty} onChange={e => updateLine(l._id, { qty: e.target.value })}
                  />
                  <input
                    type="number" min="0" className="input w-24 text-sm" placeholder="Prix unit."
                    value={l.price} onChange={e => updateLine(l._id, { price: e.target.value })}
                  />
                  <button onClick={() => setLines(ls => ls.filter(x => x._id !== l._id))}
                    className="p-1.5 text-content-muted hover:text-status-error shrink-0">
                    <X className="w-4 h-4" />
                  </button>
                </div>
              ))}
            </div>
            <button onClick={() => setLines(ls => [...ls, newBLLine()])}
              className="mt-2 text-xs text-content-brand hover:text-content-primary flex items-center gap-1">
              <Plus className="w-3.5 h-3.5" /> Ajouter un produit
            </button>
          </div>

          {subtotal > 0 && (
            <div className="grid grid-cols-2 gap-3">
              <div className="p-3 rounded-xl bg-surface-input text-center">
                <p className="text-xs text-content-secondary">Total</p>
                <p className="font-bold text-content-primary">
                  {new Intl.NumberFormat('fr-FR').format(subtotal)} {displayCurrency(business.currency ?? 'XOF')}
                </p>
              </div>
              <div>
                <label className="label">Montant payé</label>
                <input type="number" className="input" value={paid} onChange={e => setPaid(e.target.value)} placeholder="0" />
              </div>
            </div>
          )}

          <div>
            <label className="label">Notes</label>
            <textarea className="input resize-none" rows={2} value={notes} onChange={e => setNotes(e.target.value)} placeholder="Observations…" />
          </div>
        </div>

        <div className="flex gap-2 p-4 border-t border-surface-border shrink-0">
          <button onClick={onClose} className="btn-secondary flex-1">Annuler</button>
          <button
            onClick={handlePrint}
            disabled={validLines.length === 0}
            className="flex-1 flex items-center justify-center gap-2 bg-brand-500 hover:bg-brand-600 disabled:opacity-50 text-white font-bold py-2 px-4 rounded-xl transition-colors text-sm"
          >
            <Printer className="w-4 h-4" /> Imprimer le bon
          </button>
        </div>
      </div>
    </div>
  );
}

type Tab = 'revendeurs' | 'offres';
type Panel = null | { type: 'reseller'; item: Reseller | null } | { type: 'client'; reseller: Reseller; item: ResellerClient | null };

export default function RevendeursPage() {
  const { business } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const can = useCan();

  const [tab, setTab]               = useUrlTab<Tab>('revendeurs', ['revendeurs', 'offres']);
  const [search, setSearch]         = useState('');
  const [resellers, setResellers]   = useState<Reseller[]>([]);
  const [selected, setSelected]     = useState<Reseller | null>(null);
  const [clients, setClients]       = useState<ResellerClient[]>([]);
  const [businessClients, setBusinessClients] = useState<ResellerClient[]>([]);
  const [offers, setOffers]         = useState<ResellerOffer[]>([]);
  const [products, setProducts]     = useState<Product[]>([]);
  // Variantes du catalogue (Pièce / Paquet / Carton…), activables par revendeur.
  const catalogVariants = useMemo(() => catalogVariantNames(products), [products]);
  const variantLabels = useMemo(() => new Map(catalogVariants.map((v) => [v.key, v.label])), [catalogVariants]);
  const [panel, setPanel]           = useState<Panel>(null);
  const [importType, setImportType] = useState<'resellers' | 'clients' | null>(null);
  const [clientSearch, setClientSearch] = useState('');
  const [selectedClientIds, setSelectedClientIds] = useState<Set<string>>(new Set());
  const [deletingClients, setDeletingClients] = useState(false);
  const [loading, setLoading]       = useState(true);
  const [saving, setSaving]         = useState(false);
  const [showBonLivraison, setShowBonLivraison] = useState(false);

  const [zoneFilter, setZoneFilter] = useState('');
  const [typeFilter, setTypeFilter] = useState<ResellerType | ''>('');

  // Formulaires
  const [rForm, setRForm] = useState<{
    name: string; phone: string; email: string; address: string;
    zone: string; notes: string; type: ResellerType; chef_id: string; is_active: boolean;
    disabled_variants: string[]; variant_overrides: VariantOverrides;
  }>({ name: '', phone: '', email: '', address: '', zone: '', notes: '', type: 'gros', chef_id: '', is_active: true, disabled_variants: [], variant_overrides: {} });
  const [cForm, setCForm] = useState({ name: '', phone: '', address: '' });
  const [cMode, setCMode] = useState<'search' | 'new'>('search');
  const [pickedClientId, setPickedClientId] = useState<string | null>(null);
  const [clientPickSearch, setClientPickSearch] = useState('');
  const [oForm, setOForm] = useState({ product_id: '', reseller_id: '' as string | null, min_qty: '', bonus_qty: '1', label: '', is_active: true });

  useEffect(() => {
    if (!business) return;
    load();
    loadProducts();
  }, [business]);

  useEffect(() => {
    if (selected) loadClients(selected.id);
  }, [selected]);

  async function load() {
    if (!business) return;
    setLoading(true);
    try {
      const [r, o, bc] = await Promise.all([
        getResellers(business.id),
        getResellerOffers(business.id),
        getBusinessResellerClients(business.id),
      ]);
      setResellers(r);
      setOffers(o);
      setBusinessClients(bc);
      if (r.length > 0 && !selected) setSelected(r[0]);
    } catch (e) { notifError(toUserError(e)); }
    finally { setLoading(false); }
  }

  async function loadClients(resellerId: string) {
    try {
      setClients(await getResellerClients(resellerId));
    } catch (e) { notifError(toUserError(e)); }
  }

  async function loadProducts() {
    if (!business) return;
    const { data } = await supabase
      .from('products')
      .select('id, name, price, wholesale_price, unit, variants')
      .eq('business_id', business.id)
      .eq('is_active', true)
      .order('name');
    setProducts((data ?? []) as unknown as Product[]);
  }

  // -- CRUD Revendeur ---------------------------------------------------------

  function openResellerPanel(item: Reseller | null) {
    setRForm(item
      ? { name: item.name, phone: item.phone ?? '', email: item.email ?? '', address: item.address ?? '', zone: item.zone ?? '', notes: item.notes ?? '', type: item.type ?? 'gros', chef_id: item.chef_id ?? '', is_active: item.is_active, disabled_variants: item.disabled_variants ?? [], variant_overrides: item.variant_overrides ?? {} }
      : { name: '', phone: '', email: '', address: '', zone: '', notes: '', type: 'gros', chef_id: '', is_active: true, disabled_variants: [], variant_overrides: {} }
    );
    setPanel({ type: 'reseller', item });
  }

  async function saveReseller() {
    if (!business || !rForm.name.trim()) return;
    setSaving(true);
    try {
      const { disabled_variants, variant_overrides, ...rest } = rForm;
      const payload: Omit<Reseller, 'id' | 'business_id' | 'created_at'> = { ...rest, chef_id: rForm.chef_id || null };
      // N'envoyer la colonne (migration 190) que si elle porte quelque chose :
      // une fiche reste modifiable tant que la migration n'est pas passée.
      const stored = panel?.type === 'reseller' && panel.item ? panel.item.disabled_variants ?? [] : [];
      if (disabled_variants.length > 0 || stored.length > 0) payload.disabled_variants = disabled_variants;
      // Idem pour les exceptions par produit (migration 190).
      const storedOverrides = panel?.type === 'reseller' && panel.item ? panel.item.variant_overrides ?? {} : {};
      if (Object.keys(variant_overrides).length > 0 || Object.keys(storedOverrides).length > 0) {
        payload.variant_overrides = variant_overrides;
      }
      if (panel?.type === 'reseller' && panel.item) {
        const updated = await updateReseller(panel.item.id, payload);
        setResellers((prev) => prev.map((r) => r.id === updated.id ? updated : r));
        if (selected?.id === updated.id) setSelected(updated);
        success('Revendeur mis à jour');
      } else {
        const created = await createReseller(business.id, payload);
        setResellers((prev) => [...prev, created]);
        setSelected(created);
        success('Revendeur créé');
      }
      setPanel(null);
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  }

  async function removeReseller(id: string) {
    if (!(await confirmAsync('Supprimer ce revendeur et tous ses clients ?'))) return;
    try {
      await deleteReseller(id);
      setResellers((prev) => prev.filter((r) => r.id !== id));
      if (selected?.id === id) setSelected(resellers.find((r) => r.id !== id) ?? null);
      success('Revendeur supprimé');
    } catch (e) { notifError(toUserError(e)); }
  }

  // -- CRUD Client ------------------------------------------------------------

  function openClientPanel(reseller: Reseller, item: ResellerClient | null) {
    setCForm(item ? { name: item.name, phone: item.phone ?? '', address: item.address ?? '' } : { name: '', phone: '', address: '' });
    setCMode('search');
    setPickedClientId(null);
    setClientPickSearch('');
    setPanel({ type: 'client', reseller, item });
  }

  async function saveClient() {
    if (!business || panel?.type !== 'client') return;
    setSaving(true);
    try {
      if (panel.item) {
        if (!cForm.name.trim()) { setSaving(false); return; }
        const updated = await updateResellerClient(panel.item.id, cForm);
        setClients((prev) => prev.map((c) => c.id === updated.id ? { ...c, ...updated } : c));
        setBusinessClients((prev) => prev.map((c) => c.id === updated.id ? { ...c, ...updated } : c));
        success('Client mis à jour');
      } else if (cMode === 'search') {
        if (!pickedClientId) { setSaving(false); return; }
        await linkResellerClient(business.id, panel.reseller.id, pickedClientId);
        await loadClients(panel.reseller.id);
        success('Client associé au revendeur');
      } else {
        if (!cForm.name.trim()) { setSaving(false); return; }
        const created = await createResellerClient(panel.reseller.id, business.id, cForm);
        setClients((prev) => [...prev, { ...created, link_count: 1 }]);
        setBusinessClients((prev) => [...prev, created]);
        success('Client ajouté');
      }
      setPanel(null);
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  }

  // Corbeille : détache le client du revendeur courant. S'il n'était rattaché
  // qu'à lui, on propose la suppression définitive.
  async function unlinkClient(c: ResellerClient) {
    if (!selected) return;
    const orphan = (c.link_count ?? 1) <= 1;
    const msg = orphan
      ? `${c.name} n'est rattaché qu'à ${selected.name}. Le retirer et le supprimer définitivement ?`
      : `Retirer ${c.name} de ${selected.name} ? Le client reste chez ses autres revendeurs.`;
    if (!(await confirmAsync(msg))) return;
    try {
      await unlinkResellerClient(selected.id, c.id);
      if (orphan) await deleteResellerClient(c.id);
      setClients((prev) => prev.filter((x) => x.id !== c.id));
      setSelectedClientIds((prev) => { const s = new Set(prev); s.delete(c.id); return s; });
      if (orphan) setBusinessClients((prev) => prev.filter((x) => x.id !== c.id));
      success(orphan ? 'Client supprimé' : 'Client retiré du revendeur');
    } catch (e) { notifError(toUserError(e)); }
  }

  async function removeSelectedClients() {
    if (selectedClientIds.size === 0 || !selected) return;
    if (!(await confirmAsync(`Retirer ${selectedClientIds.size} client(s) de ${selected.name} ? Ceux sans autre revendeur seront supprimés.`))) return;
    setDeletingClients(true);
    try {
      const ids = [...selectedClientIds];
      const orphanIds = ids.filter((id) => (clients.find((c) => c.id === id)?.link_count ?? 1) <= 1);
      await Promise.all(ids.map((id) => unlinkResellerClient(selected.id, id)));
      if (orphanIds.length) await Promise.all(orphanIds.map((id) => deleteResellerClient(id)));
      setClients((prev) => prev.filter((c) => !selectedClientIds.has(c.id)));
      if (orphanIds.length) setBusinessClients((prev) => prev.filter((c) => !orphanIds.includes(c.id)));
      setSelectedClientIds(new Set());
      success(`${ids.length} client(s) retiré(s)`);
    } catch (e) { notifError(toUserError(e)); }
    finally { setDeletingClients(false); }
  }

  function toggleClientSelect(id: string) {
    setSelectedClientIds((prev) => {
      const s = new Set(prev);
      s.has(id) ? s.delete(id) : s.add(id);
      return s;
    });
  }

  function toggleAllClients() {
    if (selectedClientIds.size === filteredClients.length && filteredClients.length > 0) {
      setSelectedClientIds(new Set());
    } else {
      setSelectedClientIds(new Set(filteredClients.map((c) => c.id)));
    }
  }

  // -- CRUD Offre -------------------------------------------------------------

  function openOfferPanel() {
    setOForm({ product_id: '', reseller_id: null, min_qty: '', bonus_qty: '1', label: '', is_active: true });
    setPanel({ type: 'reseller', item: null }); // réutilise panel mais on est sur tab offres
  }

  async function saveOffer() {
    if (!business || !oForm.product_id || !oForm.min_qty) return;
    setSaving(true);
    try {
      const created = await createResellerOffer(business.id, {
        product_id:  oForm.product_id,
        reseller_id: oForm.reseller_id || null,
        min_qty:     parseFloat(oForm.min_qty),
        bonus_qty:   parseFloat(oForm.bonus_qty) || 1,
        label:       oForm.label || null,
        is_active:   oForm.is_active,
      });
      setOffers((prev) => [created, ...prev]);
      setPanel(null);
      success('Offre créée');
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  }

  async function toggleOffer(offer: ResellerOffer) {
    try {
      const updated = await updateResellerOffer(offer.id, { is_active: !offer.is_active });
      setOffers((prev) => prev.map((o) => o.id === updated.id ? { ...o, is_active: updated.is_active } : o));
    } catch (e) { notifError(toUserError(e)); }
  }

  async function removeOffer(id: string) {
    if (!(await confirmAsync('Supprimer cette offre ?'))) return;
    try {
      await deleteResellerOffer(id);
      setOffers((prev) => prev.filter((o) => o.id !== id));
      success('Offre supprimée');
    } catch (e) { notifError(toUserError(e)); }
  }

  const zones = [...new Set(resellers.map((r) => r.zone).filter(Boolean))] as string[];

  const filteredResellers = resellers.filter((r) => {
    const q = search.toLowerCase();
    const matchSearch = r.name.toLowerCase().includes(q) || (r.phone ?? '').includes(q);
    const matchZone   = !zoneFilter || r.zone === zoneFilter;
    const matchType   = !typeFilter || r.type === typeFilter;
    return matchSearch && matchZone && matchType;
  });

  const filteredClients = clients.filter((c) =>
    c.name.toLowerCase().includes(clientSearch.toLowerCase()) ||
    (c.phone ?? '').includes(clientSearch) ||
    (c.address ?? '').toLowerCase().includes(clientSearch.toLowerCase())
  );

  // Clients du référentiel non encore rattachés au revendeur courant
  const linkedClientIds = new Set(clients.map((c) => c.id));
  const availablePickClients = businessClients.filter((bc) =>
    !linkedClientIds.has(bc.id) && (
      bc.name.toLowerCase().includes(clientPickSearch.toLowerCase()) ||
      (bc.phone ?? '').includes(clientPickSearch)
    )
  );
  const clientSaveDisabled = saving || (
    panel?.type === 'client' && !panel.item && cMode === 'search'
      ? !pickedClientId
      : !cForm.name.trim()
  );

  const isPanelOffer = tab === 'offres' && panel?.type === 'reseller' && panel.item === null && oForm.product_id !== undefined;

  return (
    <div className="h-full flex flex-col">
      {/* -- Header -- */}
      <div className="px-6 py-4 border-b border-surface-border flex items-center justify-between gap-4">
        <div>
          <h1 className="text-xl font-bold text-content-primary">Revendeurs</h1>
          <p className="text-xs text-content-secondary">Gérez vos vendeurs terrain — commandes, versements et catalogue dédié</p>
          <p className="text-xs text-content-muted">{resellers.length} vendeur{resellers.length !== 1 ? 's' : ''}</p>
        </div>
        <div className="flex gap-2 flex-wrap">
          <button
            onClick={() => { setTab('revendeurs'); setPanel(null); }}
            className={`px-4 py-2 rounded-xl text-sm font-medium transition-colors ${tab === 'revendeurs' ? 'bg-brand-600 text-white' : 'btn-secondary'}`}
          >
            <Store className="w-4 h-4 inline mr-1.5" />Revendeurs
          </button>
          <button
            onClick={() => { setTab('offres'); setPanel(null); }}
            className={`px-4 py-2 rounded-xl text-sm font-medium transition-colors ${tab === 'offres' ? 'bg-brand-600 text-white' : 'btn-secondary'}`}
          >
            <Gift className="w-4 h-4 inline mr-1.5" />Offres volume
          </button>
          <div className="h-8 w-px bg-surface-border self-center" />
          {can('manage_revendeurs') && (
            <button
              onClick={() => setImportType('resellers')}
              className="btn-secondary px-3 py-2 text-xs flex items-center gap-1.5 whitespace-nowrap"
              title="Importer revendeurs CSV"
            >
              <Upload className="w-3.5 h-3.5" /> Importer revendeurs
            </button>
          )}
          {can('manage_reseller_clients') && (
            <button
              onClick={() => setImportType('clients')}
              className="btn-secondary px-3 py-2 text-xs flex items-center gap-1.5 whitespace-nowrap"
              title="Importer clients CSV"
            >
              <Upload className="w-3.5 h-3.5" /> Importer clients
            </button>
          )}
        </div>
      </div>

      {/* -- Tab Revendeurs -- */}
      {tab === 'revendeurs' && (
        <div className="flex flex-1 overflow-hidden">

          {/* Liste revendeurs */}
          <div className="w-64 border-r border-surface-border flex flex-col shrink-0">
            <div className="p-3 border-b border-surface-border space-y-2">
              <div className="relative">
                <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-content-muted" />
                <input
                  className="input pl-8 h-8 text-sm"
                  placeholder="Chercher…"
                  value={search}
                  onChange={(e) => setSearch(e.target.value)}
                />
              </div>
              <div className="flex gap-1.5">
                <select
                  className="input h-7 text-xs flex-1 py-0"
                  value={typeFilter}
                  onChange={(e) => setTypeFilter(e.target.value as ResellerType | '')}
                >
                  <option value="">Tous types</option>
                  {(Object.keys(TYPE_LABELS) as ResellerType[]).map((t) => (
                    <option key={t} value={t}>{TYPE_LABELS[t]}</option>
                  ))}
                </select>
                {zones.length > 0 && (
                  <select
                    className="input h-7 text-xs flex-1 py-0"
                    value={zoneFilter}
                    onChange={(e) => setZoneFilter(e.target.value)}
                  >
                    <option value="">Toutes zones</option>
                    {zones.map((z) => <option key={z} value={z}>{z}</option>)}
                  </select>
                )}
              </div>
              {can('manage_revendeurs') && (
                <button onClick={() => openResellerPanel(null)} className="btn-primary w-full h-8 text-sm flex items-center justify-center gap-1">
                  <Plus className="w-3.5 h-3.5 shrink-0" /> Nouveau revendeur
                </button>
              )}
            </div>

            <div className="flex-1 overflow-y-auto">
              {loading && <p className="text-center text-content-muted text-sm py-8">Chargement…</p>}
              {filteredResellers.map((r) => (
                <button
                  key={r.id}
                  onClick={() => setSelected(r)}
                  className={`w-full text-left px-3 py-3 border-b border-surface-border transition-colors flex items-center gap-2
                    ${selected?.id === r.id ? 'bg-badge-brand' : 'hover:bg-surface-hover'}`}
                >
                  <div className={`w-8 h-8 rounded-lg flex items-center justify-center shrink-0 text-sm font-bold
                    ${selected?.id === r.id ? 'bg-brand-600 text-white' : 'bg-surface-input text-content-brand'}`}>
                    {r.name.charAt(0).toUpperCase()}
                  </div>
                  <div className="min-w-0 flex-1">
                    <p className="text-sm font-medium text-content-primary truncate">{r.name}</p>
                    <div className="flex items-center gap-1 mt-0.5 flex-wrap">
                      <span className={`text-[9px] font-bold px-1.5 py-0.5 rounded border ${TYPE_COLORS[r.type ?? 'gros']}`}>
                        {TYPE_LABELS[r.type ?? 'gros']}
                      </span>
                      {r.zone && <span className="text-[9px] text-content-muted">{r.zone}</span>}
                      {r.chef_id && <Crown className="w-2.5 h-2.5 text-yellow-500" />}
                    </div>
                  </div>
                  {!r.is_active && <span className="text-xs text-status-warning shrink-0">Inactif</span>}
                  <ChevronRight className="w-3.5 h-3.5 text-content-muted shrink-0" />
                </button>
              ))}
              {!loading && filteredResellers.length === 0 && (
                <p className="text-center text-content-muted text-sm py-8">Aucun revendeur</p>
              )}
            </div>
          </div>

          {/* Détail revendeur sélectionné */}
          <div className="flex-1 overflow-y-auto p-6">
            {!selected ? (
              <div className="flex flex-col items-center justify-center h-full text-content-muted gap-3 text-center">
                <Store className="w-12 h-12 opacity-20" />
                {resellers.length === 0 ? (
                  <>
                    <p className="text-content-primary font-medium">Aucun revendeur enregistré</p>
                    <p className="text-sm max-w-xs">Créez votre premier revendeur pour commencer à gérer ses clients.</p>
                    <button onClick={() => openResellerPanel(null)} className="btn-primary flex items-center gap-2 mt-2">
                      <Plus className="w-4 h-4" /> Nouveau revendeur
                    </button>
                  </>
                ) : (
                  <p>Sélectionnez un revendeur</p>
                )}
              </div>
            ) : (
              <div className="max-w-2xl space-y-6">
                {/* Info revendeur */}
                <div className="card p-5 flex items-start justify-between gap-4">
                  <div className="space-y-1">
                    <div className="flex items-center gap-2 flex-wrap">
                      <h2 className="text-lg font-bold text-content-primary">{selected.name}</h2>
                      <span className={`text-[10px] font-bold px-2 py-0.5 rounded-full border ${TYPE_COLORS[selected.type ?? 'gros']}`}>
                        {TYPE_LABELS[selected.type ?? 'gros']}
                      </span>
                    </div>
                    {selected.phone && <p className="text-sm text-content-secondary flex items-center gap-1"><Phone className="w-3.5 h-3.5" />{selected.phone}</p>}
                    {selected.zone && <p className="text-sm text-content-secondary flex items-center gap-1"><MapPin className="w-3.5 h-3.5" />Zone : {selected.zone}</p>}
                    {selected.address && <p className="text-sm text-content-secondary flex items-center gap-1"><MapPin className="w-3.5 h-3.5" />{selected.address}</p>}
                    {selected.chef_id && (
                      <p className="text-sm text-yellow-500 flex items-center gap-1">
                        <Crown className="w-3.5 h-3.5" />Chef : {resellers.find((r) => r.id === selected.chef_id)?.name ?? '—'}
                      </p>
                    )}
                    {(selected.disabled_variants?.length ?? 0) > 0 && (
                      <div className="flex items-center gap-1.5 flex-wrap pt-1">
                        <span className="text-xs text-content-muted">Variantes non proposées :</span>
                        {selected.disabled_variants!.map((k) => (
                          <span key={k} className="text-[10px] font-semibold px-2 py-0.5 rounded-full bg-badge-warning text-status-warning">
                            {variantLabels.get(k) ?? k}
                          </span>
                        ))}
                      </div>
                    )}
                    {Object.keys(selected.variant_overrides ?? {}).length > 0 && (
                      <p className="text-xs text-content-muted pt-1">
                        Exceptions sur {Object.keys(selected.variant_overrides!).length} produit
                        {Object.keys(selected.variant_overrides!).length > 1 ? 's' : ''}
                      </p>
                    )}
                    {selected.notes && <p className="text-sm text-content-muted italic mt-1">{selected.notes}</p>}
                  </div>
                  <div className="flex gap-2 shrink-0">
                    <button onClick={() => setShowBonLivraison(true)} className="btn-secondary p-2" title="Bon de livraison">
                      <Printer className="w-4 h-4" />
                    </button>
                    <button onClick={() => openResellerPanel(selected)} className="btn-secondary p-2">
                      <Pencil className="w-4 h-4" />
                    </button>
                    <button onClick={() => removeReseller(selected.id)} className="p-2 rounded-xl text-status-error hover:bg-badge-error transition-colors">
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                </div>

                {/* Clients du revendeur */}
                <div>
                  <div className="flex items-center justify-between mb-3">
                    <h3 className="text-sm font-semibold text-content-primary flex items-center gap-2">
                      <Users className="w-4 h-4 text-content-brand" />
                      Clients ({clients.length})
                    </h3>
                    <div className="flex items-center gap-2">
                      {selectedClientIds.size > 0 && (
                        <button
                          onClick={removeSelectedClients}
                          disabled={deletingClients}
                          className="h-8 text-xs px-3 flex items-center gap-1 rounded-lg bg-badge-error text-status-error hover:bg-badge-error transition-colors disabled:opacity-50"
                        >
                          {deletingClients
                            ? <Loader2 className="w-3.5 h-3.5 animate-spin" />
                            : <Trash2 className="w-3.5 h-3.5" />}
                          Supprimer ({selectedClientIds.size})
                        </button>
                      )}
                      <button onClick={() => openClientPanel(selected, null)} className="btn-secondary h-8 text-xs px-3 flex items-center gap-1">
                        <Plus className="w-3.5 h-3.5 shrink-0" /> Ajouter
                      </button>
                    </div>
                  </div>

                  {clients.length > 0 && (
                    <div className="flex items-center gap-2 mb-3">
                      <div className="relative flex-1">
                        <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-content-muted" />
                        <input
                          className="input pl-8 h-8 text-sm w-full"
                          placeholder="Rechercher un client…"
                          value={clientSearch}
                          onChange={(e) => setClientSearch(e.target.value)}
                        />
                      </div>
                      <button
                        onClick={toggleAllClients}
                        className="h-8 text-xs px-3 btn-secondary shrink-0"
                        title={selectedClientIds.size === filteredClients.length && filteredClients.length > 0 ? 'Tout désélectionner' : 'Tout sélectionner'}
                      >
                        {selectedClientIds.size === filteredClients.length && filteredClients.length > 0 ? 'Désélect.' : 'Tout'}
                      </button>
                    </div>
                  )}

                  {clients.length === 0 && (
                    <p className="text-sm text-content-muted text-center py-6 card">Aucun client enregistré</p>
                  )}
                  {clients.length > 0 && filteredClients.length === 0 && (
                    <p className="text-sm text-content-muted text-center py-6 card">Aucun résultat</p>
                  )}

                  <div className="space-y-2">
                    {filteredClients.map((c) => {
                      const isChecked = selectedClientIds.has(c.id);
                      return (
                      <div
                        key={c.id}
                        onClick={() => toggleClientSelect(c.id)}
                        className={`card p-3 flex items-center gap-3 cursor-pointer transition-colors ${isChecked ? 'border border-brand-600 bg-badge-brand' : 'hover:bg-surface-hover'}`}
                      >
                        <div className={`w-5 h-5 rounded border-2 flex items-center justify-center shrink-0 transition-colors ${isChecked ? 'bg-brand-600 border-brand-600' : 'border-surface-border'}`}>
                          {isChecked && <Check className="w-3 h-3 text-white" />}
                        </div>
                        <div className="w-8 h-8 rounded-full bg-surface-input flex items-center justify-center shrink-0 text-xs font-bold text-content-primary">
                          {c.name.charAt(0).toUpperCase()}
                        </div>
                        <div className="flex-1 min-w-0">
                          <div className="flex items-center gap-1.5 min-w-0">
                            <p className="text-sm font-medium text-content-primary truncate">{c.name}</p>
                            {(c.link_count ?? 1) > 1 && (
                              <span className="text-[9px] font-bold px-1.5 py-0.5 rounded-full bg-surface-input text-content-muted border border-surface-border shrink-0">
                                {c.link_count} revendeurs
                              </span>
                            )}
                          </div>
                          {c.phone && <p className="text-xs text-content-muted">{c.phone}</p>}
                          {c.address && <p className="text-xs text-content-muted truncate">{c.address}</p>}
                        </div>
                        <div className="flex gap-1 shrink-0" onClick={(e) => e.stopPropagation()}>
                          <button onClick={() => openClientPanel(selected, c)} className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover">
                            <Pencil className="w-3.5 h-3.5" />
                          </button>
                          <button onClick={() => unlinkClient(c)} title="Retirer de ce revendeur" className="p-1.5 rounded-lg text-content-secondary hover:text-status-error hover:bg-badge-error">
                            <Trash2 className="w-3.5 h-3.5" />
                          </button>
                        </div>
                      </div>
                      );
                    })}
                  </div>
                </div>
              </div>
            )}
          </div>
        </div>
      )}

      {/* -- Tab Offres volume -- */}
      {tab === 'offres' && (
        <div className="flex-1 overflow-y-auto p-6">
          <div className="max-w-2xl space-y-4">
            <div className="flex items-center justify-between">
              <p className="text-sm text-content-secondary">
                Offres automatiques déclenchées selon la quantité achetée
              </p>
              <button
                onClick={() => { setOForm({ product_id: '', reseller_id: null, min_qty: '', bonus_qty: '1', label: '', is_active: true }); setPanel({ type: 'reseller', item: null }); }}
                className="btn-primary h-9 text-sm flex items-center gap-1.5"
              >
                <Plus className="w-4 h-4 shrink-0" /> Nouvelle offre
              </button>
            </div>

            {offers.length === 0 && (
              <div className="text-center py-12 text-content-muted card">
                <Gift className="w-10 h-10 mx-auto mb-3 opacity-20" />
                <p>Aucune offre volume configurée</p>
                <p className="text-xs mt-1">Ex : pour 100 cartons achetés → 1 offert</p>
              </div>
            )}

            {offers.map((o) => (
              <div key={o.id} className={`card p-4 flex items-center gap-4 ${!o.is_active ? 'opacity-50' : ''}`}>
                <div className="w-10 h-10 rounded-xl bg-badge-warning border border-status-warning flex items-center justify-center shrink-0">
                  <Gift className="w-5 h-5 text-status-warning" />
                </div>
                <div className="flex-1 min-w-0">
                  <p className="text-sm font-semibold text-content-primary">
                    {o.product_name ?? 'Produit'} — {o.min_qty} → {o.bonus_qty} offert{o.bonus_qty > 1 ? 's' : ''}
                  </p>
                  <p className="text-xs text-content-muted">
                    {o.reseller_id ? (resellers.find((r) => r.id === o.reseller_id)?.name ?? 'Revendeur spécifique') : 'Tous les revendeurs'}
                    {o.label ? ` · ${o.label}` : ''}
                  </p>
                </div>
                <div className="flex items-center gap-2 shrink-0">
                  <button
                    onClick={() => toggleOffer(o)}
                    className={`w-8 h-5 rounded-full transition-colors ${o.is_active ? 'bg-brand-600' : 'bg-surface-input'}`}
                  >
                    <span className={`block w-3.5 h-3.5 bg-white rounded-full shadow transition-transform mx-auto ${o.is_active ? 'translate-x-1.5' : '-translate-x-1.5'}`} />
                  </button>
                  <button onClick={() => removeOffer(o.id)} className="p-1.5 rounded-lg text-content-secondary hover:text-status-error hover:bg-badge-error">
                    <Trash2 className="w-4 h-4" />
                  </button>
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* -- Panneau : Revendeur -- */}
      <SideDrawer
        isOpen={!!panel && panel.type === 'reseller' && tab === 'revendeurs'}
        onClose={() => setPanel(null)}
        title={panel?.item ? 'Modifier revendeur' : 'Nouveau revendeur'}
        maxWidth="max-w-sm"
        footer={
          <button onClick={saveReseller} disabled={saving || !rForm.name.trim()} className="btn-primary w-full h-10">
            {saving ? 'Enregistrement…' : <><Check className="w-4 h-4 mr-2 inline" /> Enregistrer</>}
          </button>
        }
      >
        <div className="space-y-4">
          <div>
            <label className="label">Nom <span className="text-status-error">*</span></label>
            <input className="input" value={rForm.name} onChange={(e) => setRForm((f) => ({ ...f, name: e.target.value }))} placeholder="Ex : Modou Fall" />
          </div>

          {/* Type de vendeur */}
          <div>
            <label className="label">Type de vendeur <span className="text-status-error">*</span></label>
            <div className="grid grid-cols-3 gap-2">
              {(Object.entries(TYPE_LABELS) as [ResellerType, string][]).map(([key, label]) => (
                <button
                  key={key}
                  type="button"
                  onClick={() => setRForm((f) => ({ ...f, type: key }))}
                  className={`py-2 px-3 rounded-xl border text-xs font-semibold transition-colors ${
                    rForm.type === key
                      ? `${TYPE_COLORS[key]} border-current`
                      : 'border-surface-border text-content-muted hover:border-surface-hover'
                  }`}
                >
                  {label}
                </button>
              ))}
            </div>
          </div>

          {catalogVariants.length > 0 && (
            <div>
              <label className="label">Variantes proposées</label>
              <p className="text-xs text-content-muted mb-2">
                Une variante désactivée n'est plus proposée à ce revendeur, sur tous les produits.
              </p>
              <div className="space-y-2">
                {catalogVariants.map((v) => {
                  const on = !rForm.disabled_variants.includes(v.key);
                  return (
                    <button
                      key={v.key}
                      type="button"
                      role="switch"
                      aria-checked={on}
                      onClick={() => setRForm((f) => ({
                        ...f,
                        disabled_variants: on
                          ? [...f.disabled_variants, v.key]
                          : f.disabled_variants.filter((k) => k !== v.key),
                      }))}
                      className="w-full min-h-[44px] flex items-center justify-between gap-3 px-3 rounded-xl border border-surface-border hover:bg-surface-hover transition-colors"
                    >
                      <span className="text-sm text-content-primary text-left">
                        {v.label}
                        <span className="ml-2 text-xs text-content-muted">
                          {v.count} produit{v.count > 1 ? 's' : ''}
                        </span>
                      </span>
                      <span className={`w-10 h-6 rounded-full transition-colors shrink-0 ${on ? 'bg-brand-600' : 'bg-surface-input'}`}>
                        <span className={`block w-4 h-4 bg-surface-card ring-1 ring-surface-border rounded-full shadow mt-1 transition-transform ${on ? 'translate-x-5' : 'translate-x-1'}`} />
                      </span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          <VariantExceptions
            products={products}
            disabledVariants={rForm.disabled_variants}
            overrides={rForm.variant_overrides}
            onChange={(variant_overrides) => setRForm((f) => ({ ...f, variant_overrides }))}
          />

          <div>
            <label className="label">Zone</label>
            <input className="input" value={rForm.zone} onChange={(e) => setRForm((f) => ({ ...f, zone: e.target.value }))} placeholder="Ex : Médina, Sandaga, Pikine…" list="zone-list" />
            <datalist id="zone-list">
              {zones.map((z) => <option key={z} value={z} />)}
            </datalist>
          </div>

          <div>
            <label className="label">Chef / Superviseur</label>
            <select className="input" value={rForm.chef_id} onChange={(e) => setRForm((f) => ({ ...f, chef_id: e.target.value }))}>
              <option value="">— Aucun chef assigné —</option>
              {resellers
                .filter((r) => !panel || panel.type !== 'reseller' || !panel.item || r.id !== panel.item.id)
                .map((r) => (
                  <option key={r.id} value={r.id}>{r.name} ({TYPE_LABELS[r.type ?? 'gros']})</option>
                ))}
            </select>
          </div>

          <div>
            <label className="label">Téléphone</label>
            <input className="input" value={rForm.phone} onChange={(e) => setRForm((f) => ({ ...f, phone: e.target.value }))} placeholder="+221 77 000 00 00" />
          </div>
          <div>
            <label className="label">Email</label>
            <input className="input" type="email" value={rForm.email} onChange={(e) => setRForm((f) => ({ ...f, email: e.target.value }))} />
          </div>
          <div>
            <label className="label">Adresse</label>
            <input className="input" value={rForm.address} onChange={(e) => setRForm((f) => ({ ...f, address: e.target.value }))} placeholder="Ex : Marché Sandaga, stand 12" />
          </div>
          <div>
            <label className="label">Notes</label>
            <textarea className="input min-h-[80px] resize-none" value={rForm.notes} onChange={(e) => setRForm((f) => ({ ...f, notes: e.target.value }))} />
          </div>
          <label className="flex items-center gap-3 cursor-pointer">
            <div
              onClick={() => setRForm((f) => ({ ...f, is_active: !f.is_active }))}
              className={`w-10 h-6 rounded-full transition-colors ${rForm.is_active ? 'bg-brand-600' : 'bg-surface-input'}`}
            >
              <span className={`block w-4 h-4 bg-white rounded-full shadow mt-1 transition-transform ${rForm.is_active ? 'translate-x-5' : 'translate-x-1'}`} />
            </div>
            <span className="text-sm text-content-primary">Actif</span>
          </label>
        </div>
      </SideDrawer>

      {/* -- Panneau : Client revendeur -- */}
      <SideDrawer
        isOpen={!!panel && panel.type === 'client'}
        onClose={() => setPanel(null)}
        title={panel?.item ? 'Modifier client' : 'Ajouter un client'}
        maxWidth="max-w-sm"
        footer={
          <button onClick={saveClient} disabled={clientSaveDisabled} className="btn-primary w-full h-10">
            {saving
              ? 'Enregistrement…'
              : <><Check className="w-4 h-4 mr-2 inline" /> {panel?.type === 'client' && !panel.item && cMode === 'search' ? 'Associer' : 'Enregistrer'}</>}
          </button>
        }
      >
        <div className="space-y-4">
          {panel?.type === 'client' && (
            <p className="text-xs text-content-muted">
              {panel.item
                ? <>Client de <strong className="text-content-primary">{panel.reseller.name}</strong></>
                : <>Ajouter un client à <strong className="text-content-primary">{panel.reseller.name}</strong></>}
            </p>
          )}

          {panel?.type === 'client' && !panel.item && (
            <div className="flex gap-1 bg-surface-input rounded-xl p-1">
              <button
                type="button"
                onClick={() => setCMode('search')}
                className={`flex-1 h-8 rounded-lg text-xs font-medium transition-colors ${cMode === 'search' ? 'bg-brand-600 text-white' : 'text-content-secondary hover:text-content-primary'}`}
              >
                Client existant
              </button>
              <button
                type="button"
                onClick={() => setCMode('new')}
                className={`flex-1 h-8 rounded-lg text-xs font-medium transition-colors ${cMode === 'new' ? 'bg-brand-600 text-white' : 'text-content-secondary hover:text-content-primary'}`}
              >
                Nouveau client
              </button>
            </div>
          )}

          {panel?.type === 'client' && !panel.item && cMode === 'search' ? (
            <div className="space-y-2">
              <div className="relative">
                <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-content-muted" />
                <input
                  className="input pl-8"
                  placeholder="Rechercher un client…"
                  value={clientPickSearch}
                  onChange={(e) => setClientPickSearch(e.target.value)}
                  autoFocus
                />
              </div>
              <div className="max-h-72 overflow-y-auto space-y-1">
                {availablePickClients.length === 0 ? (
                  <p className="text-xs text-content-muted text-center py-6">
                    {businessClients.length === 0
                      ? 'Aucun client dans la base — créez-en un nouveau.'
                      : 'Aucun client disponible (tous déjà associés à ce revendeur).'}
                  </p>
                ) : availablePickClients.map((c) => {
                  const active = pickedClientId === c.id;
                  return (
                    <button
                      key={c.id}
                      type="button"
                      onClick={() => setPickedClientId(active ? null : c.id)}
                      className={`w-full flex items-center gap-2.5 p-2.5 rounded-lg border text-left transition-colors ${active ? 'border-brand-600 bg-badge-brand' : 'border-surface-border hover:bg-surface-hover'}`}
                    >
                      <div className={`w-5 h-5 rounded-full border-2 flex items-center justify-center shrink-0 transition-colors ${active ? 'bg-brand-600 border-brand-600' : 'border-surface-border'}`}>
                        {active && <Check className="w-3 h-3 text-white" />}
                      </div>
                      <div className="min-w-0 flex-1">
                        <p className="text-sm text-content-primary truncate">{c.name}</p>
                        {c.phone && <p className="text-xs text-content-muted truncate">{c.phone}</p>}
                      </div>
                    </button>
                  );
                })}
              </div>
              <button type="button" onClick={() => setCMode('new')} className="text-xs text-content-brand hover:underline">
                + Le client n'existe pas encore — le créer
              </button>
            </div>
          ) : (
            <>
              <div>
                <label className="label">Nom <span className="text-status-error">*</span></label>
                <input className="input" value={cForm.name} onChange={(e) => setCForm((f) => ({ ...f, name: e.target.value }))} placeholder="Ex : Fatou Diop" autoFocus />
              </div>
              <div>
                <label className="label">Téléphone</label>
                <input className="input" value={cForm.phone} onChange={(e) => setCForm((f) => ({ ...f, phone: e.target.value }))} />
              </div>
              <div>
                <label className="label">Adresse</label>
                <input className="input" value={cForm.address} onChange={(e) => setCForm((f) => ({ ...f, address: e.target.value }))} />
              </div>
            </>
          )}
        </div>
      </SideDrawer>

      {/* -- Modal Bon de livraison -- */}
      {showBonLivraison && selected && (
        <BonLivraisonModal
          reseller={selected}
          products={products}
          business={business as any}
          onClose={() => setShowBonLivraison(false)}
        />
      )}

      {/* -- Modal Import CSV -- */}
      {importType && (
        <ImportModal
          businessId={business?.id ?? ''}
          resellers={resellers}
          type={importType}
          onClose={() => setImportType(null)}
          onDone={() => { load(); if (importType === 'clients' && selected) loadClients(selected.id); }}
        />
      )}

      {/* -- Panneau : Offre volume -- */}
      <SideDrawer
        isOpen={!!panel && panel.type === 'reseller' && panel.item === null && tab === 'offres'}
        onClose={() => setPanel(null)}
        title="Nouvelle offre volume"
        maxWidth="max-w-sm"
        footer={
          <button onClick={saveOffer} disabled={saving || !oForm.product_id || !oForm.min_qty} className="btn-primary w-full h-10">
            {saving ? 'Enregistrement…' : <><Check className="w-4 h-4 mr-2 inline" /> Créer l'offre</>}
          </button>
        }
      >
        <div className="space-y-4">
          <div>
            <label className="label">Produit <span className="text-status-error">*</span></label>
            <select className="input" value={oForm.product_id} onChange={(e) => setOForm((f) => ({ ...f, product_id: e.target.value }))}>
              <option value="">Choisir un produit…</option>
              {products.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </div>
          <div>
            <label className="label">Revendeur concerné</label>
            <select className="input" value={oForm.reseller_id ?? ''} onChange={(e) => setOForm((f) => ({ ...f, reseller_id: e.target.value || null }))}>
              <option value="">Tous les revendeurs</option>
              {resellers.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
            </select>
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div>
              <label className="label">Seuil (qté min) <span className="text-status-error">*</span></label>
              <input className="input" type="number" value={oForm.min_qty} onChange={(e) => setOForm((f) => ({ ...f, min_qty: e.target.value }))} placeholder="100" />
            </div>
            <div>
              <label className="label">Qté offerte</label>
              <input className="input" type="number" value={oForm.bonus_qty} onChange={(e) => setOForm((f) => ({ ...f, bonus_qty: e.target.value }))} placeholder="1" />
            </div>
          </div>
          <div>
            <label className="label">Libellé (optionnel)</label>
            <input className="input" value={oForm.label} onChange={(e) => setOForm((f) => ({ ...f, label: e.target.value }))} placeholder="Ex : 1 carton offert pour 100 achetés" />
          </div>
          {oForm.product_id && oForm.min_qty && (
            <div className="p-3 rounded-xl bg-badge-warning border border-status-warning text-sm text-status-warning">
              <Gift className="w-4 h-4 inline mr-1.5" />
              Pour {oForm.min_qty} {products.find((p) => p.id === oForm.product_id)?.name ?? '…'} achetés → <strong>{oForm.bonus_qty} offert{Number(oForm.bonus_qty) > 1 ? 's' : ''}</strong>
            </div>
          )}
        </div>
      </SideDrawer>
    </div>
  );
}
