'use client';

import { useEffect, useState, useCallback } from 'react';
import { useUrlTab } from '@/hooks/useUrlTab';
import { Package, Truck, Clock, CheckCircle, Loader2, RefreshCcw, Phone, MapPin } from 'lucide-react';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { getTakeawayOrders, markOrderReady, confirmOrderDelivery } from '@services/supabase/orders';
import { Button, EmptyState } from '@/components/ui';
import { toUserError } from '@/lib/user-error';
import { formatCurrency } from '@/lib/utils';
import { cn } from '@/lib/utils';
import type { Order } from '@pos-types';
import { LoadingSkeleton } from '@/components/ui';

type Channel = 'emporter' | 'livraison';
type Step = 'pending' | 'ready' | 'done';

/** Étape de la commande. `order.status` n'y entre pas : c'est celui du paiement. */
function stepOf(order: Order): Step {
  if (order.delivery_status === 'delivered') return 'done';
  // Confiée à un livreur depuis « Suivi Livraisons » : forcément prête
  if (order.ready_at || order.delivery_status === 'assigned' || order.delivery_status === 'out_for_delivery') return 'ready';
  return 'pending';
}

function startOfToday(): Date {
  const d = new Date();
  d.setHours(0, 0, 0, 0);
  return d;
}

function isFromYesterday(order: Order): boolean {
  return new Date(order.created_at) < startOfToday();
}

const STEP_LABELS: Record<Step, string> = {
  pending: 'En préparation',
  ready:   'Prêt',
  done:    'Terminé',
};

const STEP_COLORS: Record<Step, string> = {
  pending: 'text-status-warning bg-badge-warning border-status-warning',
  ready:   'text-status-success bg-badge-success border-status-success',
  done:    'text-content-secondary bg-surface-input border-surface-border',
};

function nextLabel(order: Order, step: Step): string {
  if (step === 'pending') return 'Marquer prêt';
  return order.order_channel === 'livraison' ? 'Marquer livré' : 'Marquer récupéré';
}

export default function CommandesEmporterPage() {
  const { business, user } = useAuthStore();
  const { error: notifError } = useNotificationStore();
  const [orders, setOrders]   = useState<Order[]>([]);
  const [loading, setLoading] = useState(true);
  const [failed, setFailed]   = useState(false);
  const [tab, setTab]         = useUrlTab<'all' | Channel>('all', ['all', 'emporter', 'livraison'], 'canal');
  const [updating, setUpdating] = useState<string | null>(null);

  const fmt = (v: number) => formatCurrency(v, business?.currency ?? 'XOF');

  const load = useCallback(async () => {
    if (!business?.id) return;
    try {
      setOrders(await getTakeawayOrders(business.id, startOfToday()));
      setFailed(false);
    } catch {
      setFailed(true);
    } finally {
      setLoading(false);
    }
  }, [business?.id]);

  useEffect(() => {
    setLoading(true);
    setOrders([]);
    load();
    // Vente faite ou commande avancée sur un autre poste
    window.addEventListener('elm-pos:orders:changed', load);
    return () => window.removeEventListener('elm-pos:orders:changed', load);
  }, [load]);

  async function advance(order: Order) {
    if (!user) return;
    setUpdating(order.id);
    try {
      if (stepOf(order) === 'pending') await markOrderReady(order.id);
      else await confirmOrderDelivery(order.id, user.id);
    } catch (err) {
      notifError(toUserError(err));
    }
    // Relue même après un refus : elle a pu être annulée ou remise sur un autre poste
    await load();
    setUpdating(null);
  }

  const displayed = orders.filter(o => tab === 'all' || o.order_channel === tab);
  const pendingCount = orders.filter(o => stepOf(o) === 'pending').length;
  const readyCount   = orders.filter(o => stepOf(o) === 'ready').length;
  const yesterdayCount = orders.filter(isFromYesterday).length;
  const todayCount     = orders.length - yesterdayCount;

  return (
    <div className="p-6 space-y-6 max-w-4xl mx-auto">
      {/* Header */}
      <div className="flex items-center justify-between">
        <div>
          <h1 className="text-2xl font-black text-content-primary">À emporter & Livraison</h1>
          <p className="text-xs font-bold text-content-muted uppercase tracking-widest mt-0.5">
            Aujourd'hui · {todayCount} commande{todayCount !== 1 ? 's' : ''}
            {yesterdayCount > 0 && ` + ${yesterdayCount} d'hier`}
          </p>
        </div>
        <button onClick={load} aria-label="Actualiser" className="p-2 rounded-xl bg-surface-card border border-surface-border text-content-muted hover:text-content-primary transition-colors">
          <RefreshCcw className="w-4 h-4" />
        </button>
      </div>

      {/* Compteurs */}
      <div className="grid grid-cols-2 gap-3">
        <div className="bg-badge-warning border border-status-warning rounded-2xl p-4 text-center">
          <p className="text-3xl font-black text-status-warning">{pendingCount}</p>
          <p className="text-xs font-bold text-status-warning uppercase tracking-wider">En préparation</p>
        </div>
        <div className="bg-badge-success border border-status-success rounded-2xl p-4 text-center">
          <p className="text-3xl font-black text-status-success">{readyCount}</p>
          <p className="text-xs font-bold text-status-success uppercase tracking-wider">Prêts</p>
        </div>
      </div>

      {/* Tabs */}
      <div className="flex gap-2 bg-surface-card rounded-2xl p-1 border border-surface-border">
        {([
          { key: 'all',      label: 'Tous'       },
          { key: 'emporter', label: 'À emporter' },
          { key: 'livraison',label: 'Livraison'  },
        ] as const).map(({ key, label }) => (
          <button
            key={key}
            onClick={() => setTab(key)}
            className={cn(
              'flex-1 py-2 rounded-xl text-xs font-black uppercase tracking-widest transition-all',
              tab === key ? 'bg-brand-500 text-white shadow-sm' : 'text-content-muted'
            )}
          >
            {label}
          </button>
        ))}
      </div>

      {failed && (
        <div role="alert" className="flex items-center justify-between gap-3 rounded-2xl bg-badge-error border border-status-error p-4">
          <p className="text-sm text-status-error">
            Impossible de charger les commandes{orders.length > 0 && ' : cette liste n’est peut-être plus à jour'}. Vérifiez la connexion.
          </p>
          <Button variant="secondary" size="sm" onClick={load}>Réessayer</Button>
        </div>
      )}

      {/* Liste */}
      {loading ? (
        <LoadingSkeleton variant="list" />
      ) : displayed.length === 0 ? (
        !failed && (
          <EmptyState
            icon={Package}
            title="Aucune commande aujourd'hui"
            description="Les ventes faites en caisse avec « Emporter » ou « Livraison » apparaissent ici."
          />
        )
      ) : (
        <div className="space-y-3">
          {displayed.map(order => {
            const step = stepOf(order);
            return (
              <div key={order.id} className="bg-surface-card rounded-2xl border border-surface-border p-4 space-y-3">
                {/* Top row */}
                <div className="flex items-start justify-between gap-3">
                  <div className="flex items-center gap-2">
                    {order.order_channel === 'livraison'
                      ? <Truck className="w-4 h-4 text-brand-400 shrink-0" />
                      : <Package className="w-4 h-4 text-content-muted shrink-0" />}
                    <div>
                      <p className="text-sm font-black text-content-primary">
                        {order.customer_name || 'Client anonyme'}
                      </p>
                      <p className="text-[10px] font-bold text-content-muted uppercase tracking-wide flex items-center gap-1">
                        <Clock className="w-2.5 h-2.5" />
                        {isFromYesterday(order) && 'Hier '}
                        {new Date(order.created_at).toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' })}
                        {` · #${order.id.slice(0, 8).toUpperCase()}`}
                      </p>
                    </div>
                  </div>
                  <span className={cn('text-[10px] font-black uppercase tracking-wider px-2 py-1 rounded-lg border', STEP_COLORS[step])}>
                    {STEP_LABELS[step]}
                  </span>
                </div>

                {/* Items */}
                <div className="bg-surface-input rounded-xl p-3 space-y-1">
                  {(order.items ?? []).map(item => (
                    <div key={item.id} className="flex justify-between text-xs">
                      <span className="text-content-secondary">{item.quantity}× {item.name}</span>
                      <span className="text-content-primary font-medium">{fmt(item.price * item.quantity)}</span>
                    </div>
                  ))}
                  <div className="flex justify-between text-sm font-black text-content-primary pt-1 border-t border-surface-border">
                    <span>Total</span>
                    <span className="text-content-brand">{fmt(order.total)}</span>
                  </div>
                </div>

                {/* Contact / adresse */}
                {(order.customer_phone || order.delivery_address) && (
                  <div className="space-y-1">
                    {order.customer_phone && (
                      <a href={`tel:${order.customer_phone}`} className="flex items-center gap-1.5 text-xs text-content-secondary hover:text-content-brand transition-colors">
                        <Phone className="w-3 h-3" /> {order.customer_phone}
                      </a>
                    )}
                    {order.delivery_address && (
                      <p className="flex items-center gap-1.5 text-xs text-content-secondary">
                        <MapPin className="w-3 h-3 shrink-0" /> {order.delivery_address}
                      </p>
                    )}
                  </div>
                )}

                {/* Action */}
                {step !== 'done' && (
                  <button
                    onClick={() => advance(order)}
                    disabled={updating === order.id}
                    className={cn(
                      'w-full h-11 rounded-xl text-xs font-black uppercase tracking-widest flex items-center justify-center gap-2 transition-colors',
                      step === 'pending'
                        ? 'bg-status-warning/10 border border-status-warning text-status-warning hover:bg-status-warning/20'
                        : 'bg-badge-success border border-status-success text-status-success hover:bg-status-success/20'
                    )}
                  >
                    {updating === order.id
                      ? <Loader2 className="w-3.5 h-3.5 animate-spin" />
                      : <CheckCircle className="w-3.5 h-3.5" />}
                    {nextLabel(order, step)}
                  </button>
                )}
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}
