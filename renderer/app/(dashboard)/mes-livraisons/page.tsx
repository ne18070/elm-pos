'use client';

import { useCallback, useEffect, useState } from 'react';
import { Banknote, Bike, MapPin, MessageCircle, PackageCheck, Phone, RefreshCw, Smartphone } from 'lucide-react';
import { Badge, Button, EmptyState, SkeletonCard } from '@/components/ui';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import { formatCurrency } from '@/lib/utils';
import { supabase } from '@/lib/supabase';
import { getPaidAmount, getRemainingAmount } from '@/lib/order-payment';
import { deliveryStatusBadge, isCashOnDelivery } from '@/lib/order-delivery';
import { completeOrderPayment, confirmOrderDelivery, getMyDeliveries } from '@services/supabase/orders';
import { startOrderDelivery } from '@services/supabase/livreurs';
import type { Order } from '@pos-types';

/**
 * Espace du compte livreur (migration 204) : ses commandes attribuées.
 * Démarrer la livraison → (paiement à la livraison) Encaisser → Livrée.
 */
export default function MesLivraisonsPage() {
  const { business, user } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const [orders, setOrders] = useState<Order[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(async (silent = false) => {
    if (!business?.id || !user?.id) return;
    if (!silent) setLoading(true);
    try {
      setOrders(await getMyDeliveries(business.id, user.id));
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      if (!silent) setLoading(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [business?.id, user?.id]);

  useEffect(() => { load(); }, [load]);

  // Nouvelle attribution / changement fait par la boutique : la liste se met à jour seule
  useEffect(() => {
    if (!business?.id) return;
    const channel = supabase
      .channel(`my-deliveries:${business.id}`)
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'orders', filter: `business_id=eq.${business.id}` }, () => { load(true); })
      .subscribe();
    return () => { supabase.removeChannel(channel); };
  }, [business?.id, load]);

  async function act(orderId: string, fn: () => Promise<void>, message: string) {
    setBusy(orderId);
    try {
      await fn();
      success(message);
      await load(true);
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setBusy(null);
    }
  }

  const fmt = (n: number) => formatCurrency(n, business?.currency ?? 'XOF');
  const active = orders.filter((o) => o.delivery_status !== 'delivered');
  const done   = orders.filter((o) => o.delivery_status === 'delivered');

  return (
    <div className="h-full flex flex-col">
      <div className="px-4 sm:px-6 py-4 border-b border-surface-border flex items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-bold text-content-primary">Mes livraisons</h1>
          <p className="text-xs text-content-secondary">
            {active.length} à livrer{done.length ? ` · ${done.length} livrée${done.length > 1 ? 's' : ''} (24 h)` : ''}
          </p>
        </div>
        <button onClick={() => load()} aria-label="Actualiser"
          className="h-11 w-11 flex items-center justify-center rounded-xl text-content-secondary hover:text-content-primary hover:bg-surface-hover">
          <RefreshCw className="w-5 h-5" />
        </button>
      </div>

      <div className="flex-1 overflow-y-auto p-4 sm:p-6">
        {loading ? (
          <div className="max-w-xl space-y-3"><SkeletonCard /><SkeletonCard /></div>
        ) : active.length === 0 && done.length === 0 ? (
          <EmptyState
            icon={Bike}
            title="Aucune livraison attribuée"
            description="Les commandes que la boutique vous attribue apparaissent ici, avec l'adresse et le montant à encaisser."
          />
        ) : (
          <div className="max-w-xl space-y-3">
            {active.map((o) => (
              <DeliveryCard key={o.id} order={o} fmt={fmt} busy={busy === o.id}
                onOut={() => act(o.id, () => startOrderDelivery(o.id), 'Livraison démarrée : le client est prévenu')}
                onCollect={(method) => act(o.id, () => completeOrderPayment({ orderId: o.id, method, amount: getRemainingAmount(o) }), 'Paiement encaissé')}
                onDelivered={() => user && act(o.id, () => confirmOrderDelivery(o.id, user.id), 'Commande livrée ✓')}
              />
            ))}
            {done.length > 0 && (
              <>
                <p className="label pt-3">Livrées (24 h)</p>
                {done.map((o) => (
                  <div key={o.id} className="card p-3 flex items-center justify-between gap-3 opacity-80">
                    <div className="min-w-0">
                      <p className="text-sm font-medium text-content-primary truncate">{o.customer_name || `#${o.id.slice(0, 8).toUpperCase()}`}</p>
                      <p className="text-xs text-content-muted truncate">{o.delivery_address}</p>
                    </div>
                    <Badge tone="success">Livrée</Badge>
                  </div>
                ))}
              </>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

function DeliveryCard({ order, fmt, busy, onOut, onCollect, onDelivered }: {
  order: Order;
  fmt: (n: number) => string;
  busy: boolean;
  onOut: () => void;
  onCollect: (method: 'cash' | 'mobile_money') => void;
  onDelivered: () => void;
}) {
  const remaining = getRemainingAmount(order);
  const paid      = remaining <= 0.01;
  const onTheWay  = order.delivery_status === 'out_for_delivery';
  const badge     = deliveryStatusBadge(order);
  const address   = order.delivery_address?.trim() || order.delivery_location?.address || '';
  const mapsUrl   = order.delivery_location
    ? `https://www.google.com/maps/search/?api=1&query=${order.delivery_location.latitude},${order.delivery_location.longitude}`
    : address ? `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(address)}` : null;
  const phone     = order.customer_phone?.replace(/[^\d+]/g, '') ?? '';

  return (
    <div className="card p-4 space-y-3">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="font-semibold text-content-primary truncate">{order.customer_name || 'Client'}</p>
          <p className="text-xs text-content-muted font-mono">#{order.id.slice(0, 8).toUpperCase()}</p>
        </div>
        {badge && <Badge tone={badge.tone}>{badge.label}</Badge>}
      </div>

      {address && (
        <div className="flex items-start gap-2 text-sm text-content-primary">
          <MapPin className="w-4 h-4 text-content-brand shrink-0 mt-0.5" />
          <span className="break-words">{address}</span>
        </div>
      )}
      {order.notes && <p className="text-xs text-content-secondary italic">Note : {order.notes}</p>}

      <div className="text-xs text-content-secondary">
        {(order.items ?? []).map((i) => `${i.quantity} × ${i.name}`).join(' · ')}
      </div>

      <div className="flex items-center justify-between rounded-xl bg-surface-input px-3 py-2">
        <span className="text-sm text-content-secondary">{paid ? 'Déjà payée' : isCashOnDelivery(order) ? 'À encaisser à la livraison' : 'Reste à encaisser'}</span>
        <span className={`font-bold ${paid ? 'text-status-success' : 'text-status-warning'}`}>
          {fmt(paid ? getPaidAmount(order) : remaining)}
        </span>
      </div>

      {/* Contact & itinéraire : un tap */}
      <div className="grid grid-cols-3 gap-2">
        {phone ? (
          <a href={`tel:${phone}`} className="btn-secondary h-11 flex items-center justify-center gap-1.5 text-xs"><Phone className="w-4 h-4" /> Appeler</a>
        ) : <span />}
        {phone ? (
          <a href={`https://wa.me/${phone.replace(/^\+/, '')}`} target="_blank" rel="noreferrer" className="btn-secondary h-11 flex items-center justify-center gap-1.5 text-xs"><MessageCircle className="w-4 h-4" /> WhatsApp</a>
        ) : <span />}
        {mapsUrl ? (
          <a href={mapsUrl} target="_blank" rel="noreferrer" className="btn-secondary h-11 flex items-center justify-center gap-1.5 text-xs"><MapPin className="w-4 h-4" /> Itinéraire</a>
        ) : <span />}
      </div>

      {/* Étape suivante */}
      {!onTheWay ? (
        <Button className="w-full h-12" loading={busy} onClick={onOut}>
          <Bike className="w-4 h-4" /> Démarrer la livraison
        </Button>
      ) : !paid ? (
        <div className="space-y-1.5">
          <p className="text-xs text-content-secondary">Encaisser {fmt(remaining)} :</p>
          <div className="grid grid-cols-2 gap-2">
            <Button className="h-12" loading={busy} onClick={() => onCollect('cash')}>
              <Banknote className="w-4 h-4" /> Espèces
            </Button>
            <Button variant="secondary" className="h-12" disabled={busy} onClick={() => onCollect('mobile_money')}>
              <Smartphone className="w-4 h-4" /> Mobile Money
            </Button>
          </div>
        </div>
      ) : (
        <Button className="w-full h-12" loading={busy} onClick={onDelivered}>
          <PackageCheck className="w-4 h-4" /> Marquer livrée
        </Button>
      )}
    </div>
  );
}
