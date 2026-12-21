'use client';

import { useState, useEffect, useMemo } from 'react';
import {
  Plus, Pencil, Layers, Mail as MailIcon, Building2, Trash2, Ban, LockOpen,
} from 'lucide-react';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import { cn } from '@/lib/utils';
import { 
  getAllOrganizationsAdmin, getUnassignedBusinesses,
  createOrganizationAdmin, updateOrganization,
  getOrganizationBlocks, deleteStructureAdmin,
  type OrganizationWithBusinesses, type OrganizationBlock,
} from '@services/supabase/business';
import { OrganizationBlockModal, type OrganizationBlockTarget } from '../components/OrganizationBlockModal';
import { createBusinessAdmin } from '@services/supabase/users';
import { deleteAccount } from '@services/supabase/subscriptions';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { LoadingSkeleton } from '@/components/ui';
import { PageHeader, SearchField } from '../components/PageHeader';
import { Pagination } from '../components/Pagination';
import { CopyButton } from '../components/CopyButton';
import { DrawerActions } from '../components/DrawerActions';
import { DeleteStructureModal } from '../components/DeleteStructureModal';
import { findDuplicatedSlugs, SlugBadge } from '../components/SlugBadge';

const PAGE_SIZE = 12;

const getTypeBadge = (type: string) => {
  switch (type) {
    case 'hotel':      return 'bg-badge-info text-status-info border-status-info/20';
    case 'restaurant': return 'bg-badge-orange text-status-orange border-status-orange/20';
    case 'retail':     return 'bg-badge-success text-status-success border-status-success/20';
    case 'service':    return 'bg-badge-purple text-status-purple border-status-purple/20';
    default:           return 'bg-surface-input text-content-secondary border-surface-border';
  }
};

// Organisation (avec ou sans propriétaire) ou établissement orphelin
type DeleteTarget =
  | { kind: 'org'; org: OrganizationWithBusinesses }
  | { kind: 'biz'; biz: { id: string; name: string } };

export default function StructuresPage() {
  const { error: notifError } = useNotificationStore();
  const [orgs, setOrgs]             = useState<OrganizationWithBusinesses[]>([]);
  const [blocks, setBlocks]         = useState<Map<string, OrganizationBlock>>(new Map());
  const [blockTarget, setBlockTarget]   = useState<OrganizationBlockTarget | null>(null);
  const [unassigned, setUnassigned] = useState<any[]>([]);
  const [loading, setLoading]       = useState(true);
  const [orgModal, setOrgModal]         = useState<'new' | OrganizationWithBusinesses | null>(null);
  const [adminModal, setAdminModal]     = useState<any | null>(null);
  const [deleteTarget, setDeleteTarget] = useState<DeleteTarget | null>(null);
  const [saving, setSaving]             = useState(false);
  const [search, setSearch]         = useState('');
  const [page, setPage]             = useState(1);

  const load = async () => {
    setLoading(true);
    try {
      const [orgsData, unassignedData, blocksData] = await Promise.all([
        getAllOrganizationsAdmin(),
        getUnassignedBusinesses(),
        getOrganizationBlocks().catch(() => [] as OrganizationBlock[]), // migration 166 pas encore appliquée
      ]);
      setOrgs(orgsData);
      setUnassigned(unassignedData);
      setBlocks(new Map(blocksData.map((b) => [b.organization_id, b])));
    } catch (e) {
      notifError(toUserError(e));
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => { load(); }, []);

  const handleDelete = async (target: DeleteTarget) => {
    if (target.kind === 'biz') {
      await deleteStructureAdmin({ businessId: target.biz.id });
    } else if (target.org.owner_id) {
      await deleteAccount(target.org.owner_id, target.org.id);
    } else {
      await deleteStructureAdmin({ organizationId: target.org.id });
    }
    await load();
  };

  const handleCreateOrg = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    setSaving(true);
    const fd = new FormData(e.currentTarget);
    try {
      await createOrganizationAdmin({
        legal_name:   fd.get('legal_name') as string,
        denomination: fd.get('denomination') as string || undefined,
        rib:          fd.get('rib') as string || undefined,
        currency:     (fd.get('currency') as string) || 'XOF',
      });
      setOrgModal(null);
      await load();
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  };

  const handleUpdateOrg = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    if (!orgModal || orgModal === 'new') return;
    setSaving(true);
    const fd = new FormData(e.currentTarget);
    try {
      await updateOrganization(orgModal.id, {
        legal_name:   fd.get('legal_name') as string,
        denomination: (fd.get('denomination') as string).trim() || null,
        rib:          (fd.get('rib') as string).trim() || null,
        currency:     (fd.get('currency') as string) || 'XOF',
      });
      setOrgModal(null);
      await load();
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  };

  const handleCreateAdmin = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    setSaving(true);
    const fd = new FormData(e.currentTarget);
    try {
      await createBusinessAdmin({
        business_id: adminModal.id,
        email:       fd.get('email') as string,
        password:    fd.get('password') as string,
        full_name:   fd.get('full_name') as string,
        role:        'owner',
      });
      setAdminModal(null);
      await load();
    } catch (e) { notifError(toUserError(e)); }
    finally { setSaving(false); }
  };

  const filteredOrgs = useMemo(() => {
    const q = search.toLowerCase();
    return orgs.filter(o => 
      !search ||
      o.legal_name.toLowerCase().includes(q) ||
      (o.denomination && o.denomination.toLowerCase().includes(q)) ||
      (o.owner_email && o.owner_email.toLowerCase().includes(q)) ||
      o.businesses.some(b => b.name.toLowerCase().includes(q))
    ).sort((a, b) => a.legal_name.localeCompare(b.legal_name));
  }, [orgs, search]);

  const filteredUnassigned = useMemo(() => {
    const q = search.toLowerCase();
    return unassigned.filter(b => 
      !search ||
      b.name.toLowerCase().includes(q) ||
      (b.denomination && b.denomination.toLowerCase().includes(q))
    );
  }, [unassigned, search]);

  const pagedOrgs = filteredOrgs.slice((page - 1) * PAGE_SIZE, page * PAGE_SIZE);

  const duplicatedSlugs = useMemo(
    () => findDuplicatedSlugs([...orgs.flatMap((o) => o.businesses), ...unassigned]),
    [orgs, unassigned],
  );

  return (
    <div className="p-4 md:p-8 space-y-8 pb-32">
      <PageHeader title="Organisations" description="Gérez les entités légales et leurs établissements rattachés.">
        <SearchField value={search} onChange={(v) => { setSearch(v); setPage(1); }} placeholder="Rechercher…" />
        <button 
          onClick={() => setOrgModal('new')}
          className="btn-primary h-11 px-6 flex items-center gap-2 shadow-lg shadow-brand-500/20"
        >
          <Plus className="w-5 h-5" />
          <span>Nouvelle Org</span>
        </button>
      </PageHeader>

      {/* Architecture Info */}
      <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
        <div className="p-5 rounded-3xl bg-brand-500/5 border border-brand-500/10 flex gap-4">
          <div className="w-12 h-12 rounded-2xl bg-brand-500/10 flex items-center justify-center shrink-0">
            <Layers className="text-content-brand" size={24} />
          </div>
          <div className="space-y-1">
            <p className="text-xs font-black text-content-primary uppercase tracking-widest">Organisations</p>
            <p className="text-[11px] text-content-secondary leading-relaxed">
              Représente l'<b>entité légale</b> (Raison sociale). C'est ici qu'est rattaché l'<b>abonnement unique</b> et les informations de facturation (RIB).
            </p>
          </div>
        </div>
        <div className="p-5 rounded-3xl bg-badge-info/50 border border-status-info/20 flex gap-4">
          <div className="w-12 h-12 rounded-2xl bg-badge-info flex items-center justify-center shrink-0">
            <Building2 size={24} className="text-status-info" />
          </div>
          <div className="space-y-1">
            <p className="text-xs font-black text-content-primary uppercase tracking-widest">Établissements</p>
            <p className="text-[11px] text-content-secondary leading-relaxed">
              Unités physiques rattachées (Restaurant, Boutique, Hôtel). Chaque site possède ses propres coordonnées, stocks et terminaux de vente.
            </p>
          </div>
        </div>
      </div>

      {loading ? (
        <LoadingSkeleton rows={6} />
      ) : (
        <>
          <div className="grid grid-cols-1 lg:grid-cols-2 xl:grid-cols-3 gap-6">
            {pagedOrgs.map((org) => {
              const block = blocks.get(org.id);
              return (
              <div key={org.id} className={cn(
                "card p-0 transition-all group relative overflow-hidden flex flex-col",
                block ? "border-status-error/40 hover:border-status-error/60" : "border-surface-border hover:border-brand-500/50",
              )}>
                <div className="absolute -top-4 -right-4 p-4 opacity-5 group-hover:opacity-10 transition-opacity pointer-events-none">
                  <Layers className="w-24 h-24" />
                </div>

                <div className="p-6 flex-1 space-y-4">
                  <div className="flex items-start justify-between relative z-10">
                    <div className="space-y-0.5 min-w-0">
                      <p className="text-[10px] font-black text-content-brand uppercase tracking-[0.15em] flex items-center gap-2">
                        Organisation
                        {block && (
                          <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded border border-status-error/30 bg-badge-error text-status-error tracking-widest">
                            <Ban className="w-2.5 h-2.5" /> Bloquée
                          </span>
                        )}
                      </p>
                      <h3 className="text-lg font-black text-content-primary tracking-tight truncate">{org.legal_name}</h3>
                      {org.denomination && org.denomination !== org.legal_name && (
                        <p className="text-xs text-content-secondary italic truncate">{org.denomination}</p>
                      )}
                    </div>
                    <div className="flex items-center gap-1 shrink-0">
                      <button
                        onClick={() => setOrgModal(org)}
                        className="p-2 rounded-lg hover:bg-surface-input text-content-secondary hover:text-content-primary transition-all"
                        title="Modifier"
                      >
                        <Pencil className="w-4 h-4" />
                      </button>
                      <button
                        onClick={() => setBlockTarget({ organizationId: org.id, name: org.legal_name })}
                        className={cn(
                          "p-2 rounded-lg transition-all",
                          block
                            ? "text-status-error hover:bg-badge-success hover:text-status-success"
                            : "text-content-secondary hover:bg-badge-warning hover:text-status-warning",
                        )}
                        title={block ? "Débloquer l'organisation" : "Bloquer l'organisation"}
                      >
                        {block ? <LockOpen className="w-4 h-4" /> : <Ban className="w-4 h-4" />}
                      </button>
                      <button
                        onClick={() => { setDeleteTarget({ kind: 'org', org }); }}
                        className="p-2 rounded-lg hover:bg-badge-error text-content-secondary hover:text-status-error transition-all"
                        title="Supprimer l'organisation"
                      >
                        <Trash2 className="w-4 h-4" />
                      </button>
                    </div>
                  </div>

                  <div className="space-y-2 py-3 border-y border-surface-border/50">
                    {org.owner_email && (
                      <div className="flex justify-between items-center group/info">
                        <span className="text-[10px] font-bold text-content-muted uppercase tracking-widest flex items-center gap-1">
                          <MailIcon className="w-2.5 h-2.5" /> Propriétaire
                        </span>
                        <div className="flex items-center gap-1">
                          <span className="text-xs text-content-primary truncate max-w-[150px]">{org.owner_name ?? org.owner_email}</span>
                          <CopyButton text={org.owner_email} className="can-hover:opacity-0 group-hover/info:opacity-100 focus-visible:opacity-100" />
                        </div>
                      </div>
                    )}
                    {org.rib && (
                      <div className="flex justify-between items-center">
                        <span className="text-[10px] font-bold text-content-muted uppercase tracking-widest">RIB</span>
                        <span className="text-[10px] font-mono text-content-secondary bg-surface-input px-2 py-1 rounded border border-surface-border truncate max-w-[150px]">
                          {org.rib}
                        </span>
                      </div>
                    )}
                  </div>

                  {org.businesses.length > 0 && (
                    <div className="space-y-2">
                      <p className="text-[10px] font-black text-content-muted uppercase tracking-widest">
                        Établissements · {org.businesses.length}
                      </p>
                      {org.businesses.map((biz) => (
                        <div key={biz.id} className="px-3 py-2 rounded-lg bg-surface-input border border-surface-border">
                          <div className="flex items-center gap-2">
                            <p className="text-sm font-semibold text-content-primary truncate">{biz.name}</p>
                            <SlugBadge slug={biz.public_slug} isDuplicate={duplicatedSlugs.has(biz.public_slug ?? '')} />
                          </div>
                          <span className={`text-[10px] font-bold uppercase tracking-tight px-1.5 py-0.5 rounded border ${getTypeBadge(biz.type)}`}>
                            {biz.type}
                          </span>
                        </div>
                      ))}
                    </div>
                  )}
                </div>

                <div className="px-6 py-3 bg-surface-hover/50 border-t border-surface-border flex items-center justify-between">
                  <span className="text-[10px] font-bold text-content-muted uppercase tracking-widest">
                    {org.businesses.length} établissement{org.businesses.length !== 1 ? 's' : ''}
                  </span>
                  {block
                    ? <span className="text-xs text-status-error font-bold truncate max-w-[60%]" title={block.reason ?? undefined}>
                        Bloquée le {new Date(block.created_at).toLocaleDateString('fr-FR')}
                      </span>
                    : org.owner_id
                      ? <span className="text-xs text-status-success font-bold">Assignée</span>
                      : <span className="text-xs text-status-warning font-bold">Sans propriétaire</span>}
                </div>
              </div>
              );
            })}
          </div>

          <Pagination total={filteredOrgs.length} page={page} pageSize={PAGE_SIZE} label="organisations" onChange={setPage} />

          {filteredUnassigned.length > 0 && (
            <div className="mt-16 space-y-6">
              <div className="flex items-center gap-4">
                <h2 className="text-lg font-black text-status-warning uppercase tracking-widest">Établissements orphelins</h2>
                <div className="h-px flex-1 bg-status-warning/20" />
                <span className="text-xs font-bold text-status-warning/50">{filteredUnassigned.length} orphelins</span>
              </div>
              <div className="grid grid-cols-1 lg:grid-cols-2 xl:grid-cols-3 gap-6">
                {filteredUnassigned.map((biz: any) => (
                  <div key={biz.id} className="card p-0 border-status-warning/20 hover:border-status-warning/40 transition-all group relative overflow-hidden flex flex-col">
                    <div className="p-6 flex-1 space-y-4">
                      <div className="space-y-1 min-w-0">
                        <span className={`text-[10px] font-black uppercase tracking-[0.2em] px-2 py-0.5 rounded-md border ${getTypeBadge(biz.type)}`}>{biz.type}</span>
                        <div className="flex items-center gap-2 mt-1">
                          <h3 className="text-lg font-black text-content-primary tracking-tight truncate">{biz.name}</h3>
                          <SlugBadge slug={biz.public_slug} isDuplicate={duplicatedSlugs.has(biz.public_slug ?? '')} />
                        </div>
                        {biz.denomination && <p className="text-xs text-content-secondary italic truncate">{biz.denomination}</p>}
                      </div>
                    </div>
                    <div className="px-6 py-4 bg-badge-warning/50 border-t border-status-warning/20 flex items-center justify-between">
                      <span className="text-xs text-status-warning font-bold">⚠️ Sans organisation</span>
                      <div className="flex items-center gap-1">
                        <button onClick={() => setAdminModal(biz)} className="text-[10px] font-black uppercase tracking-widest text-content-brand hover:text-content-brand transition-all flex items-center gap-1.5 px-3 py-1.5 rounded-lg bg-brand-500/5 border border-brand-500/10 hover:bg-brand-500/10">
                          <Plus className="w-3 h-3" /> Créer Admin
                        </button>
                        <button
                          onClick={() => { setDeleteTarget({ kind: 'biz', biz }); }}
                          className="p-2 rounded-lg hover:bg-badge-error text-content-secondary hover:text-status-error transition-all"
                          title="Supprimer l'établissement"
                          aria-label={`Supprimer ${biz.name}`}
                        >
                          <Trash2 className="w-4 h-4" />
                        </button>
                      </div>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}
        </>
      )}

      {deleteTarget && (
        <DeleteStructureModal
          title={deleteTarget.kind === 'org' ? "Supprimer l'organisation" : "Supprimer l'établissement"}
          name={deleteTarget.kind === 'org' ? deleteTarget.org.legal_name : deleteTarget.biz.name}
          businesses={deleteTarget.kind === 'org' ? deleteTarget.org.businesses : []}
          accountNote={deleteTarget.kind === 'org' && deleteTarget.org.owner_id
            ? "Le compte du propriétaire est aussi supprimé s'il ne possède aucun autre établissement."
            : 'Aucun compte utilisateur ne sera supprimé.'}
          onDelete={() => handleDelete(deleteTarget)}
          onClose={() => setDeleteTarget(null)}
        />
      )}

      {/* -- Block / unblock confirm modal -- */}
      <OrganizationBlockModal
        target={blockTarget}
        block={blockTarget ? blocks.get(blockTarget.organizationId) : undefined}
        onClose={() => setBlockTarget(null)}
        onDone={load}
      />

      {/* -- SideDrawers -- */}
      <SideDrawer
        isOpen={!!orgModal}
        onClose={() => setOrgModal(null)}
        title={orgModal === 'new' ? 'Nouvelle Organisation' : 'Modifier Organisation'}
        subtitle="Configuration de l'entité légale"
        footer={
          <DrawerActions form="org-form" loading={saving} onCancel={() => setOrgModal(null)}
            confirmLabel={orgModal === 'new' ? 'Créer Organisation' : 'Sauvegarder'} />
        }
      >
        <form id="org-form" onSubmit={orgModal === 'new' ? handleCreateOrg : handleUpdateOrg} className="space-y-6">
          <div className="space-y-4">
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">Raison sociale *</label>
              <input name="legal_name" defaultValue={orgModal !== 'new' ? orgModal?.legal_name : ''} required className="input h-12" placeholder="Ex: SARL Le Gourmet Afrique" />
            </div>
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">Dénomination commerciale</label>
              <input name="denomination" defaultValue={orgModal !== 'new' ? orgModal?.denomination : ''} className="input h-12" placeholder="Ex: Restaurant Le Gourmet" />
            </div>
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">Devise de facturation</label>
              <select name="currency" defaultValue={orgModal !== 'new' ? orgModal?.currency : 'XOF'} className="input h-12">
                <option value="XOF">XOF — Franc CFA</option>
                <option value="EUR">EUR — Euro</option>
                <option value="USD">USD — Dollar US</option>
              </select>
            </div>
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">RIB / Coordonnées bancaires</label>
              <textarea name="rib" defaultValue={orgModal !== 'new' ? orgModal?.rib : ''} className="input min-h-[120px] py-4 text-xs font-mono leading-relaxed" placeholder="Saisir le RIB complet pour les factures..." />
            </div>
          </div>
        </form>
      </SideDrawer>

      <SideDrawer
        isOpen={!!adminModal}
        onClose={() => setAdminModal(null)}
        title="Créer Profil Admin"
        subtitle="Accès propriétaire à l'établissement"
        footer={
          <DrawerActions form="admin-form" loading={saving} onCancel={() => setAdminModal(null)} confirmLabel="Créer le profil" />
        }
      >
        <form id="admin-form" onSubmit={handleCreateAdmin} className="space-y-6">
          <div className="p-5 rounded-2xl bg-brand-500/5 border border-brand-500/10 flex items-center gap-4 mb-2">
            <div className="w-12 h-12 rounded-xl bg-brand-500/10 flex items-center justify-center shrink-0">
               <Layers className="text-content-brand" size={24} />
            </div>
            <div>
              <p className="text-[10px] font-black text-content-muted uppercase tracking-widest">Établissement rattaché</p>
              <p className="text-sm font-bold text-content-primary">{adminModal?.name}</p>
            </div>
          </div>
          
          <div className="space-y-4">
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">Nom complet</label>
              <input name="full_name" required className="input h-12" placeholder="Prénom et Nom" />
            </div>
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">Email de connexion</label>
              <input name="email" type="email" required className="input h-12" placeholder="admin@exemple.com" />
            </div>
            <div>
              <label className="label text-[10px] uppercase font-bold tracking-widest text-content-muted">Mot de passe provisoire</label>
              <input name="password" type="password" required className="input h-12" placeholder="••••••••" minLength={8} />
              <p className="text-[10px] text-content-muted mt-2 italic">L'utilisateur pourra changer son mot de passe après sa première connexion.</p>
            </div>
          </div>
        </form>
      </SideDrawer>
    </div>
  );
}
