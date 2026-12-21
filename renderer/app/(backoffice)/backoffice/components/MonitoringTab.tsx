'use client';

import { useState, useMemo } from 'react';
import {
  RefreshCw, AlertTriangle, TrendingUp, Users, Store, Clock, Package, ShoppingCart,
} from 'lucide-react';
import { LoadingSkeleton } from '@/components/ui';
import { getBusinessMonitoring, type BusinessMonitorRow } from '@services/supabase/monitoring';
import { getAppModules, getBusinessTypesWithModules, type AppModule, type BusinessTypeWithModules } from '@services/supabase/business-config';
import { deleteAccount } from '@services/supabase/subscriptions';
import { subscriptionStatus, type SubscriptionStatus } from '@domain/subscription.service';
import { cn } from '@/lib/utils';
import { useAdminLoad } from '@/hooks/useAdminLoad';
import { LoadError } from './LoadError';
import { DeleteStructureModal } from './DeleteStructureModal';
import { findDuplicatedSlugs } from './SlugBadge';
import { BusinessConfigModal } from './monitoring/BusinessConfigModal';
import { OwnerRow } from './monitoring/OwnerRow';
import { groupByOwner, groupExpiry, type OwnerGroup } from './monitoring/owner-groups';

function StatCard({ icon: Icon, label, value, sub, color = 'text-content-brand' }:
  { icon: React.ElementType; label: string; value: number; sub?: string; color?: string }) {
  return (
    <div className="card p-4 flex items-center gap-4">
      <div className={`p-3 rounded-xl bg-surface-input ${color}`}>
        <Icon className="w-5 h-5" />
      </div>
      <div>
        <p className="text-2xl font-bold text-content-primary">{value}</p>
        <p className="text-xs text-content-secondary">{label}</p>
        {sub && <p className="text-xs text-content-muted">{sub}</p>}
      </div>
    </div>
  );
}

export function MonitoringTab() {
  const [rows, setRows]           = useState<BusinessMonitorRow[]>([]);
  const [allModules, setModules]  = useState<AppModule[]>([]);
  const [allTypes, setTypes]      = useState<BusinessTypeWithModules[]>([]);
  const [search, setSearch]       = useState('');
  const [filter, setFilter]       = useState<'all' | 'active' | 'trial' | 'expired' | 'expiring'>('all');
  const [configModal, setConfigModal]   = useState<BusinessMonitorRow | null>(null);
  const [deleteModal, setDeleteModal]   = useState<OwnerGroup | null>(null);

  const { loading, failed, refreshing, reload } = useAdminLoad(async () => {
    const [data, mods, types] = await Promise.all([
      getBusinessMonitoring(),
      getAppModules(),
      getBusinessTypesWithModules(),
    ]);
    setRows(data);
    setModules(mods);
    setTypes(types);
  });

  const duplicatedSlugs = useMemo(() => findDuplicatedSlugs(rows), [rows]);

  // -- Stats -----------------------------------------------------------------
  const groups     = groupByOwner(rows);
  const countBy    = (status: SubscriptionStatus) => rows.filter((r) => subscriptionStatus(r) === status).length;
  const active     = countBy('active');
  const trial      = countBy('trial');
  const expired    = countBy('expired');
  const expiring   = groups.filter((g) => groupExpiry(g).expiringSoon).length;
  const orders30d     = rows.reduce((s, r) => s + r.orders_30d, 0);
  const totalProducts = rows.reduce((s, r) => s + r.products_count, 0);
  const totalOrders   = rows.reduce((s, r) => s + r.orders_total, 0);

  // -- Filter groups ----------------------------------------------------------
  const filteredGroups = groups.filter((g) => {
    const { status, expiringSoon } = groupExpiry(g);
    if (filter === 'expiring' ? !expiringSoon : filter !== 'all' && status !== filter) return false;

    if (!search) return true;
    const q = search.toLowerCase();
    return (
      (g.owner_name  ?? '').toLowerCase().includes(q) ||
      (g.owner_email ?? '').toLowerCase().includes(q) ||
      g.businesses.some((b) => b.business_name.toLowerCase().includes(q))
    );
  });

  if (failed) return <LoadError onRetry={reload} retrying={refreshing} />;
  if (loading) return <LoadingSkeleton rows={6} />;

  return (
    <div className="space-y-5">
      {/* Header */}
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 className="text-lg font-semibold text-content-primary">
          Monitoring - {groups.length} compte{groups.length !== 1 ? 's' : ''} · {rows.length} établissement{rows.length !== 1 ? 's' : ''}
        </h2>
        <button onClick={reload} disabled={refreshing}
          className="btn-secondary flex items-center gap-2 text-sm disabled:opacity-50">
          <RefreshCw className={cn('w-4 h-4', refreshing && 'animate-spin')} />
          Actualiser
        </button>
      </div>

      {/* Stat cards */}
      <div className="grid grid-cols-2 md:grid-cols-4 gap-3">
        <StatCard icon={Store}         label="Établissements"  value={rows.length}  color="text-content-brand" />
        <StatCard icon={Users}         label="Actifs"          value={active}       color="text-status-success" />
        <StatCard icon={Clock}         label="Essai"           value={trial}        color="text-status-warning" />
        <StatCard icon={AlertTriangle} label="Expirés"         value={expired}      color="text-status-error"
          sub={expiring > 0 ? `⚠ ${expiring} expirent bientôt` : undefined} />
      </div>
      <div className="grid grid-cols-2 md:grid-cols-3 gap-3">
        <StatCard icon={TrendingUp}   label="Commandes (30j)"   value={orders30d}     color="text-status-purple" />
        <StatCard icon={ShoppingCart} label="Commandes (total)"  value={totalOrders}   color="text-status-info" />
        <StatCard icon={Package}      label="Produits actifs"    value={totalProducts} color="text-status-orange" />
      </div>

      {/* Filters + search */}
      <div className="flex flex-wrap items-center gap-3">
        <input
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          placeholder="Rechercher un propriétaire ou établissement…"
          className="input flex-1 min-w-[200px] text-sm"
        />
        <div className="flex flex-wrap gap-1 bg-surface-input rounded-lg p-1">
          {(['all', 'active', 'trial', 'expired', 'expiring'] as const).map((f) => (
            <button key={f} onClick={() => setFilter(f)}
              className={cn('px-3 py-1.5 rounded-md text-xs font-medium transition-all',
                filter === f ? 'bg-brand-600 text-white' : 'text-content-secondary hover:text-content-primary')}>
              {f === 'all' ? 'Tous' : f === 'active' ? 'Actifs' : f === 'trial' ? 'Essai'
                : f === 'expired' ? 'Expirés' : '⚠ Expirent bientôt'}
            </button>
          ))}
        </div>
      </div>

      {/* Owner groups */}
      {filteredGroups.length === 0 ? (
        <p className="text-center text-content-muted py-12">
          {groups.length === 0 ? 'Aucun compte client pour le moment.' : 'Aucun compte ne correspond à cette recherche ou à ce filtre.'}
        </p>
      ) : (
        <div className="space-y-2">
          {filteredGroups.map((group) => (
            <OwnerRow
              key={group.owner_id ?? group.businesses[0].business_id}
              group={group}
              onConfigClick={setConfigModal}
              onDeleteClick={setDeleteModal}
              duplicatedSlugs={duplicatedSlugs}
            />
          ))}
        </div>
      )}

      {/* Delete modal */}
      {deleteModal && (
        <DeleteStructureModal
          title="Supprimer l'organisation"
          name={`le compte de ${deleteModal.owner_name ?? deleteModal.owner_email ?? 'cet utilisateur'}`}
          businesses={deleteModal.businesses.map((b) => ({ id: b.business_id, name: b.business_name }))}
          onDelete={async () => {
            const ownerId = deleteModal.owner_id;
            if (!ownerId) throw new Error('Établissement sans propriétaire : supprimez-le depuis « Organisations ».');
            await deleteAccount(ownerId);
            setRows((prev) => prev.filter((r) => r.owner_id !== ownerId));
          }}
          onClose={() => setDeleteModal(null)}
        />
      )}

      {/* Config modal */}
      {configModal && (
        <BusinessConfigModal
          row={configModal}
          allTypes={allTypes}
          allModules={allModules}
          onClose={() => setConfigModal(null)}
          onSaved={(businessId, types, features, publicSlug) => {
            setRows((prev) => prev.map((r) =>
              r.business_id === businessId ? { ...r, business_types: types, features, public_slug: publicSlug } : r
            ));
          }}
        />
      )}
    </div>
  );
}
