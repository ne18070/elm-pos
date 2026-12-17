import React from 'react';
import {
  Search, X, RefreshCw, Wrench, Plus, Play,
  CheckCircle2, CreditCard, Printer, User,
  ChevronLeft, ChevronRight, UserRoundCheck, Coins, Star,
  Volume2, VolumeX, Loader2, LayoutGrid, List,
} from 'lucide-react';
import { useUrlTab } from '@/hooks/useUrlTab';
import { EmptyState, SkeletonCard, LoadingSkeleton } from '@/components/ui';
import { unlockAdminAudio, playConfirmTone } from '@/lib/admin-sound';
import { cn, formatCurrency } from '@/lib/utils';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { useCan } from '@/hooks/usePermission';
import { useCashSessionStore } from '@/store/cashSession';
import { toUserError } from '@/lib/user-error';
import { 
  updateServiceOrderStatus, notifyServiceOrderClient, ServiceOrderChangedError,
  type ServiceOrder, 
  type ServiceOrderStatus 
} from '@services/supabase/service-orders';
import { useServiceOrders, BOARD_ACTIVE_LIMIT, BOARD_PAID_LIMIT } from '../hooks/useServiceOrders';
import { StatusBadge, OTNumber } from './StatusBadge';
import { subjectTypeCfg } from '../constants';

function SubjectTypePill({ type }: { type: string | null | undefined }) {
  const cfg = subjectTypeCfg(type);
  return (
    <span className="inline-flex items-center gap-1 text-[10px] font-semibold px-2 py-0.5 rounded-full bg-surface-hover text-content-secondary border border-surface-border">
      {cfg.label}
    </span>
  );
}

const STATUS_TABS = [
  { key: 'all',      label: 'Tous'     },
  { key: 'attente',  label: 'Attente'  },
  { key: 'en_cours', label: 'En cours' },
  { key: 'termine',  label: 'Terminé'  },
  { key: 'paye',     label: 'Payé'     },
  { key: 'annule',   label: 'Annulé'   },
] as const;
type StatusKey = typeof STATUS_TABS[number]['key'];
const STATUS_KEYS = STATUS_TABS.map(t => t.key) as StatusKey[];

type View = 'tableau' | 'liste';

/** Colonnes du tableau de l'atelier (CLAUDE.md › Atelier : attente → en cours → terminé → payé). */
const BOARD_COLUMNS: { key: string; label: string; statuses: ServiceOrderStatus[]; tone: string }[] = [
  { key: 'attente',  label: 'En attente',             statuses: ['attente'],           tone: 'bg-status-warning' },
  { key: 'en_cours', label: 'En cours',               statuses: ['en_cours', 'pause'], tone: 'bg-status-info' },
  { key: 'termine',  label: 'Terminés · à encaisser', statuses: ['termine'],           tone: 'bg-status-success' },
  { key: 'paye',     label: 'Payés (récents)',        statuses: ['paye'],              tone: 'bg-content-muted' },
];

function OrdersMetrics({
  counts,
}: {
  counts: Record<ServiceOrderStatus | 'all', number>;
}) {
  const items = [
    { label: 'Attente', value: counts.attente ?? 0, icon: Wrench, color: 'text-status-warning', bg: 'bg-badge-warning' },
    { label: 'En cours', value: (counts.en_cours ?? 0) + (counts.pause ?? 0), icon: Play, color: 'text-status-info', bg: 'bg-badge-info' },
    { label: 'Terminés · à encaisser', value: counts.termine ?? 0, icon: CheckCircle2, color: 'text-status-success', bg: 'bg-badge-success' },
    { label: 'Payés', value: counts.paye ?? 0, icon: Coins, color: 'text-content-brand', bg: 'bg-badge-brand' },
  ];

  return (
    <div className="grid grid-cols-2 gap-2 px-4 pt-3 bg-surface-card md:grid-cols-4 md:px-6">
      {items.map(({ label, value, icon: Icon, color, bg }) => (
        <div key={label} className="rounded-xl border border-surface-border bg-surface-input px-3 py-2.5 flex items-center gap-2.5">
          <div className={cn('h-8 w-8 rounded-lg flex items-center justify-center shrink-0', bg, color)}>
            <Icon className="h-4 w-4" />
          </div>
          <div className="min-w-0">
            <p className="text-lg font-bold leading-tight text-content-primary">{value}</p>
            <p className="text-[11px] uppercase tracking-wide text-content-secondary truncate">{label}</p>
          </div>
        </div>
      ))}
    </div>
  );
}

export function ServiceOrdersTab({
  businessId,
  currency,
  onSelectOrder,
  onNewOrder,
  onPrintOrder,
  printingOrderId,
  refreshTrigger = 0,
  onStatusChange,
}: {
  businessId: string;
  currency: string;
  onSelectOrder: (order: ServiceOrder) => void;
  onNewOrder: () => void;
  onPrintOrder: (order: ServiceOrder, e: React.MouseEvent) => void;
  printingOrderId?: string | null;
  refreshTrigger?: number;
  onStatusChange?: () => void;
}) {
  const { user, business } = useAuthStore();
  const { session: cashSession } = useCashSessionStore();
  const can = useCan();
  const { success, error: notifError } = useNotificationStore();

  const canCreateOrder = can('create_service_order');
  const canUpdateStatus = can('update_service_status');
  const canCollectPayment = can('collect_service_payment');
  const canShareOrder = can('share_service_order');
  // Statut filtré et vue dans l'URL (?status=, ?vue=) : un lien vers
  // ?status=termine ouvre la liste filtrée.
  const [statusFilter, setStatusFilterState] = useUrlTab<StatusKey>('all', STATUS_KEYS, 'status');
  const [view, setView] = useUrlTab<View>('tableau', ['tableau', 'liste'], 'vue');
  const board = view === 'tableau' && statusFilter === 'all';
  function setStatusFilter(next: StatusKey) {
    setStatusFilterState(next);
    if (next !== 'all') setView('liste');
  }
  const [search, setSearch] = React.useState('');
  const [debouncedSearch, setDebouncedSearch] = React.useState('');
  const [dateFilter, setDateFilter] = React.useState('');
  const [page, setPage] = React.useState(1);
  const pageSize = 25;

  React.useEffect(() => {
    const id = window.setTimeout(() => setDebouncedSearch(search.trim()), 250);
    return () => window.clearTimeout(id);
  }, [search]);

  // Unlock AudioContext on first user gesture
  React.useEffect(() => {
    const unlock = () => unlockAdminAudio();
    window.addEventListener('click', unlock, { once: true });
    window.addEventListener('keydown', unlock, { once: true });
    return () => {
      window.removeEventListener('click', unlock);
      window.removeEventListener('keydown', unlock);
    };
  }, []);

  const {
    orders,
    totalCount,
    counts,
    loading,
    refresh,
    setOrders,
    soundEnabled,
    toggleSound,
  } = useServiceOrders({
    businessId,
    statusFilter,
    search: debouncedSearch,
    dateFilter,
    page,
    pageSize,
    refreshTrigger,
    board,
  });

  React.useEffect(() => { setPage(1); }, [businessId, dateFilter, statusFilter, debouncedSearch]);

  const totalPages = Math.max(1, Math.ceil(totalCount / pageSize));

  async function quickTransition(id: string, status: ServiceOrderStatus, e: React.MouseEvent) {
    e.stopPropagation();
    if (!canUpdateStatus) {
      notifError('Permission insuffisante');
      return;
    }
    try {
      await updateServiceOrderStatus(id, status, { userId: user?.id, userName: user?.full_name });
      const order = orders.find(o => o.id === id);
      setOrders(prev => prev.map(o => o.id === id ? { ...o, status } : o));
      onStatusChange?.();
      success('Statut mis à jour');
      // Push notification client (fire-and-forget)
      if (order) void notifyServiceOrderClient(id);
    } catch (err) {
      notifError(toUserError(err));
      if (err instanceof ServiceOrderChangedError) refresh();
    }
  }

  function renderCard(order: ServiceOrder) {
    const balance = order.total - order.paid_amount;
    return (
      <div key={order.id} onClick={() => onSelectOrder(order)}
        className="bg-surface-card rounded-2xl border border-surface-border hover:border-brand-500/30 hover:shadow-lg transition-all cursor-pointer overflow-hidden">
        <div className="p-4">
          <div className="flex items-start justify-between mb-2">
            <OTNumber n={order.order_number} />
            <div className="flex items-center gap-1.5">
              {order.is_credit && (
                <span className="text-[10px] font-bold px-1.5 py-0.5 rounded-full bg-blue-500/15 border border-blue-500/30 text-blue-700 dark:text-blue-400">Crédit</span>
              )}
              <StatusBadge status={order.status} />
            </div>
          </div>

          {order.subject_ref && (
            <div className="flex items-center gap-1.5 mb-0.5">
              {order.subject_type && <SubjectTypePill type={order.subject_type} />}
              <p className="text-base font-mono font-bold text-content-primary">{order.subject_ref}</p>
            </div>
          )}
          {order.subject_info && <p className="text-xs text-content-secondary mb-1">{order.subject_info}</p>}
          {order.client_name && (
            <p className="text-sm text-content-secondary flex items-center gap-1 mb-1"><User className="w-3 h-3" />{order.client_name}</p>
          )}
          {order.assigned_name && (
            <p className="text-xs text-content-muted flex items-center gap-1 mb-1">
              <UserRoundCheck className="w-3 h-3" />{order.assigned_name}
            </p>
          )}

          <div className="mt-2 space-y-0.5">
            {(order.items ?? []).slice(0, 3).map(item => (
              <p key={item.id} className="text-xs text-content-secondary truncate">· {item.name}{item.quantity > 1 ? ` ×${item.quantity}` : ''}</p>
            ))}
            {(order.items ?? []).length > 3 && <p className="text-xs text-content-secondary">+{(order.items ?? []).length - 3} autres…</p>}
          </div>

          <div className="mt-3 flex items-center justify-between">
            <div>
              <span className="text-base font-bold text-content-primary">{formatCurrency(order.total, currency)}</span>
              {balance > 0 && balance < order.total && (
                <span className="ml-2 text-xs text-status-error">reste {formatCurrency(balance, currency)}</span>
              )}
              {order.client_rating && (
                <div className="flex gap-0.5 mt-1">
                  {[1,2,3,4,5].map(s => (
                    <Star key={s} className={cn('w-3 h-3', s <= order.client_rating! ? 'text-yellow-400 fill-yellow-400' : 'text-surface-border')} />
                  ))}
                </div>
              )}
            </div>
            <span className="text-xs text-content-secondary">{new Date(order.created_at).toLocaleDateString('fr-FR')}</span>
          </div>
        </div>

        {/* Quick actions */}
        <div className="flex border-t border-surface-border divide-x divide-surface-border">
          {canUpdateStatus && order.status === 'attente' && (
            <button onClick={e => quickTransition(order.id, 'en_cours', e)}
              className="flex-1 flex items-center justify-center gap-1.5 min-h-11 py-2.5 text-xs font-semibold text-status-info hover:bg-badge-info transition-colors">
              <Play className="w-3.5 h-3.5" />Démarrer
            </button>
          )}
          {canUpdateStatus && order.status === 'en_cours' && (
            <button onClick={e => quickTransition(order.id, 'termine', e)}
              className="flex-1 flex items-center justify-center gap-1.5 min-h-11 py-2.5 text-xs font-semibold text-status-success hover:bg-badge-success transition-colors">
              <CheckCircle2 className="w-3.5 h-3.5" />Terminer
            </button>
          )}
          {canCollectPayment && order.status === 'termine' && (
            <button 
              onClick={e => { e.stopPropagation(); onSelectOrder(order); }}
              disabled={!cashSession}
              className="flex-1 flex items-center justify-center gap-1.5 min-h-11 py-2.5 text-xs font-semibold text-status-success hover:bg-badge-success transition-colors disabled:opacity-40 disabled:cursor-not-allowed"
              title={!cashSession ? 'Session de caisse fermée' : undefined}
            >
              <CreditCard className="w-3.5 h-3.5" />Encaisser
            </button>
          )}
          {(order.status === 'paye' || order.status === 'annule') && (
            <div className="flex-1" />
          )}
          {canShareOrder && (
          <button onClick={e => onPrintOrder(order, e)}
            disabled={printingOrderId === order.id}
            aria-label="Imprimer"
            className="min-w-11 px-4 flex items-center justify-center text-content-secondary hover:text-content-primary hover:bg-surface-hover transition-colors disabled:opacity-50">
            {printingOrderId === order.id
              ? <Loader2 className="w-3.5 h-3.5 animate-spin" />
              : <Printer className="w-3.5 h-3.5" />}
          </button>
          )}
        </div>
      </div>
    );
  }

  return (
    <>
      <OrdersMetrics counts={counts} />
      {/* Filters */}
      <div className="px-4 py-3 bg-surface-card border-b border-surface-border shrink-0 space-y-3 md:px-6">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
          <div className="relative flex-1">
            <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-content-secondary" />
            <input value={search} onChange={e => setSearch(e.target.value)} placeholder="Rechercher référence, client, prestation…"
              className="w-full pl-9 pr-4 py-2 rounded-xl bg-surface-input border border-surface-border text-content-primary text-sm" />
          </div>
          <input type="date" value={dateFilter} onChange={e => setDateFilter(e.target.value)}
            className="w-full px-3 py-2 rounded-xl bg-surface-input border border-surface-border text-content-primary text-sm sm:w-auto" />
          {dateFilter && (
            <button onClick={() => setDateFilter('')} aria-label="Effacer la date" className="min-w-11 min-h-11 flex items-center justify-center rounded-xl hover:bg-surface-hover text-content-secondary"><X className="w-4 h-4" /></button>
          )}
          <button onClick={refresh} className="min-w-11 min-h-11 flex items-center justify-center rounded-xl hover:bg-surface-hover text-content-secondary" title="Actualiser" aria-label="Actualiser"><RefreshCw className={cn("w-4 h-4", loading && "animate-spin")} /></button>
          <button
            onClick={() => {
              unlockAdminAudio();
              toggleSound();
              if (!soundEnabled) playConfirmTone();
            }}
            title={soundEnabled ? 'Désactiver le son' : 'Activer le son'}
            aria-label={soundEnabled ? 'Désactiver le son' : 'Activer le son'}
            className={cn('min-w-11 min-h-11 flex items-center justify-center rounded-xl hover:bg-surface-hover transition-colors', soundEnabled ? 'text-content-brand' : 'text-content-muted')}
          >
            {soundEnabled ? <Volume2 className="w-4 h-4" /> : <VolumeX className="w-4 h-4" />}
          </button>
        </div>
        <div className="flex items-center gap-2 overflow-x-auto pb-1">
          <div className="flex-none flex rounded-full bg-surface-hover p-0.5" role="group" aria-label="Affichage">
            {([['tableau', 'Tableau', LayoutGrid], ['liste', 'Liste', List]] as const).map(([v, label, Icon]) => {
              const active = v === 'tableau' ? board : !board;
              return (
                <button key={v} aria-pressed={active}
                  onClick={() => { setView(v); if (v === 'tableau') setStatusFilterState('all'); }}
                  className={cn('flex items-center gap-1.5 px-3 min-h-9 rounded-full text-xs font-semibold transition-colors',
                    active ? 'bg-surface-card text-content-primary shadow-sm' : 'text-content-secondary hover:text-content-primary')}>
                  <Icon className="w-3.5 h-3.5" />{label}
                </button>
              );
            })}
          </div>
          {!board && STATUS_TABS.map(({ key, label }) => (
            <button key={key} onClick={() => setStatusFilter(key)}
              className={cn('flex-none flex items-center gap-1.5 px-3 min-h-9 rounded-full text-xs font-semibold transition-colors', statusFilter === key
                ? 'bg-brand-500 text-white'
                : 'bg-surface-hover text-content-secondary hover:text-content-primary')}>
              {label}
              {(counts[key] ?? 0) > 0 && (
                <span className={cn('text-[10px] font-bold px-1.5 py-0.5 rounded-full', statusFilter === key ? 'bg-white/20 text-white' : 'bg-surface-border')}>
                  {counts[key]}
                </span>
              )}
            </button>
          ))}
        </div>
      </div>

      {/* Orders grid */}
      <div className="flex-1 overflow-y-auto p-4 md:p-6">
        {loading && orders.length === 0 ? (
          board ? (
            <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-4" aria-busy="true">
              {BOARD_COLUMNS.map(c => <SkeletonCard key={c.key} className="h-64" />)}
            </div>
          ) : (
            <LoadingSkeleton rows={6} />
          )
        ) : orders.length === 0 ? (
          <EmptyState
            icon={Wrench}
            title={search || dateFilter || statusFilter !== 'all' ? 'Aucun travail ne correspond' : 'Aucun travail pour le moment'}
            description={search || dateFilter || statusFilter !== 'all'
              ? 'Modifiez la recherche, la date ou le statut.'
              : 'Les travaux créés au comptoir et les demandes des clients apparaîtront ici.'}
            action={canCreateOrder ? (
              <button onClick={onNewOrder} className="btn-primary min-h-11 px-4 flex items-center gap-1.5">
                <Plus className="w-4 h-4" />Nouveau travail
              </button>
            ) : undefined}
          />
        ) : board ? (
          <>
          {/* Tableau de l'atelier : une colonne par étape, défilement horizontal sur téléphone */}
          <div className="flex gap-4 overflow-x-auto snap-x snap-mandatory pb-2 -mx-4 px-4 md:mx-0 md:px-0 xl:grid xl:grid-cols-4 xl:overflow-visible">
            {BOARD_COLUMNS.map(col => {
              const colOrders = orders.filter(o => col.statuses.includes(o.status));
              const total = col.statuses.reduce((s, st) => s + (counts[st] ?? 0), 0);
              return (
                <section key={col.key} aria-label={col.label}
                  className="snap-start shrink-0 w-[85vw] sm:w-80 xl:w-auto flex flex-col rounded-2xl bg-surface-hover/60 border border-surface-border">
                  <header className="flex items-center gap-2 px-3 py-2.5 border-b border-surface-border">
                    <span className={cn('w-2 h-2 rounded-full', col.tone)} />
                    <h3 className="text-sm font-semibold text-content-primary flex-1">{col.label}</h3>
                    <span className="text-xs font-bold text-content-secondary">{total}</span>
                  </header>
                  <div className="p-2 space-y-2 flex-1">
                    {colOrders.length === 0
                      ? <p className="text-xs text-content-muted text-center py-6">Aucun travail</p>
                      : colOrders.map(renderCard)}
                    {total > colOrders.length && (
                      <button onClick={() => setStatusFilter(col.statuses[0] as StatusKey)}
                        className="w-full min-h-11 rounded-xl text-xs font-semibold text-content-brand hover:bg-surface-card">
                        {col.key === 'paye'
                          ? `Voir les ${total} travaux payés`
                          : `${total - colOrders.length} autres — voir la liste`}
                      </button>
                    )}
                  </div>
                </section>
              );
            })}
          </div>
          {totalCount > BOARD_ACTIVE_LIMIT + BOARD_PAID_LIMIT && (
            <p className="mt-3 text-xs text-content-muted">Le tableau montre les {BOARD_ACTIVE_LIMIT} travaux en cours les plus récents.</p>
          )}
          </>
        ) : (
          <>
          <div className="space-y-3 md:hidden">
            {orders.map(renderCard)}
          </div>

          <div className="hidden md:block overflow-hidden rounded-lg border border-surface-border bg-surface-card">
            <div className="overflow-x-auto">
              <table className="min-w-full divide-y divide-surface-border text-sm">
                <thead className="bg-surface-hover text-xs font-semibold uppercase text-content-secondary">
                  <tr>
                    <th className="px-4 py-3 text-left">N°</th>
                    <th className="px-4 py-3 text-left">Date</th>
                    <th className="px-4 py-3 text-left">Client</th>
                    <th className="px-4 py-3 text-left">Référence</th>
                    <th className="px-4 py-3 text-left">Prestations</th>
                    <th className="px-4 py-3 text-left">Statut</th>
                    <th className="px-4 py-3 text-left">Avis</th>
                    <th className="px-4 py-3 text-right">Total</th>
                    <th className="px-4 py-3 text-right">Actions</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-surface-border">
                  {orders.map(order => {
                    const balance = order.total - order.paid_amount;
                    const items = order.items ?? [];
                    return (
                      <tr key={order.id} onClick={() => onSelectOrder(order)} className="cursor-pointer hover:bg-surface-hover/70">
                        <td className="whitespace-nowrap px-4 py-3"><OTNumber n={order.order_number} /></td>
                        <td className="whitespace-nowrap px-4 py-3 text-content-secondary">{new Date(order.created_at).toLocaleDateString('fr-FR')}</td>
                        <td className="px-4 py-3">
                          <div className="max-w-[180px] truncate font-medium text-content-primary">{order.client_name || '-'}</div>
                          {order.client_phone && <div className="text-xs text-content-secondary">{order.client_phone}</div>}
                        </td>
                        <td className="px-4 py-3">
                          <div className="flex items-center gap-1.5">
                            {order.subject_type && <SubjectTypePill type={order.subject_type} />}
                            <span className="max-w-[160px] truncate font-mono font-semibold text-content-primary">{order.subject_ref || '-'}</span>
                          </div>
                          {order.subject_info && <div className="mt-0.5 max-w-[220px] truncate text-xs text-content-secondary">{order.subject_info}</div>}
                        </td>
                        <td className="px-4 py-3">
                          <div className="max-w-[260px] truncate text-content-primary">
                            {items.length ? items.slice(0, 2).map(i => i.name).join(', ') : '-'}
                            {items.length > 2 ? ` +${items.length - 2}` : ''}
                          </div>
                        </td>
                        <td className="whitespace-nowrap px-4 py-3">
                          <div className="flex items-center gap-1.5">
                            {order.is_credit && (
                              <span className="text-[10px] font-bold px-1.5 py-0.5 rounded-full bg-blue-500/15 border border-blue-500/30 text-blue-700 dark:text-blue-400">Crédit</span>
                            )}
                            <StatusBadge status={order.status} />
                          </div>
                        </td>
                        <td className="whitespace-nowrap px-4 py-3">
                          {order.client_rating ? (
                            <div className="flex gap-0.5">
                              {[1,2,3,4,5].map(s => (
                                <Star key={s} className={cn('w-3.5 h-3.5', s <= order.client_rating! ? 'text-yellow-400 fill-yellow-400' : 'text-surface-border')} />
                              ))}
                            </div>
                          ) : <span className="text-content-muted text-xs">—</span>}
                        </td>
                        <td className="whitespace-nowrap px-4 py-3 text-right">
                          <div className="font-bold text-content-primary">{formatCurrency(order.total, currency)}</div>
                          {balance > 0 && balance < order.total && <div className="text-xs text-status-error">reste {formatCurrency(balance, currency)}</div>}
                        </td>
                        <td className="whitespace-nowrap px-4 py-3">
                          <div className="flex items-center justify-end gap-1">
                            {canUpdateStatus && order.status === 'attente' && (
                              <button onClick={e => quickTransition(order.id, 'en_cours', e)}
                                className="inline-flex items-center gap-1 rounded-lg px-2 py-1.5 text-xs font-semibold text-status-info hover:bg-badge-info">
                                <Play className="h-3.5 w-3.5" />Démarrer
                              </button>
                            )}
                            {canUpdateStatus && order.status === 'en_cours' && (
                              <button onClick={e => quickTransition(order.id, 'termine', e)}
                                className="inline-flex items-center gap-1 rounded-lg px-2 py-1.5 text-xs font-semibold text-status-success hover:bg-badge-success">
                                <CheckCircle2 className="h-3.5 w-3.5" />Terminer
                              </button>
                            )}
                            {canCollectPayment && order.status === 'termine' && (
                              <button 
                                onClick={e => { e.stopPropagation(); onSelectOrder(order); }}
                                disabled={!cashSession}
                                className="inline-flex items-center gap-1 rounded-lg px-2 py-1.5 text-xs font-semibold text-status-success hover:bg-badge-success disabled:opacity-40 disabled:cursor-not-allowed"
                                title={!cashSession ? 'Session de caisse fermée' : undefined}
                              >
                                <CreditCard className="h-3.5 w-3.5" />Encaisser
                              </button>
                            )}
                            {canShareOrder && (
                              <button onClick={e => onPrintOrder(order, e)}
                                disabled={printingOrderId === order.id}
                                className="rounded-lg p-2 text-content-secondary hover:bg-surface-hover hover:text-content-primary disabled:opacity-50"
                                title="Imprimer">
                                {printingOrderId === order.id
                                  ? <Loader2 className="h-4 w-4 animate-spin" />
                                  : <Printer className="h-4 w-4" />}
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
          </div>

          <div className="flex flex-col gap-3 text-sm text-content-secondary sm:flex-row sm:items-center sm:justify-between mt-4">
            <span>
              {totalCount === 0 ? '0 résultat' : `${(page - 1) * pageSize + 1}-${Math.min(page * pageSize, totalCount)} sur ${totalCount}`}
            </span>
            <div className="flex items-center justify-between gap-2 sm:justify-end">
              <button onClick={() => setPage(p => Math.max(1, p - 1))} disabled={page <= 1}
                className="inline-flex items-center gap-1 rounded-lg border border-surface-border px-3 py-2 font-medium disabled:opacity-40 hover:bg-surface-hover transition-colors">
                <ChevronLeft className="h-4 w-4" />Précédent
              </button>
              <span className="min-w-[100px] text-center">Page {page} / {totalPages}</span>
              <button onClick={() => setPage(p => Math.min(totalPages, p + 1))} disabled={page >= totalPages}
                className="inline-flex items-center gap-1 rounded-lg border border-surface-border px-3 py-2 font-medium disabled:opacity-40 hover:bg-surface-hover transition-colors">
                Suivant<ChevronRight className="h-4 w-4" />
              </button>
            </div>
          </div>
          </>
        )}
      </div>
    </>
  );
}
