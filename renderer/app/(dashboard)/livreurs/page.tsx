'use client';
import { confirmAsync } from '@/components/shared/ConfirmDialog';
import { toUserError } from '@/lib/user-error';

import { useState, useEffect } from 'react';
import { Banknote, Plus, Phone, Pencil, Trash2, UserCheck, Check, Smartphone } from 'lucide-react';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { useCan } from '@/hooks/usePermission';
import { normalizePhone } from '@services/supabase/clients';
import {
  getAllLivreurs, getLivreurCodes, createLivreur, updateLivreur, deleteLivreur, linkLivreurAccount, livreurWithPhone,
  type Livreur, type LivreurForm,
} from '@services/supabase/livreurs';
import { getLivreursCashBalances, type LivreurCashBalance } from '@services/supabase/livreur-cash';
import { LivreurCashDrawer } from '@/components/livreurs/LivreurCashDrawer';
import { LivreurLinkByCode } from '@/components/livreurs/LivreurLinkByCode';
import { formatCurrency } from '@/lib/utils';
import { getTeamMembers } from '@services/supabase/users';
import type { User } from '@pos-types';

const EMPTY_FORM: LivreurForm = { name: '', phone: '', is_active: true, notes: '' };

export default function LivreursPage() {
  const { business, user } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const can = useCan();

  const [livreurs, setLivreurs] = useState<Livreur[]>([]);
  const [loading, setLoading]   = useState(true);
  const [saving, setSaving]     = useState(false);

  const [panel, setPanel] = useState<{ item: Livreur | null } | null>(null);
  const [form, setForm]   = useState<LivreurForm>(EMPTY_FORM);
  // Comptes de l'équipe au rôle Livreur (migration 204) — rattachables à une fiche
  const [accounts, setAccounts] = useState<User[]>([]);
  const [accountId, setAccountId] = useState('');
  // Espèces à remettre, par fiche (migration 219 ; absente : rien n'est affiché). Négatif : à lui payer
  const [cash, setCash] = useState<Record<string, LivreurCashBalance>>({});
  const [cashOf, setCashOf] = useState<string | null>(null);
  // Code livreur ELM des fiches reliées à un compte (migration 230), par id de fiche
  const [codes, setCodes] = useState<Record<string, string>>({});

  useEffect(() => {
    if (!business) return;
    load();
  }, [business]);

  async function load() {
    if (!business) return;
    setLoading(true);
    try {
      const rows = await getAllLivreurs(business.id);
      setLivreurs(rows);
      getLivreurCodes(rows).then(setCodes).catch(() => {});
      loadCash();
      getTeamMembers(business.id)
        .then((members) => setAccounts(members.filter((m) => m.role === 'livreur')))
        .catch(() => {});
    } catch (e) { notifError(toUserError(e)); }
    finally { setLoading(false); }
  }

  function loadCash() {
    if (business) getLivreursCashBalances(business.id).then(setCash).catch(() => {});
  }

  function openPanel(item: Livreur | null) {
    setForm(item
      ? { name: item.name, phone: item.phone, is_active: item.is_active, notes: item.notes ?? '', keeps_delivery_fee: item.keeps_delivery_fee }
      : EMPTY_FORM
    );
    setAccountId(item?.user_id ?? '');
    setPanel({ item });
  }

  // Un numéro = un livreur (migration 235) : prévenu dès la saisie. Un ancien doublon
  // reste modifiable tant que son numéro ne change pas.
  const phoneChanged = !!panel && normalizePhone(form.phone) !== normalizePhone(panel.item?.phone);
  const phoneOwner = phoneChanged ? livreurWithPhone(livreurs, form.phone, panel?.item?.id) : null;

  async function save() {
    if (!business || !form.name.trim() || !form.phone.trim()) return;
    setSaving(true);
    try {
      if (panel?.item) {
        await updateLivreur(panel.item.id, form);
        if ((panel.item.user_id ?? '') !== accountId) {
          // Rattache la fiche au compte (l'autre fiche de ce compte est désactivée)
          await linkLivreurAccount(panel.item.id, accountId || null);
        }
        await load();
        success('Livreur mis à jour');
      } else {
        const created = await createLivreur(business.id, form);
        setLivreurs((prev) => [...prev, created].sort((a, b) => a.name.localeCompare(b.name)));
        success('Livreur ajouté');
      }
      setPanel(null);
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  }

  async function remove(id: string) {
    const balance = cash[id]?.balance ?? 0;
    if (balance !== 0) {
      notifError(balance > 0
        ? 'Ce livreur a encore de l\'argent à vous remettre : réglez son compte avant de le supprimer.'
        : 'Vous devez encore de l\'argent à ce livreur : payez-le avant de le supprimer.');
      return;
    }
    if (!(await confirmAsync('Supprimer ce livreur ?'))) return;
    try {
      await deleteLivreur(id);
      setLivreurs((prev) => prev.filter((l) => l.id !== id));
      success('Livreur supprimé');
    } catch (e) { notifError(toUserError(e)); }
  }

  const total  = livreurs.length;
  const actifs = livreurs.filter((l) => l.is_active).length;

  return (
    <div className="h-full flex flex-col">

      {/* -- Header -- */}
      <div className="px-6 py-4 border-b border-surface-border flex items-center justify-between gap-4 flex-wrap">
        <div>
          <h1 className="text-xl font-bold text-content-primary">Livreurs</h1>
          <p className="text-xs text-content-secondary">Équipe de livraison — assignez des commandes et suivez les performances</p>
          <p className="text-xs text-content-muted">
            {total} livreur{total !== 1 ? 's' : ''} · {actifs} actif{actifs !== 1 ? 's' : ''}
          </p>
        </div>
        {can('manage_livreurs') && (
          <button
            onClick={() => openPanel(null)}
            className="btn-primary h-9 text-sm flex items-center gap-1.5"
          >
            <Plus className="w-4 h-4 shrink-0" /> Ajouter
          </button>
        )}
      </div>

      {/* -- Corps -- */}
      <div className="flex-1 overflow-y-auto p-6">
        {business && ['owner', 'admin', 'manager'].includes(user?.role ?? '') && (
          <LivreurLinkByCode businessId={business.id} />
        )}

        {loading && (
          <p className="text-center text-content-muted py-12">Chargement…</p>
        )}

        {!loading && livreurs.length === 0 && (
          <div className="flex flex-col items-center justify-center h-full text-center gap-5">
            <div className="w-16 h-16 rounded-2xl bg-surface-input flex items-center justify-center">
              <UserCheck className="w-8 h-8 text-content-muted" />
            </div>
            <div>
              <p className="text-lg font-semibold text-content-primary">Aucun livreur enregistré</p>
              <p className="text-sm text-content-secondary mt-1 max-w-sm">
                Ajoutez vos livreurs pour pouvoir les assigner aux commandes de livraison.
              </p>
            </div>
            <button onClick={() => openPanel(null)} className="btn-primary flex items-center gap-2">
              <Plus className="w-4 h-4" /> Ajouter un livreur
            </button>
          </div>
        )}

        {!loading && livreurs.length > 0 && (
          <div className="max-w-3xl grid grid-cols-1 sm:grid-cols-2 gap-3">
            {livreurs.map((l) => (
              <div key={l.id} className="card p-4 flex items-start gap-3">
                <div className="w-10 h-10 rounded-xl bg-surface-input flex items-center justify-center shrink-0 text-sm font-bold text-content-brand">
                  {l.name.charAt(0).toUpperCase()}
                </div>
                <div className="flex-1 min-w-0 space-y-1">
                  <div className="flex items-center gap-2">
                    <p className="text-sm font-semibold text-content-primary truncate">{l.name}</p>
                    <span className={`shrink-0 px-1.5 py-0.5 rounded-full text-[10px] font-medium border ${
                      l.is_active
                        ? 'text-status-success bg-badge-success border-status-success'
                        : 'text-content-secondary bg-surface-card/40 border-surface-border'
                    }`}>
                      {l.is_active ? 'Actif' : 'Inactif'}
                    </span>
                  </div>
                  {l.phone ? (
                    <a
                      href={`tel:${l.phone}`}
                      className="text-xs text-content-secondary flex items-center gap-1 hover:text-content-brand transition-colors"
                    >
                      <Phone className="w-3 h-3 shrink-0" /> {l.phone}
                    </a>
                  ) : (
                    <p className="text-xs text-status-warning">Téléphone à compléter</p>
                  )}
                  {l.keeps_delivery_fee && (
                    <p className="text-xs text-content-secondary">Garde les frais de livraison</p>
                  )}
                  {l.user_id && (
                    <p className="text-xs text-content-brand flex items-center gap-1">
                      <Smartphone className="w-3 h-3 shrink-0" />
                      Compte : {accounts.find((a) => a.id === l.user_id)?.full_name ?? 'livreur'} — voit ses livraisons
                    </p>
                  )}
                  {codes[l.id] && (
                    <p className="text-xs text-content-secondary">
                      Code livreur ELM : <span className="font-mono font-semibold text-content-primary select-all">{codes[l.id]}</span>
                    </p>
                  )}
                  {cash[l.id] && (
                    <button onClick={() => setCashOf(l.id)}
                      className="min-h-[44px] w-full flex items-center gap-2 text-sm text-left text-content-brand hover:underline">
                      <Banknote className="w-4 h-4 shrink-0" />
                      <span>
                        {cash[l.id].balance > 0
                          ? <span className="font-semibold">{formatCurrency(cash[l.id].balance, business?.currency ?? 'XOF')} à recevoir</span>
                          : cash[l.id].balance < 0
                            ? <span className="font-semibold">{formatCurrency(-cash[l.id].balance, business?.currency ?? 'XOF')} à lui payer</span>
                            : 'Rien à recevoir : voir le détail'}
                        {cash[l.id].declared > 0 && (
                          <span className="block text-xs text-content-muted">
                            {formatCurrency(cash[l.id].declared, business?.currency ?? 'XOF')} déclarés hors espèces sur 7 jours, à vérifier
                          </span>
                        )}
                      </span>
                    </button>
                  )}
                  {l.notes && (
                    <p className="text-xs text-content-muted truncate">{l.notes}</p>
                  )}
                </div>
                <div className="flex gap-1 shrink-0">
                  <button
                    onClick={() => openPanel(l)}
                    className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover"
                  >
                    <Pencil className="w-3.5 h-3.5" />
                  </button>
                  <button
                    onClick={() => remove(l.id)}
                    className="p-1.5 rounded-lg text-content-secondary hover:text-status-error hover:bg-badge-error"
                  >
                    <Trash2 className="w-3.5 h-3.5" />
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>

      {cashOf && business && (
        <LivreurCashDrawer key={cashOf} businessId={business.id} currency={business.currency ?? 'XOF'} livreurId={cashOf}
          canCorrect={['owner', 'admin', 'manager'].includes(user?.role ?? '')}
          onClose={() => setCashOf(null)} onChanged={loadCash} />
      )}

      {/* -- Panneau latéral -- */}
      <SideDrawer
        isOpen={!!panel}
        onClose={() => setPanel(null)}
        title={panel?.item ? 'Modifier livreur' : 'Nouveau livreur'}
        maxWidth="max-w-sm"
        footer={
          <button
            onClick={save}
            disabled={saving || !form.name.trim() || !form.phone.trim() || !!phoneOwner}
            className="btn-primary w-full h-10"
          >
            {saving ? 'Enregistrement…' : <><Check className="w-4 h-4 mr-2 inline" /> Enregistrer</>}
          </button>
        }
      >
        <div className="space-y-4">
          <div>
            <label className="label">Nom <span className="text-status-error">*</span></label>
            <input
              className="input"
              value={form.name}
              onChange={(e) => setForm((f) => ({ ...f, name: e.target.value }))}
              placeholder="Ex : Amadou Diallo"
              autoFocus
            />
          </div>
          <div>
            <label className="label">Téléphone <span className="text-status-error">*</span></label>
            <input
              className="input"
              value={form.phone}
              onChange={(e) => setForm((f) => ({ ...f, phone: e.target.value }))}
              placeholder="+221 77 000 00 00"
            />
            {phoneOwner && (
              <p className="mt-1 text-xs text-status-error">
                Déjà le numéro de « {phoneOwner.name} »{phoneOwner.is_active ? '' : ' (désactivé)'}.{' '}
                <button type="button" className="underline" onClick={() => openPanel(phoneOwner)}>Ouvrir sa fiche</button>
              </p>
            )}
          </div>
          {panel?.item && (
            <div>
              <label className="label" htmlFor="livreur-account">Compte livreur</label>
              <select
                id="livreur-account"
                className="input"
                value={accountId}
                onChange={(e) => setAccountId(e.target.value)}
              >
                <option value="">Aucun compte (contact seulement)</option>
                {accounts.map((a) => (
                  <option key={a.id} value={a.id}>{a.full_name} — {a.email}</option>
                ))}
              </select>
              <p className="text-xs text-content-muted mt-1">
                {accounts.length === 0
                  ? 'Invitez un membre avec le rôle « Livreur » (Administration › Équipe) pour qu\'il voie ses livraisons.'
                  : 'Le livreur voit et traite les commandes qui lui sont attribuées, sur le web et dans l\'appli ELM Boutique.'}
              </p>
            </div>
          )}
          <div className="flex items-center justify-between">
            <label className="label mb-0">Actif</label>
            <button
              type="button"
              onClick={() => setForm((f) => ({ ...f, is_active: !f.is_active }))}
              className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${
                form.is_active ? 'bg-brand-600' : 'bg-surface-input'
              }`}
            >
              <span className={`inline-block h-4 w-4 transform rounded-full bg-white transition-transform ${
                form.is_active ? 'translate-x-6' : 'translate-x-1'
              }`} />
            </button>
          </div>
          {(!panel?.item || form.keeps_delivery_fee !== undefined) && (
            <label className="flex items-start gap-3 min-h-[44px] cursor-pointer">
              <input
                type="checkbox" checked={!!form.keeps_delivery_fee}
                onChange={(e) => setForm((f) => ({ ...f, keeps_delivery_fee: e.target.checked }))}
                className="mt-0.5 w-5 h-5 shrink-0"
              />
              <span>
                <span className="block text-sm font-medium text-content-primary">Les frais de livraison lui reviennent</span>
                <span className="block text-xs text-content-muted">
                  À chaque commande qu&apos;il livre, ils sont retirés de ce qu&apos;il doit vous remettre. Commande déjà payée :
                  vous les lui devez. Laissez décoché s&apos;il a un salaire.
                </span>
              </span>
            </label>
          )}
          <div>
            <label className="label">Notes</label>
            <textarea
              className="input resize-none h-20"
              value={form.notes ?? ''}
              onChange={(e) => setForm((f) => ({ ...f, notes: e.target.value }))}
              placeholder="Infos utiles…"
            />
          </div>
        </div>
      </SideDrawer>
    </div>
  );
}
