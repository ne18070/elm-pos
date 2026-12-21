'use client';

import { useEffect, useState, useMemo } from 'react';
import {
  Loader2, XCircle,
  Eye, X, Send, Trash2,
} from 'lucide-react';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import { displayCurrency, cn } from '@/lib/utils';
import { 
  getSubscriptionRequests, approveSubscriptionRequest, rejectSubscriptionRequest,
  SubscriptionRequestProcessedError,
  getPublicSubscriptionRequests, rejectPublicRequest, getPlans,
  deleteSubscriptionRequest, deletePublicSubscriptionRequest,
  type Plan 
} from '@services/supabase/subscriptions';
import { type SubscriptionRequest, type PublicSubscriptionRequest } from '@pos-types';
import { adminRequest } from '@services/supabase/admin-api';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { LoadingSkeleton } from '@/components/ui';
import { PageHeader, RefreshButton, SearchField } from '../components/PageHeader';
import { Pagination } from '../components/Pagination';
import { DrawerActions } from '../components/DrawerActions';
import { FIELD_LABEL, periodDays, PlanPeriodFields, type PlanPeriod } from '../components/PlanPeriodFields';
import { CopyButton } from '../components/CopyButton';

const PAGE_SIZE = 25;

const REQ_STATUS: Record<string, { label: string; color: string }> = {
  pending:  { label: 'En attente', color: 'text-status-warning bg-badge-warning border-status-warning' },
  approved: { label: 'Approuvée',  color: 'text-status-success bg-badge-success border-status-success' },
  rejected: { label: 'Rejetée',    color: 'text-status-error bg-badge-error border-status-error'       },
};

type RequestRow =
  | (SubscriptionRequest & { isPublic: false })
  | (PublicSubscriptionRequest & { isPublic: true });

type ApproveForm = PlanPeriod & { req: RequestRow; note: string };

export default function RequestsPage() {
  const { success, warning, error: notifError } = useNotificationStore();
  const [rows, setRows]           = useState<SubscriptionRequest[]>([]);
  const [publicRows, setPublicRows] = useState<PublicSubscriptionRequest[]>([]);
  const [plans, setPlans]         = useState<Plan[]>([]);
  const [loading, setLoading]     = useState(true);
  const [search, setSearch]       = useState('');
  const [preview, setPreview]     = useState<string | null>(null);
  const [processing, setProcessing] = useState<string | null>(null);
  const [rejectNote, setRejectNote] = useState('');
  const [rejectId, setRejectId]   = useState<{ id: string; isPublic: boolean } | null>(null);
  const [approveForm, setApproveForm] = useState<ApproveForm | null>(null);
  const patchApprove = (patch: Partial<ApproveForm>) => setApproveForm((f) => (f ? { ...f, ...patch } : f));
  const [page, setPage]       = useState(1);
  const [resending, setResending] = useState<string | null>(null);
  const [deleteId, setDeleteId]   = useState<{ id: string; isPublic: boolean } | null>(null);

  const load = async () => {
    setLoading(true);
    try {
      const [r, p, pl] = await Promise.all([
        getSubscriptionRequests(),
        getPublicSubscriptionRequests(),
        getPlans(),
      ]);
      setRows(r);
      setPublicRows(p);
      setPlans(pl);
    } catch (e) {
      // Ne pas afficher une liste vide comme s'il n'y avait aucune demande
      notifError(`Chargement des demandes impossible : ${toUserError(e)}`);
    } finally { setLoading(false); }
  };
  
  useEffect(() => { load(); }, []);

  const onApprove = async () => {
    if (!approveForm) return;
    const { req, planId, note } = approveForm;
    setProcessing(req.id);
    try {
      if (req.isPublic) {
        // Prospect : le compte est créé, le client reçoit un lien pour choisir son mot de passe
        const { emailError } = await adminRequest<{ emailError?: string }>('/api/admin/approve-business', {
          body: {
            requestId:    req.id,
            email:        req.email,
            fullName:     req.full_name,
            businessName: req.business_name,
            denomination: req.denomination,
            planId,
            days:         periodDays(approveForm),
            note:         note || undefined,
            planLabel:    req.plan_label ?? 'Pro',
          },
        });
        if (emailError) {
          warning(`Compte créé, mais l'email d'activation n'a pas pu être envoyé (${emailError}). Utilisez « Renvoyer l'email d'accès ».`);
        }
      } else {
        await approveSubscriptionRequest(req.id, req.business_id, planId, periodDays(approveForm), note || undefined);
      }
      setApproveForm(null);
      await load();
    } catch (e) {
      notifError(toUserError(e));
      // Déjà traitée ailleurs : fermer et montrer son état actuel
      if (e instanceof SubscriptionRequestProcessedError) {
        setApproveForm(null);
        await load();
      }
    }
    finally { setProcessing(null); }
  };

  const onResendEmail = async (req: PublicSubscriptionRequest) => {
    setResending(req.id);
    try {
      await adminRequest('/api/admin/resend-approvals', {
        body: { email: req.email, business_name: req.business_name, plan_label: req.plan_label },
        fallback: 'Erreur lors du renvoi',
      });
      success(`Email renvoyé à ${req.email}`);
    } catch (e) { notifError(toUserError(e)); }
    finally { setResending(null); }
  };

  const onReject = async () => {
    if (!rejectId) return;
    setProcessing(rejectId.id);
    try {
      if (rejectId.isPublic) {
        const pubReq = publicRows.find(r => r.id === rejectId.id);
        await rejectPublicRequest(rejectId.id, rejectNote || undefined, pubReq);
      } else {
        await rejectSubscriptionRequest(rejectId.id, rejectNote || undefined);
      }
      setRejectId(null);
      setRejectNote('');
      await load();
    } catch (e) {
      notifError(toUserError(e));
      // Approuvée ou rejetée entre-temps : fermer et montrer son état actuel
      if (e instanceof SubscriptionRequestProcessedError) {
        setRejectId(null);
        setRejectNote('');
        await load();
      }
    }
    finally { setProcessing(null); }
  };

  const onDelete = async () => {
    if (!deleteId) return;
    setProcessing(deleteId.id);
    try {
      if (deleteId.isPublic) {
        await deletePublicSubscriptionRequest(deleteId.id);
      } else {
        await deleteSubscriptionRequest(deleteId.id);
      }
      setDeleteId(null);
      await load();
    } catch (e) { notifError(toUserError(e)); }
    finally { setProcessing(null); }
  };

  const allRequests = useMemo(() => {
    const merged: RequestRow[] = [
      ...rows.map((r) => ({ ...r, isPublic: false as const })),
      ...publicRows.map((r) => ({ ...r, isPublic: true as const })),
    ];
    const q = search.toLowerCase();
    return merged.filter(r => 
      !search || 
      r.business_name.toLowerCase().includes(q) || 
      (r.isPublic && (r.email.toLowerCase().includes(q) || (r.full_name ?? '').toLowerCase().includes(q)))
    ).sort((a, b) => {
      if (a.status === 'pending' && b.status !== 'pending') return -1;
      if (a.status !== 'pending' && b.status === 'pending') return 1;
      return new Date(b.created_at).getTime() - new Date(a.created_at).getTime();
    });
  }, [rows, publicRows, search]);

  const prospect = approveForm?.req.isPublic ? approveForm.req : null;
  const pendingCount = allRequests.filter((r) => r.status === 'pending').length;
  const pageRows = allRequests.slice((page - 1) * PAGE_SIZE, page * PAGE_SIZE);

  return (
    <>
      <div className="p-4 md:p-8 space-y-8 pb-32">
      <PageHeader title="Demandes Clients" description="Gérez les inscriptions et les validations de paiement.">
        <SearchField value={search} onChange={(v) => { setSearch(v); setPage(1); }} placeholder="Rechercher une demande…" />
        <RefreshButton loading={loading} onClick={load} />
      </PageHeader>

      <div className="grid grid-cols-1 md:grid-cols-3 gap-6">
        <div className="card p-6 border-l-4 border-l-status-warning bg-badge-warning/50">
          <p className="text-[10px] font-black text-content-muted uppercase tracking-[0.2em]">En attente</p>
          <p className="text-3xl font-black text-content-primary mt-1">{pendingCount}</p>
        </div>
        <div className="card p-6 border-l-4 border-l-status-info bg-badge-info/50">
          <p className="text-[10px] font-black text-content-muted uppercase tracking-[0.2em]">Total</p>
          <p className="text-3xl font-black text-content-primary mt-1">{allRequests.length}</p>
        </div>
      </div>

      {loading ? (
        <LoadingSkeleton rows={8} />
      ) : (
        <div className="card overflow-hidden shadow-2xl bg-surface-card border border-surface-border">
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="bg-surface-hover/50 border-b border-surface-border text-content-muted uppercase text-[10px] font-black tracking-widest">
                <tr>
                  <th className="text-left px-6 py-4 font-black">Établissement</th>
                  <th className="text-left px-6 py-4 font-black">Contact</th>
                  <th className="text-left px-6 py-4 font-black">Plan souhaité</th>
                  <th className="text-left px-6 py-4 font-black">Date</th>
                  <th className="text-left px-6 py-4 font-black">Type</th>
                  <th className="text-left px-6 py-4 font-black">Statut</th>
                  <th className="text-right px-6 py-4 font-black">Actions</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-surface-border/50">
                {pageRows.map((req) => {
                  const badge = REQ_STATUS[req.status] ?? REQ_STATUS.pending;
                  return (
                    <tr
                      key={req.id}
                      className={cn(
                        "hover:bg-surface-hover transition-colors",
                        req.status !== 'pending' && "bg-surface-hover/30"
                      )}
                    >
                      <td className="px-6 py-4">
                        <p className="font-black text-content-primary leading-tight">{req.business_name}</p>
                        {req.isPublic && req.denomination && (
                          <p className="text-[9px] text-content-muted font-bold uppercase mt-1 tracking-tighter italic">{req.denomination}</p>
                        )}
                        {req.note && <p className="text-[10px] text-content-brand italic mt-1">&ldquo;{req.note}&rdquo;</p>}
                      </td>
                      <td className="px-6 py-4">
                        {req.isPublic ? (
                          <div className="space-y-0.5 group">
                            <p className="font-bold text-content-primary">{req.full_name || '-'}</p>
                            <div className="flex items-center gap-1.5">
                              <span className="text-xs text-content-secondary font-medium">{req.email}</span>
                              <CopyButton text={req.email} className="can-hover:opacity-0 group-hover:opacity-100 group-focus-within:opacity-100" />
                            </div>
                          </div>
                        ) : '-'}
                      </td>
                      <td className="px-6 py-4 text-content-secondary font-bold">
                        {req.plan_label ?? '-'}
                        {req.plan_price != null && (
                          <p className="text-[10px] text-content-muted font-bold">{req.plan_price.toLocaleString()} {displayCurrency(req.plan_currency ?? '')}</p>
                        )}
                      </td>
                      <td className="px-6 py-4 text-content-secondary whitespace-nowrap">
                        <p className="text-xs font-bold text-content-primary">{new Date(req.created_at).toLocaleDateString('fr-FR')}</p>
                        <p className="text-[10px] font-medium text-content-secondary">{new Date(req.created_at).toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' })}</p>
                      </td>
                      <td className="px-6 py-4">
                        {req.isPublic 
                          ? <span className="text-[9px] font-black uppercase tracking-widest px-2 py-0.5 rounded border border-status-warning/30 bg-badge-warning text-status-warning">Prospect</span> 
                          : <span className="text-[9px] font-black uppercase tracking-widest px-2 py-0.5 rounded border border-status-info/30 bg-badge-info text-status-info">Compte</span>
                        }
                      </td>
                      <td className="px-6 py-4">
                        <span className={cn("text-[10px] font-black uppercase tracking-widest px-2 py-1 rounded-md border", badge.color)}>
                          {badge.label}
                        </span>
                      </td>
                      <td className="px-6 py-4 text-right">
                        <div className="flex items-center justify-end gap-1">
                          {req.receipt_url && (
                            <button onClick={() => setPreview(req.receipt_url!)} className="p-2 rounded-xl bg-surface-card text-content-secondary hover:text-content-primary transition-all border border-surface-border shadow-sm" title="Voir le reçu"><Eye size={16} /></button>
                          )}
                          {req.status === 'approved' && req.isPublic && (
                            <button
                              onClick={() => onResendEmail(req)}
                              disabled={resending === req.id}
                              className="p-2 rounded-xl bg-surface-card text-content-secondary hover:text-brand-500 transition-all border border-surface-border shadow-sm disabled:opacity-40"
                              title="Renvoyer l'email d'accès"
                            >
                              {resending === req.id ? <Loader2 size={16} className="animate-spin" /> : <Send size={16} />}
                            </button>
                          )}
                          {req.status === 'pending' ? (
                            <div className="flex items-center gap-1">
                              <button
                                onClick={() => setApproveForm({ req, planId: req.plan_id ?? plans[0]?.id ?? '', days: '1', mode: 'mois', note: '' })}
                                className="bg-badge-success text-status-success hover:bg-status-success hover:text-white px-3 py-1.5 rounded-xl text-[10px] font-black uppercase tracking-widest transition-all shadow-sm active:scale-95"
                              >
                                Approuver
                              </button>
                              <button
                                onClick={() => setRejectId({ id: req.id, isPublic: req.isPublic })}
                                className="bg-badge-error text-status-error hover:bg-status-error hover:text-white px-3 py-1.5 rounded-xl text-[10px] font-black uppercase tracking-widest transition-all shadow-sm active:scale-95"
                              >
                                Rejeter
                              </button>
                            </div>
                          ) : (
                            <button
                              onClick={() => setDeleteId({ id: req.id, isPublic: req.isPublic })}
                              className="p-2 rounded-xl bg-surface-card text-status-error/60 hover:text-status-error hover:bg-badge-error transition-all border border-surface-border shadow-sm"
                              title="Supprimer la demande"
                            >
                              <Trash2 size={16} />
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
          <Pagination total={allRequests.length} page={page} pageSize={PAGE_SIZE} label="demandes" onChange={setPage} />
        </div>
      )}

      {/* SideDrawers */}
      
      {/* Approbation : compte existant, ou prospect dont le compte est créé */}
      <SideDrawer
        isOpen={!!approveForm}
        onClose={() => setApproveForm(null)}
        title={prospect ? 'Créer Nouveau Compte' : 'Approuver la demande'}
        subtitle={prospect ? "Validation d'un nouveau prospect" : "Activation d'un compte client existant"}
        footer={
          <DrawerActions
            confirmLabel={prospect ? 'Créer & Envoyer Accès' : "Activer l'accès"}
            loading={!!processing}
            onCancel={() => setApproveForm(null)}
            onConfirm={onApprove}
          />
        }
      >
        <div className="space-y-6">
          {prospect && (
            <div className="p-5 rounded-2xl bg-brand-500/5 border border-brand-500/10">
              <p className="text-[10px] font-black text-content-muted uppercase tracking-widest mb-1">Prospect</p>
              <p className="text-sm font-bold text-content-primary">{prospect.email}</p>
              <p className="text-xs text-content-muted mt-2 italic">
                Un compte sera créé pour cet email. Le client recevra un lien pour choisir son mot de passe.
              </p>
            </div>
          )}
          <PlanPeriodFields value={approveForm} plans={plans} onChange={patchApprove} />
          <label className="block">
            <span className={FIELD_LABEL}>Note interne (Optionnel)</span>
            <textarea value={approveForm?.note ?? ''} onChange={(e) => patchApprove({ note: e.target.value })} className="input min-h-[100px] py-4" placeholder="Ex: Paiement Wave reçu le 21/04..." />
          </label>
        </div>
      </SideDrawer>

      {/* Rejet */}
      <SideDrawer
        isOpen={!!rejectId}
        onClose={() => setRejectId(null)}
        title="Rejeter la demande"
        subtitle="Action irréversible"
        footer={
          <DrawerActions danger confirmLabel="Confirmer Rejet" loading={!!processing} onCancel={() => setRejectId(null)} onConfirm={onReject} />
        }
      >
        <div className="space-y-4">
          <div className="p-5 rounded-2xl bg-badge-error/50 border border-status-error/30 text-status-error flex items-center gap-3">
             <XCircle size={24} />
             <p className="text-sm font-bold leading-tight">La demande sera marquée comme rejetée et ne pourra plus être modifiée.</p>
          </div>
          <div>
            <label className={FIELD_LABEL}>Motif du rejet (Optionnel)</label>
            <textarea value={rejectNote} onChange={(e) => setRejectNote(e.target.value)} className="input min-h-[120px] py-4" placeholder="Ex: Reçu illisible ou non valide..." autoFocus />
          </div>
        </div>
      </SideDrawer>

      {/* Suppression */}
      <SideDrawer
        isOpen={!!deleteId}
        onClose={() => setDeleteId(null)}
        title="Supprimer la demande"
        subtitle="Cette action est définitive"
        footer={
          <DrawerActions danger confirmLabel="Supprimer définitivement" loading={!!processing} onCancel={() => setDeleteId(null)} onConfirm={onDelete} />
        }
      >
        <div className="space-y-4">
          <div className="p-5 rounded-2xl bg-badge-error/50 border border-status-error/30 text-status-error flex items-center gap-3">
             <Trash2 size={24} />
             <p className="text-sm font-bold leading-tight">Attention : Cette demande sera définitivement supprimée de la base de données.</p>
          </div>
          <p className="text-sm text-content-secondary px-2">
            La suppression est irréversible. Assurez-vous que cette demande n'est plus nécessaire avant de confirmer.
          </p>
        </div>
      </SideDrawer>

      {/* Aperçu Reçu */}
      {preview && (
        <div className="fixed inset-0 z-[150] flex items-center justify-center bg-black/90 p-4 animate-in fade-in duration-300" onClick={() => setPreview(null)}>
          <div className="relative max-w-2xl w-full" onClick={e => e.stopPropagation()}>
             <img src={preview} alt="reçu" className="w-full h-auto rounded-3xl shadow-2xl border border-white/10" />
             <button onClick={() => setPreview(null)} className="absolute -top-4 -right-4 w-10 h-10 bg-status-error rounded-full flex items-center justify-center text-white shadow-xl hover:opacity-90 transition-colors"><X size={20} /></button>
          </div>
        </div>
      )}
      </div>
    </>
  );
}

