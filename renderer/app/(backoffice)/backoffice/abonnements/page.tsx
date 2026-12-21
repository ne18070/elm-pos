'use client';

import { useEffect, useState } from 'react';
import {
  CheckCircle, Clock, XCircle,
  Zap, Trash2, Ban, LockOpen, type LucideIcon,
} from 'lucide-react';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import { displayCurrency, cn } from '@/lib/utils';
import { 
  getAllSubscriptions, activateSubscription, getPlans, deleteAccount,
  type SubscriptionRow, type Plan 
} from '@services/supabase/subscriptions';
import {
  getOrganizationBlocks, getBusinessOrganizationIds, type OrganizationBlock,
} from '@services/supabase/business';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { OrganizationBlockModal, type OrganizationBlockTarget } from '../components/OrganizationBlockModal';
import { subscriptionStatus } from '@domain/subscription.service';
import { LoadingSkeleton } from '@/components/ui';
import { PageHeader, RefreshButton, SearchField } from '../components/PageHeader';
import { Pagination } from '../components/Pagination';
import { DrawerActions } from '../components/DrawerActions';
import { FIELD_LABEL, periodDays, PlanPeriodFields, type PlanPeriod } from '../components/PlanPeriodFields';

const PAGE_SIZE = 25;

const STATUS_LABEL: Record<string, { label: string; color: string; icon: LucideIcon }> = {
  active:  { label: 'Actif',   color: 'text-status-success bg-badge-success border-status-success',  icon: CheckCircle },
  trial:   { label: 'Essai',   color: 'text-status-warning bg-badge-warning border-status-warning',  icon: Clock       },
  expired: { label: 'Expiré',  color: 'text-status-error bg-badge-error border-status-error',        icon: XCircle     },
};

type ActivationForm = PlanPeriod & { businessId: string; note: string; amount: string };

export default function SubscriptionsPage() {
  const { error: notifError, success } = useNotificationStore();
  const [rows, setRows]             = useState<SubscriptionRow[]>([]);
  const [plans, setPlans]           = useState<Plan[]>([]);
  const [loading, setLoading]       = useState(true);
  const [search, setSearch]         = useState('');
  const [activating, setActivating] = useState<string | null>(null);
  const [form, setForm]             = useState<ActivationForm | null>(null);
  const patchForm = (patch: Partial<ActivationForm>) => setForm((f) => (f ? { ...f, ...patch } : f));
  const [page, setPage] = useState(1);
  const [deleteConfirm, setDeleteConfirm] = useState<{ ownerId: string; businessId: string; name: string } | null>(null);
  const [deleting, setDeleting] = useState(false);
  // Blocage d'organisation (migration 166) : business_id → organization_id, organization_id → blocage
  const [bizOrg, setBizOrg]           = useState<Map<string, string>>(new Map());
  const [blocks, setBlocks]           = useState<Map<string, OrganizationBlock>>(new Map());
  const [blockTarget, setBlockTarget] = useState<OrganizationBlockTarget | null>(null);

  async function load() {
    setLoading(true);
    try {
      const [subs, plansData, blocksData] = await Promise.all([
        getAllSubscriptions(),
        getPlans(),
        getOrganizationBlocks().catch(() => [] as OrganizationBlock[]), // migration 166 pas encore appliquée
      ]);
      setRows(subs);
      setPlans(plansData);
      setBlocks(new Map(blocksData.map((b) => [b.organization_id, b])));
      setBizOrg(await getBusinessOrganizationIds(subs.map((s) => s.business_id).filter(Boolean)));
    } catch (e) {
      notifError(`Chargement des abonnements impossible : ${toUserError(e)}`);
    }
    finally { setLoading(false); }
  }

  useEffect(() => { load(); }, []);

  const q = search.toLowerCase();
  const filtered = rows.filter((r) =>
    !search ||
    r.business_name.toLowerCase().includes(q) ||
    (r.owner_email ?? '').toLowerCase().includes(q) ||
    (r.owner_name ?? '').toLowerCase().includes(q) ||
    (Array.isArray(r.businesses) && r.businesses.some((b) => b.name.toLowerCase().includes(q)))
  );
  const pageRows = filtered.slice((page - 1) * PAGE_SIZE, page * PAGE_SIZE);

  async function handleActivate() {
    if (!form) return;
    setActivating(form.businessId);
    // Vide = prix du plan × nombre de périodes (calculé en base), 0 = pas de facture
    const amount = form.amount.trim() === '' ? undefined : Number(form.amount);
    if (amount !== undefined && (!Number.isFinite(amount) || amount < 0)) {
      notifError('Montant facturé invalide');
      setActivating(null);
      return;
    }
    try {
      const end = await activateSubscription(form.businessId, form.planId, periodDays(form), form.note || undefined, amount);
      if (end) success(`Abonnement actif jusqu'au ${new Date(end).toLocaleDateString('fr-FR')}.`);
      setForm(null);
      await load();
    } catch (e) { notifError(toUserError(e)); }
    finally { setActivating(null); }
  }

  async function handleDeleteAccount() {
    if (!deleteConfirm) return;
    setDeleting(true);
    try {
      await deleteAccount(deleteConfirm.ownerId);
      setDeleteConfirm(null);
      await load();
    } catch (e) { notifError(toUserError(e)); }
    finally { setDeleting(false); }
  }

  return (
    <div className="p-4 md:p-8 space-y-8 pb-32">
      <PageHeader title="Clients & Abonnements" description="Gérez le cycle de vie de vos clients SaaS.">
        <SearchField value={search} onChange={(v) => { setSearch(v); setPage(1); }} placeholder="Rechercher un client…" />
        <RefreshButton loading={loading} onClick={load} />
      </PageHeader>

      {loading ? (
        <LoadingSkeleton rows={8} />
      ) : (
        <div className="card overflow-hidden shadow-2xl">
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="bg-surface-hover/50 border-b border-surface-border text-content-muted uppercase text-[10px] font-black tracking-widest">
                <tr>
                  <th className="text-left px-6 py-4 font-black">Propriétaire</th>
                  <th className="text-left px-6 py-4 font-black">Établissements</th>
                  <th className="text-left px-6 py-4 font-black">Plan</th>
                  <th className="text-left px-6 py-4 font-black">Statut</th>
                  <th className="text-left px-6 py-4 font-black">Échéance</th>
                  <th className="text-right px-6 py-4 font-black">Actions</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-surface-border/50">
                {pageRows.map((row) => {
                  const st    = subscriptionStatus(row);
                  const badge = STATUS_LABEL[st] ?? STATUS_LABEL.expired;
                  const Icon  = badge.icon;
                  const bizList = Array.isArray(row.businesses) ? row.businesses : [];
                  const orgId   = bizOrg.get(row.business_id);
                  const block   = orgId ? blocks.get(orgId) : undefined;
                  return (
                    <tr key={row.owner_id ?? row.business_id} className="hover:bg-surface-hover/30 transition-colors group">
                      <td className="px-6 py-4">
                        <p className="font-black text-content-primary">{row.owner_name ?? '-'}</p>
                        <p className="text-xs text-content-muted">{row.owner_email ?? ''}</p>
                      </td>
                      <td className="px-6 py-4">
                        {bizList.length === 0 ? (
                          <p className="text-sm text-content-muted">{row.business_name ?? '-'}</p>
                        ) : (
                          <div className="flex flex-wrap gap-1">
                            {bizList.map((b) => (
                              <span key={b.id} className="text-[10px] font-bold px-2 py-0.5 rounded-md bg-surface-card text-content-secondary border border-surface-border">{b.name}</span>
                            ))}
                          </div>
                        )}
                      </td>
                      <td className="px-6 py-4 text-content-primary font-bold">{row.plan_label ?? '-'}</td>
                      <td className="px-6 py-4">
                        <span className={cn("inline-flex items-center gap-1 px-2 py-1 rounded-md text-[10px] font-black uppercase tracking-widest border", badge.color)}>
                          <Icon className="w-3 h-3" /> {badge.label}
                        </span>
                        {block && (
                          <span
                            className="ml-1 inline-flex items-center gap-1 px-2 py-1 rounded-md text-[10px] font-black uppercase tracking-widest border text-status-error bg-badge-error border-status-error"
                            title={block.reason ?? undefined}
                          >
                            <Ban className="w-3 h-3" /> Bloquée
                          </span>
                        )}
                      </td>
                      <td className="px-6 py-4 text-content-secondary text-xs font-medium">
                        {st === 'trial' && row.trial_ends_at
                          ? `Fin essai : ${new Date(row.trial_ends_at).toLocaleDateString('fr-FR')}`
                          : row.expires_at
                            ? new Date(row.expires_at).toLocaleDateString('fr-FR')
                            : '-'}
                      </td>
                      <td className="px-6 py-4 text-right">
                        <div className="flex items-center justify-end gap-2">
                          <button
                            onClick={() => setForm({ businessId: row.business_id, planId: plans[0]?.id ?? '', days: '1', mode: 'mois', note: '', amount: '' })}
                            className="bg-brand-500 hover:bg-brand-600 text-white px-4 py-2 rounded-xl text-[10px] font-black uppercase tracking-widest transition-all shadow-lg shadow-brand-500/20 flex items-center gap-2 active:scale-95"
                          >
                            <Zap className="w-3.5 h-3.5" /> Activer
                          </button>
                          {orgId && (
                            <button
                              onClick={() => setBlockTarget({ organizationId: orgId, name: row.business_name ?? row.owner_name ?? 'Organisation' })}
                              className={cn(
                                "p-2 rounded-xl bg-surface-card transition-all border border-surface-border shadow-sm",
                                block
                                  ? "text-status-error hover:text-status-success hover:bg-badge-success"
                                  : "text-content-secondary hover:text-status-warning hover:bg-badge-warning",
                              )}
                              title={block ? "Débloquer l'organisation" : "Bloquer l'organisation"}
                            >
                              {block ? <LockOpen className="w-4 h-4" /> : <Ban className="w-4 h-4" />}
                            </button>
                          )}
                          {st === 'expired' && row.owner_id && (
                            <button
                              onClick={() => setDeleteConfirm({ ownerId: row.owner_id!, businessId: row.business_id, name: row.business_name })}
                              className="p-2 rounded-xl bg-surface-card text-status-error/60 hover:text-status-error hover:bg-badge-error transition-all border border-surface-border shadow-sm"
                              title="Supprimer définitivement"
                            >
                              <Trash2 className="w-4 h-4" />
                            </button>
                          )}
                        </div>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <Pagination total={filtered.length} page={page} pageSize={PAGE_SIZE} label="abonnements" onChange={setPage} />
        </div>
      )}

      <OrganizationBlockModal
        target={blockTarget}
        block={blockTarget ? blocks.get(blockTarget.organizationId) : undefined}
        onClose={() => setBlockTarget(null)}
        onDone={load}
      />

      {/* -- SideDrawers -- */}

      {/* Activation Abonnement */}
      <SideDrawer
        isOpen={!!form}
        onClose={() => setForm(null)}
        title="Activer l'abonnement"
        subtitle="Saisie manuelle d'une période de validité"
        footer={
          <DrawerActions confirmLabel="Confirmer Activation" loading={!!activating} onCancel={() => setForm(null)} onConfirm={handleActivate} />
        }
      >
        <div className="space-y-6">
          <PlanPeriodFields value={form} plans={plans} onChange={patchForm} />
          {(() => {
            // Même règle que activate_subscription (migration 250) : un abonnement en cours
            // est prolongé depuis sa fin, les jours restants ne sont pas perdus.
            const row = form && rows.find((r) => r.business_id === form.businessId);
            if (!form || !row || row.status !== 'active' || !row.expires_at) return null;
            const currentEnd = new Date(row.expires_at);
            if (currentEnd <= new Date()) return null;
            const days = periodDays(form);
            const newEnd = new Date(currentEnd.getTime() + days * 86_400_000);
            return (
              <p className="text-xs text-content-secondary bg-badge-info border border-status-info/30 rounded-xl p-3">
                Abonnement en cours jusqu&apos;au {currentEnd.toLocaleDateString('fr-FR')} : la durée s&apos;ajoute
                à cette date. Nouvelle fin : <strong className="text-content-primary">{newEnd.toLocaleDateString('fr-FR')}</strong>.
              </p>
            );
          })()}
          <div>
            <label className={FIELD_LABEL}>Montant facturé</label>
            <input
              type="number" min={0} inputMode="numeric"
              value={form?.amount ?? ''}
              onChange={(e) => patchForm({ amount: e.target.value })}
              className="input h-12"
              placeholder={(() => {
                const plan = plans.find((p) => p.id === form?.planId);
                if (!plan || !form) return 'Prix du plan';
                const days = periodDays(form);
                const qty  = Math.max(1, Math.round(days / (plan.duration_days || days)));
                return `${(plan.price * qty).toLocaleString('fr-FR')} ${displayCurrency(plan.currency)} (prix du plan)`;
              })()}
            />
            <p className="text-[10px] text-content-muted mt-2 italic">Une facture est émise pour le client. Mettez 0 pour une activation gratuite (pas de facture).</p>
          </div>
          <div>
            <label className={FIELD_LABEL}>Notes (Paiement, Réf...)</label>
            <textarea value={form?.note ?? ''} onChange={(e) => patchForm({ note: e.target.value })} className="input min-h-[100px] py-4" placeholder="Optionnel..." />
          </div>
        </div>
      </SideDrawer>

      {/* Suppression Définitive */}
      <SideDrawer
        isOpen={!!deleteConfirm}
        onClose={() => setDeleteConfirm(null)}
        title="Supprimer le client"
        subtitle="Action irréversible et totale"
        footer={
          <DrawerActions danger confirmLabel="Supprimer tout" loading={deleting} onCancel={() => setDeleteConfirm(null)} onConfirm={handleDeleteAccount} />
        }
      >
        <div className="space-y-6">
          <div className="p-5 rounded-2xl bg-badge-error/50 border border-status-error/30 text-status-error flex items-center gap-4">
            <div className="w-12 h-12 rounded-xl bg-status-error flex items-center justify-center text-white shrink-0 shadow-lg">
              <Trash2 size={24} />
            </div>
            <div>
              <p className="text-sm font-black uppercase tracking-widest leading-tight">Attention</p>
              <p className="text-xs font-bold opacity-80 mt-0.5">La suppression est définitive et immédiate.</p>
            </div>
          </div>

          <div className="space-y-4">
            <p className="text-sm text-content-secondary leading-relaxed">
              Vous êtes sur le point de supprimer l'établissement <span className="font-black text-content-primary">"{deleteConfirm?.name}"</span> ainsi que le compte de son propriétaire.
            </p>
            
            <div className="p-4 rounded-xl bg-surface-hover/50 border border-surface-border space-y-2">
              <p className="text-[10px] font-black uppercase tracking-[0.2em] text-content-muted">Données supprimées :</p>
              <ul className="text-xs font-bold text-content-secondary space-y-1 list-disc pl-4">
                <li>Compte utilisateur Auth (accès révoqué)</li>
                <li>Profil et paramètres de l'établissement</li>
                <li>Catalogue produits et stocks</li>
                <li>Historique des ventes et paiements</li>
                <li>Données clients et fidélité</li>
                <li>Configuration de l'organisation légale</li>
              </ul>
            </div>
          </div>
        </div>
      </SideDrawer>
    </div>
  );
}
