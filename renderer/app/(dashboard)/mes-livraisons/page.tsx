'use client';

import { useCallback, useEffect, useState } from 'react';
import { Banknote, Bike, Check, MapPin, Megaphone, MessageCircle, PackageCheck, Phone, RefreshCw, Smartphone } from 'lucide-react';
import { Badge, Button, EmptyState, SkeletonCard } from '@/components/ui';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import { formatCurrency } from '@/lib/utils';
import { supabase } from '@/lib/supabase';
import { getPaidAmount, getRemainingAmount } from '@/lib/order-payment';
import { deliveryFailedText, deliveryStatusBadge, isCashOnDelivery, isDeliveryFailed, isDeliveryFeeToSet } from '@/lib/order-delivery';
import { arrivingMessage } from '@/lib/delivery-share';
import { triggerWhatsAppShare } from '@/lib/whatsapp-direct';
import { LivreurCashDrawer } from '@/components/livreurs/LivreurCashDrawer';
import { getLivreurCash } from '@services/supabase/livreur-cash';
import { useDeliveryCode } from '@/components/orders/useDeliveryCode';
import { useDeliveryFailure } from '@/components/orders/useDeliveryFailure';
import { readCurrentPosition } from '@/lib/current-position';
import { handoverLocationChoice, setHandoverLocationChoice } from '@/lib/handover-location';
import { completeOrderPayment, getMyDeliveries, recordHandoverLocation } from '@services/supabase/orders';
import {
  announceDeliveryArrival, claimOrderDelivery, getClaimableOrders, getMyLivreurProfile, releaseOrderClaim, reportDeliveryFailed,
  startOrderDelivery, type ClaimableOrder,
} from '@services/supabase/livreurs';
import type { Order } from '@pos-types';

/**
 * Espace du compte livreur (migration 204) : ses commandes attribuées.
 * « À livrer » (le livreur part, En cours de livraison) → (paiement à la livraison) Encaisser → Livrée.
 *
 * « À prendre » (migration 206) : commandes à livrer pas encore attribuées, avec une
 * seule action, ✋ « Je m'en charge » — 3 commandes en cours au plus (mains levées +
 * attribuées, tant qu'elles ne sont pas « Payée · Livrée »).
 */
export default function MesLivraisonsPage() {
  const { business, user } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const [orders, setOrders] = useState<Order[]>([]);
  const [claimable, setClaimable] = useState<ClaimableOrder[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  // Espèces à remettre à la boutique ; null : migration 219 absente
  const [cashDue, setCashDue] = useState<number | null>(null);
  const [showCash, setShowCash] = useState(false);
  // Code livreur ELM (migration 230) : à donner aux boutiques et aux clients
  const [myCode, setMyCode] = useState<string | null>(null);
  useEffect(() => { getMyLivreurProfile().then((p) => setMyCode(p?.code ?? null)).catch(() => {}); }, [user?.id]);

  const load = useCallback(async (silent = false) => {
    if (!business?.id || !user?.id) return;
    if (!silent) setLoading(true);
    try {
      const [mine, open, cash] = await Promise.all([
        getMyDeliveries(business.id, user.id),
        // Migration 206 absente : la section « À prendre » reste vide
        getClaimableOrders(business.id).catch(() => [] as ClaimableOrder[]),
        getLivreurCash(business.id, null).catch(() => null),
      ]);
      setOrders(mine);
      setClaimable(open);
      setCashDue(cash ? cash.balance : null);
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      if (!silent) setLoading(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [business?.id, user?.id]);

  useEffect(() => { load(); }, [load]);

  // Les commandes à prendre ne passent pas par le temps réel (la RLS ne les montre
  // pas au livreur) : relues au retour sur la page et chaque minute
  useEffect(() => {
    const onVisible = () => { if (document.visibilityState === 'visible') load(true); };
    document.addEventListener('visibilitychange', onVisible);
    const tick = setInterval(() => { if (document.visibilityState === 'visible') load(true); }, 60_000);
    return () => { document.removeEventListener('visibilitychange', onVisible); clearInterval(tick); };
  }, [load]);

  // Nouvelle attribution / changement fait par la boutique : la liste se met à jour seule
  useEffect(() => {
    if (!business?.id) return;
    const channel = supabase
      .channel(`my-deliveries:${business.id}`)
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'orders', filter: `business_id=eq.${business.id}` }, () => { load(true); })
      .subscribe();
    return () => { supabase.removeChannel(channel); };
  }, [business?.id, load]);

  const { deliver, codeDialog } = useDeliveryCode();
  const { askFailure, failureDialog } = useDeliveryFailure();
  // « J'arrive » à un client sans l'appli : le bouton devient « Prévenir par WhatsApp »
  const [toTell, setToTell] = useState<string[]>([]);

  async function announce(order: Order) {
    await act(order.id, async () => {
      if (await announceDeliveryArrival(order.id)) return;
      if (!order.customer_phone) throw new Error('Ce client n’a ni l’appli ni numéro : il ne peut pas être prévenu.');
      setToTell((ids) => [...ids, order.id]);
      return false;
    }, 'Le client est prévenu');
  }

  async function reportFailed(order: Order) {
    const failure = await askFailure();
    if (!failure) return;
    await act(order.id, () => reportDeliveryFailed(order.id, failure.reason, failure.note),
      'Signalé : la boutique et le client sont prévenus');
  }

  // Position enregistrée à « Livrée » (migration 215) : choix du livreur, null = pas
  // encore demandé, undefined = pas encore lu
  const [recordLocation, setRecordLocation] = useState<boolean | null | undefined>(undefined);
  const [locating, setLocating] = useState(false);
  useEffect(() => { if (user?.id) setRecordLocation(handoverLocationChoice(user.id)); }, [user?.id]);

  async function chooseLocation(on: boolean) {
    if (!user) return;
    if (on) {
      // Le navigateur demande l'autorisation maintenant, pas devant le client
      setLocating(true);
      const position = await readCurrentPosition();
      setLocating(false);
      if (!position) {
        notifError('Position introuvable. Activez la localisation et autorisez-la pour ce site, puis réessayez.');
        return;
      }
      success('Activé : votre position est enregistrée à « Livrée » seulement');
    }
    setHandoverLocationChoice(user.id, on);
    setRecordLocation(on);
  }

  // Position lue au moment du clic, pendant la saisie du code, et envoyée une fois la
  // commande livrée, sans faire attendre le livreur
  async function deliverHere(orderId: string, userId: string): Promise<boolean> {
    const position = recordLocation ? readCurrentPosition() : null;
    const delivered = await deliver(orderId, userId);
    if (delivered) void position?.then((p) => (p ? recordHandoverLocation(orderId, p) : undefined));
    return delivered;
  }

  // fn renvoie false si l'action a été abandonnée (code du client non saisi)
  async function act(orderId: string, fn: () => Promise<void | boolean>, message: string) {
    setBusy(orderId);
    try {
      if ((await fn()) === false) return;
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
  const openCount  = claimable[0]?.my_open_count ?? 0;
  const claimLimit = claimable[0]?.claim_limit ?? 3;
  const full       = openCount >= claimLimit;

  return (
    <div className="h-full flex flex-col">
      {codeDialog}
      {failureDialog}
      <div className="px-4 sm:px-6 py-4 border-b border-surface-border flex items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-bold text-content-primary">Mes livraisons</h1>
          <p className="text-xs text-content-secondary">
            {active.length} à livrer{done.length ? ` · ${done.length} livrée${done.length > 1 ? 's' : ''} (24 h)` : ''}
          </p>
          {myCode && (
            <p className="text-xs text-content-secondary mt-0.5">
              Mon code livreur ELM : <span className="font-mono font-semibold text-content-primary select-all">{myCode}</span>
            </p>
          )}
        </div>
        <button onClick={() => load()} aria-label="Actualiser"
          className="h-11 w-11 flex items-center justify-center rounded-xl text-content-secondary hover:text-content-primary hover:bg-surface-hover">
          <RefreshCw className="w-5 h-5" />
        </button>
      </div>

      {showCash && business && (
        <LivreurCashDrawer businessId={business.id} currency={business.currency ?? 'XOF'} livreurId={null}
          onClose={() => setShowCash(false)} />
      )}

      <div className="flex-1 overflow-y-auto p-4 sm:p-6">
        {!loading && cashDue !== null && (
          <button onClick={() => setShowCash(true)}
            className="card max-w-xl w-full p-4 mb-3 flex items-center gap-3 text-left min-h-[44px] hover:bg-surface-hover">
            <Banknote className="w-5 h-5 text-content-brand shrink-0" />
            <span className="flex-1 text-sm text-content-secondary">{cashDue < 0 ? 'La boutique vous doit' : 'Espèces à remettre à la boutique'}</span>
            <span className="font-bold text-content-primary">{fmt(Math.abs(cashDue))}</span>
          </button>
        )}
        {loading ? (
          <div className="max-w-xl space-y-3"><SkeletonCard /><SkeletonCard /></div>
        ) : active.length === 0 && done.length === 0 && claimable.length === 0 ? (
          <EmptyState
            icon={Bike}
            title="Aucune livraison attribuée"
            description="Les commandes que la boutique vous attribue apparaissent ici, avec l'adresse et le montant à encaisser."
          />
        ) : (
          <div className="max-w-xl space-y-3">
            {recordLocation === null && active.length > 0 && (
              <div className="card p-4 space-y-3">
                <div>
                  <p className="font-semibold text-content-primary">Montrez que vous étiez sur place</p>
                  <p className="text-sm text-content-secondary">
                    Votre position est enregistrée au moment où vous touchez « Livrée », jamais pendant le
                    trajet. La boutique et ELM la voient : elle vous aide si un client dit n&apos;avoir rien reçu.
                  </p>
                </div>
                <div className="flex gap-2">
                  <Button className="h-11 flex-1" loading={locating} onClick={() => chooseLocation(true)}>Activer</Button>
                  <Button variant="ghost" className="h-11" disabled={locating} onClick={() => chooseLocation(false)}>Non merci</Button>
                </div>
              </div>
            )}
            {active.map((o) => (
              <DeliveryCard key={o.id} order={o} fmt={fmt} busy={busy === o.id}
                onArriving={() => announce(o)}
                onFailed={() => reportFailed(o)}
                onTell={toTell.includes(o.id)
                  ? () => triggerWhatsAppShare(o.customer_phone, arrivingMessage(o, business?.name ?? '',
                    isDeliveryFeeToSet(o) ? 0 : getRemainingAmount(o), business?.currency))
                  : undefined}
                onOut={() => act(o.id, () => startOrderDelivery(o.id), 'Livraison démarrée : le client est prévenu')}
                onCollect={(method) => act(o.id, () => completeOrderPayment({ orderId: o.id, method, amount: getRemainingAmount(o) }), 'Paiement encaissé')}
                onDelivered={() => user && act(o.id, () => deliverHere(o.id, user.id), 'Commande livrée ✓')}
              />
            ))}
            {claimable.length > 0 && (
              <section className="pt-3 space-y-2" aria-labelledby="a-prendre">
                <div className="flex items-baseline justify-between gap-3">
                  <h2 id="a-prendre" className="label">À prendre</h2>
                  <span className={`text-xs tabular-nums ${full ? 'text-status-warning' : 'text-content-muted'}`}>
                    ✋ {openCount}/{claimLimit} en cours
                  </span>
                </div>
                <p className="text-xs text-content-secondary">
                  {full
                    ? `Vous avez ${claimLimit} commandes en cours : terminez-en une (payée et livrée) pour en prendre une autre.`
                    : 'Levez la main sur une commande que vous voulez livrer : la boutique vous la proposera en premier.'}
                </p>
                {claimable.map((c) => (
                  <ClaimCard key={c.id} order={c} fmt={fmt} busy={busy === c.id} full={full}
                    onClaim={() => act(c.id, () => claimOrderDelivery(c.id), '✋ Noté : la boutique vous l\'attribuera une fois prête')}
                    onRelease={() => act(c.id, () => releaseOrderClaim(c.id), 'Main baissée')}
                  />
                ))}
              </section>
            )}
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
            {recordLocation != null && (
              <Button variant="ghost" className="w-full min-h-[44px]" loading={locating}
                onClick={() => chooseLocation(!recordLocation)}>
                {recordLocation ? 'Ne plus enregistrer ma position à « Livrée »' : 'Enregistrer ma position à « Livrée »'}
              </Button>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

function DeliveryCard({ order, fmt, busy, onOut, onArriving, onTell, onFailed, onCollect, onDelivered }: {
  order: Order;
  fmt: (n: number) => string;
  busy: boolean;
  onOut: () => void;
  onArriving: () => void;
  /** Client sans l'appli : ouvre WhatsApp, message prêt */
  onTell?: () => void;
  onFailed: () => void;
  onCollect: (method: 'cash' | 'mobile_money') => void;
  onDelivered: () => void;
}) {
  const remaining = getRemainingAmount(order);
  const paid      = remaining <= 0.01;
  const onTheWay  = order.delivery_status === 'out_for_delivery';
  const badge     = deliveryStatusBadge(order);
  const failed    = isDeliveryFailed(order);
  const failure   = deliveryFailedText(order);
  const address   = order.delivery_address?.trim() || order.delivery_location?.address || '';
  const mapsUrl   = order.delivery_location
    ? `https://www.google.com/maps/search/?api=1&query=${order.delivery_location.latitude},${order.delivery_location.longitude}`
    : address ? `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(address)}` : null;
  const phone     = order.customer_phone?.replace(/[^\d+]/g, '') ?? '';
  const phone2    = order.customer_phone2?.replace(/[^\d+]/g, '') ?? '';

  return (
    <div className="card p-4 space-y-3">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="font-semibold text-content-primary truncate">{order.customer_name || 'Client'}</p>
          <p className="text-xs text-content-muted font-mono">#{order.id.slice(0, 8).toUpperCase()}</p>
        </div>
        {badge && <Badge tone={badge.tone}>{badge.label}</Badge>}
      </div>

      {/* Utile aussi au livreur suivant : ce qui a bloqué la dernière fois */}
      {failure && (
        <p className="text-sm text-content-primary">
          {failed
            ? `${failure}. La boutique voit avec le client : ne repartez qu'une fois d'accord avec elle.`
            : `Tentative précédente : ${failure}`}
        </p>
      )}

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

      {isDeliveryFeeToSet(order) && (
        <p className="text-sm text-status-warning">
          Frais de livraison pas encore fixés : appelez la boutique avant d&apos;encaisser.
        </p>
      )}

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

      {phone2 && (
        <a href={`tel:${phone2}`} className="btn-secondary h-11 flex items-center justify-center gap-1.5 text-xs">
          <Phone className="w-4 h-4" /> 2ᵉ numéro : {order.customer_phone2}
        </a>
      )}

      {onTheWay && order.delivery_failed_at !== undefined && (
        <div className="grid grid-cols-2 gap-2">
          {order.delivery_arriving_at ? (
            <Button variant="secondary" className="h-11" disabled><Check className="w-4 h-4" /> Client prévenu</Button>
          ) : onTell ? (
            <Button variant="secondary" className="h-11" onClick={onTell}><MessageCircle className="w-4 h-4" /> WhatsApp : j&apos;arrive</Button>
          ) : (
            <Button variant="secondary" className="h-11" disabled={busy} onClick={onArriving}><Megaphone className="w-4 h-4" /> J&apos;arrive</Button>
          )}
          <Button variant="ghost" className="h-11" disabled={busy} onClick={onFailed}>Non livrée</Button>
        </div>
      )}

      {/* Étape suivante */}
      {!onTheWay ? (
        <Button className="w-full h-12" loading={busy} onClick={onOut}>
          <Bike className="w-4 h-4" /> {failed ? 'Repartir chez le client' : 'À livrer'}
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

function ClaimCard({ order, fmt, busy, full, onClaim, onRelease }: {
  order: ClaimableOrder;
  fmt: (n: number) => string;
  busy: boolean;
  full: boolean;
  onClaim: () => void;
  onRelease: () => void;
}) {
  // Même étape que la boutique (onlineOrderStatus) : payée pas encore préparée
  // = « Payée · à préparer », jamais « Nouvelle »
  const stage = order.delivery_status === 'picking'
    ? 'En préparation'
    : order.status === 'paid' ? 'Payée · à préparer' : 'Nouvelle';
  return (
    <div className={`card p-3 flex items-center gap-3 ${order.claimed_by_other ? 'opacity-60' : ''}`}>
      <div className="min-w-0 flex-1">
        <p className="text-sm font-semibold text-content-primary truncate">{order.customer_name || 'Client'}</p>
        {order.delivery_address && <p className="text-xs text-content-secondary truncate">{order.delivery_address}</p>}
        <p className="text-xs text-content-muted">
          {order.item_count} article{order.item_count > 1 ? 's' : ''} · {fmt(order.total)}
          {order.cash_on_delivery ? ' · à encaisser' : ''} · {stage}
        </p>
      </div>
      {order.claimed_by_me ? (
        <Button variant="secondary" className="h-11 shrink-0" loading={busy} onClick={onRelease}
          aria-label="Baisser la main">
          ✋ Pris · annuler
        </Button>
      ) : order.claimed_by_other ? (
        <Badge tone="neutral">Déjà pris</Badge>
      ) : (
        <Button className="h-11 min-w-[44px] shrink-0 text-lg" loading={busy} disabled={full}
          onClick={onClaim} aria-label="Je m'en charge"
          title={full ? '3 commandes en cours : terminez-en une d\'abord' : 'Je m\'en charge une fois la commande prête'}>
          ✋
        </Button>
      )}
    </div>
  );
}
