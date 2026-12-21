'use client';

import { useCallback, useEffect, useState } from 'react';
import { Banknote, Bike, Check, MapPin, Megaphone, MessageCircle, PackageCheck, Phone, RefreshCw, Smartphone, Store } from 'lucide-react';
import { Badge, Button, EmptyState, SkeletonCard, Tabs } from '@/components/ui';
import { useUrlTab } from '@/hooks/useUrlTab';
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
import { canRemindDeliveryCode, DeliveryCodeReminder } from '@/components/orders/DeliveryCodeReminder';
import { readCurrentPosition } from '@/lib/current-position';
import { handoverLocationChoice, setHandoverLocationChoice } from '@/lib/handover-location';
import { completeOrderPayment, getMyDeliveries, recordHandoverLocation } from '@services/supabase/orders';
import {
  announceDeliveryArrival, answerLivreurLinkRequest, claimOrderDelivery, getClaimableOrders, getMyDeliveriesAllShops,
  getClientLivreurRequests, getMyLivreurLinkRequests, getMyLivreurProfile, releaseOrderClaim, reportDeliveryFailed,
  respondClientLivreur, startOrderDelivery, type ClientLivreurRequest,
  type ClaimableOrder, type MyDelivery, type MyLivreurLinkRequest,
} from '@services/supabase/livreurs';
import type { Order } from '@pos-types';

/** Boutique où le compte est livreur (migration 230 / 231) */
type Shop = { id: string; name: string; currency: string };
/** Livraison, avec sa boutique (plusieurs boutiques : migration 231) */
type Delivery = MyDelivery;
/** Commande à prendre, avec sa boutique */
type Claimable = ClaimableOrder & { shop: Shop };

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
  const [orders, setOrders] = useState<Delivery[]>([]);
  const [claimable, setClaimable] = useState<Claimable[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  // Espèces à remettre, PAR boutique (jamais additionnées) ; vide : migration 219 absente
  const [cashByShop, setCashByShop] = useState<Record<string, number>>({});
  const [cashShop, setCashShop] = useState<Shop | null>(null);
  // Profil livreur ELM (migration 230) : code + boutiques où il livre
  const [myCode, setMyCode] = useState<string | null>(null);
  const [shops, setShops] = useState<Shop[]>([]);
  // Boutiques qui demandent à le rattacher (migration 231)
  const [linkRequests, setLinkRequests] = useState<MyLivreurLinkRequest[]>([]);
  // Clients qui l'ont choisi comme livreur (migration 232)
  const [clientRequests, setClientRequests] = useState<ClientLivreurRequest[]>([]);
  // Filtre par boutique (« all » : toutes), porté par l'URL
  const [shopFilter, setShopFilter] = useUrlTab<string>('all', () => ['all', ...shops.map((s) => s.id)], 'boutique');

  const load = useCallback(async (silent = false) => {
    if (!business?.id || !user?.id) return;
    if (!silent) setLoading(true);
    try {
      // Boutiques du livreur : profil ELM (230), sinon la boutique active seule
      const profile = await getMyLivreurProfile().catch(() => null);
      const active: Shop = { id: business.id, name: business.name, currency: business.currency ?? 'XOF' };
      const [all, requests, fromClients] = await Promise.all([
        // Migration 231 absente : null, lecture de la boutique active seule
        getMyDeliveriesAllShops(),
        getMyLivreurLinkRequests(),
        getClientLivreurRequests(),
      ]);
      const list: Shop[] = all && profile?.businesses.length
        ? profile.businesses.map((b) => ({ id: b.id, name: b.name, currency: b.currency ?? 'XOF' }))
        : [active];
      const mine: Delivery[] = all ?? (await getMyDeliveries(business.id, user.id))
        .map((o) => ({ ...o, business_name: active.name, currency: active.currency }));
      const [open, cash] = await Promise.all([
        // Migration 206 absente ou plus livreur de cette boutique : rien à prendre
        Promise.all(list.map((s) => getClaimableOrders(s.id)
          .then((rows) => rows.map((c) => ({ ...c, shop: s })))
          .catch(() => [] as Claimable[]))),
        Promise.all(list.map((s) => getLivreurCash(s.id, null)
          .then((c) => [s.id, c ? c.balance : null] as const)
          .catch(() => [s.id, null] as const))),
      ]);
      setMyCode(profile?.code ?? null);
      // Boutiques où il livre en invité (choisi par un client) : dans le filtre aussi
      const guestShops = mine
        .filter((o, i, rows) => !list.some((s) => s.id === o.business_id) && rows.findIndex((r) => r.business_id === o.business_id) === i)
        .map((o) => ({ id: o.business_id, name: o.business_name, currency: o.currency }));
      setShops([...list, ...guestShops]);
      setClientRequests(fromClients);
      setLinkRequests(requests);
      setOrders(mine);
      setClaimable(open.flat());
      setCashByShop(Object.fromEntries(cash.filter(([, b]) => b !== null)) as Record<string, number>);
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      if (!silent) setLoading(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [business?.id, user?.id]);

  async function answerRequest(r: MyLivreurLinkRequest, accept: boolean) {
    await act(r.id, () => answerLivreurLinkRequest(r.id, accept),
      accept ? `Vous livrez maintenant pour ${r.business_name}` : 'Demande refusée');
  }

  useEffect(() => { load(); }, [load]);

  // Les commandes à prendre ne passent pas par le temps réel (la RLS ne les montre
  // pas au livreur) : relues au retour sur la page et chaque minute
  useEffect(() => {
    const onVisible = () => { if (document.visibilityState === 'visible') load(true); };
    document.addEventListener('visibilitychange', onVisible);
    const tick = setInterval(() => { if (document.visibilityState === 'visible') load(true); }, 60_000);
    return () => { document.removeEventListener('visibilitychange', onVisible); clearInterval(tick); };
  }, [load]);

  // Nouvelle attribution / changement fait par la boutique : la liste se met à jour seule.
  // Temps réel de la boutique active seulement (RLS) : les autres boutiques suivent par
  // la relecture de chaque minute et au retour sur la page.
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

  // Livraison démarrée : rappel du code proposé pour cette commande
  const [toRemind, setToRemind] = useState<Delivery | null>(null);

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

  const fmtIn = (currency: string) => (n: number) => formatCurrency(n, currency);
  const multi   = shops.length > 1;
  const inShop  = (id: string) => shopFilter === 'all' || shopFilter === id;
  const shown   = orders.filter((o) => inShop(o.business_id));
  const active  = shown.filter((o) => o.delivery_status !== 'delivered');
  const done    = shown.filter((o) => o.delivery_status === 'delivered');
  const toClaim = claimable.filter((c) => inShop(c.shop.id));
  const cashShops = shops.filter((s) => inShop(s.id) && cashByShop[s.id] !== undefined
    // Une seule boutique : la carte reste visible même à 0 (détail des remises)
    && (cashByShop[s.id] !== 0 || !multi));

  return (
    <div className="h-full flex flex-col">
      {codeDialog}
      {failureDialog}
      {toRemind && (
        <DeliveryCodeReminder order={toRemind} shopName={toRemind.business_name} currency={toRemind.currency}
          onClose={() => setToRemind(null)} />
      )}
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

      {cashShop && (
        <LivreurCashDrawer key={cashShop.id} businessId={cashShop.id} currency={cashShop.currency} livreurId={null}
          onClose={() => setCashShop(null)} />
      )}

      <div className="flex-1 overflow-y-auto p-4 sm:p-6">
        {/* Boutiques qui veulent l'ajouter à leurs livreurs (migration 231) */}
        {linkRequests.map((r) => (
          <div key={r.id} className="card max-w-xl p-4 mb-3 space-y-3 border-brand-600">
            <div className="flex items-start gap-3">
              <Store className="w-5 h-5 text-content-brand shrink-0 mt-0.5" />
              <div className="min-w-0">
                <p className="font-semibold text-content-primary">{r.business_name} veut vous ajouter à ses livreurs</p>
                <p className="text-xs text-content-secondary">
                  {r.business_address ? `${r.business_address} · ` : ''}
                  En acceptant, vous verrez aussi ses livraisons ici. Votre argent reste compté boutique par boutique.
                </p>
              </div>
            </div>
            <div className="flex gap-2">
              <Button className="h-11 flex-1" loading={busy === r.id} onClick={() => answerRequest(r, true)}>Accepter</Button>
              <Button variant="ghost" className="h-11" disabled={busy === r.id} onClick={() => answerRequest(r, false)}>Refuser</Button>
            </div>
          </div>
        ))}

        {/* Clients qui l'ont choisi comme livreur (migration 232) */}
        {clientRequests.map((r) => (
          <div key={r.id} className="card max-w-xl p-4 mb-3 space-y-3">
            <div>
              <p className="font-semibold text-content-primary">
                🛵 {r.customer_name || 'Un client'} vous choisit pour livrer sa commande
              </p>
              <p className="text-xs text-content-secondary">
                À récupérer chez {r.business_name}{r.business_address ? ` (${r.business_address})` : ''}
                {r.delivery_address ? ` · à livrer : ${r.delivery_address}` : ''} · {r.item_count} article{r.item_count > 1 ? 's' : ''}
              </p>
              <p className="text-xs text-content-muted mt-1">
                Le client vous paie la livraison lui-même. {r.paid ? 'Commande déjà payée à la boutique.' : 'La boutique encaisse la commande avant de vous la confier.'}
              </p>
            </div>
            {r.raised ? (
              <div className="flex items-center gap-2">
                <p className="flex-1 text-sm text-status-success">✋ Vous êtes d&apos;accord : la boutique vous confiera la commande.</p>
                <Button variant="ghost" className="h-11" disabled={busy === r.id}
                  onClick={() => act(r.id, () => respondClientLivreur(r.id, false), 'Vous ne livrerez pas cette commande')}>
                  Annuler
                </Button>
              </div>
            ) : (
              <div className="flex gap-2">
                <Button className="h-11 flex-1" loading={busy === r.id}
                  onClick={() => act(r.id, () => respondClientLivreur(r.id, true), '✋ Noté : la boutique est prévenue')}>
                  ✋ Je livre
                </Button>
                <Button variant="ghost" className="h-11" disabled={busy === r.id}
                  onClick={() => act(r.id, () => respondClientLivreur(r.id, false), 'Demande refusée')}>
                  Refuser
                </Button>
              </div>
            )}
          </div>
        ))}

        {multi && (
          <Tabs
            className="max-w-xl mb-3"
            value={shopFilter}
            onChange={setShopFilter}
            tabs={[
              { id: 'all', label: 'Toutes' },
              ...shops.map((s) => ({ id: s.id, label: s.name })),
            ]}
          />
        )}

        {!loading && cashShops.map((s) => {
          const due = cashByShop[s.id];
          return (
            <button key={s.id} onClick={() => setCashShop(s)}
              className="card max-w-xl w-full p-4 mb-3 flex items-center gap-3 text-left min-h-[44px] hover:bg-surface-hover">
              <Banknote className="w-5 h-5 text-content-brand shrink-0" />
              <span className="flex-1 text-sm text-content-secondary">
                {due < 0 ? 'La boutique vous doit' : 'Espèces à remettre à la boutique'}
                {multi && <span className="block text-xs text-content-muted">{s.name}</span>}
              </span>
              <span className="font-bold text-content-primary">{fmtIn(s.currency)(Math.abs(due))}</span>
            </button>
          );
        })}
        {loading ? (
          <div className="max-w-xl space-y-3"><SkeletonCard /><SkeletonCard /></div>
        ) : active.length === 0 && done.length === 0 && toClaim.length === 0 ? (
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
              <DeliveryCard key={o.id} order={o} fmt={fmtIn(o.currency)} busy={busy === o.id}
                shopName={multi ? o.business_name : undefined}
                onArriving={() => announce(o)}
                onFailed={() => reportFailed(o)}
                onTell={toTell.includes(o.id)
                  ? () => triggerWhatsAppShare(o.customer_phone, arrivingMessage(o, o.business_name,
                    isDeliveryFeeToSet(o) ? 0 : getRemainingAmount(o), o.currency))
                  : undefined}
                onOut={() => act(o.id, async () => {
                  await startOrderDelivery(o.id);
                  if (canRemindDeliveryCode(o)) setToRemind(o);
                }, 'Livraison démarrée : le client est prévenu')}
                onCollect={(method) => act(o.id, () => completeOrderPayment({ orderId: o.id, method, amount: getRemainingAmount(o) }), 'Paiement encaissé')}
                onDelivered={() => user && act(o.id, () => deliverHere(o.id, user.id), 'Commande livrée ✓')}
              />
            ))}
            {toClaim.length > 0 && (
              <section className="pt-3 space-y-2" aria-labelledby="a-prendre">
                <h2 id="a-prendre" className="label">À prendre</h2>
                <p className="text-xs text-content-secondary">
                  Levez la main sur une commande que vous voulez livrer : la boutique vous la proposera en premier.
                  Au plus {toClaim[0].claim_limit} commandes en cours par boutique.
                </p>
                {toClaim.map((c) => (
                  <ClaimCard key={c.id} order={c} fmt={fmtIn(c.shop.currency)} busy={busy === c.id}
                    full={c.my_open_count >= c.claim_limit}
                    shopName={multi ? c.shop.name : undefined}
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
                      <p className="text-xs text-content-muted truncate">
                        {multi ? `${o.business_name} · ` : ''}{o.delivery_address}
                      </p>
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

function DeliveryCard({ order, fmt, busy, shopName, onOut, onArriving, onTell, onFailed, onCollect, onDelivered }: {
  order: Order;
  /** Plusieurs boutiques : celle de la commande */
  shopName?: string;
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
  // Frais de livraison pas encore fixés : encaissement refusé par le serveur (241)
  const feeToSet  = isDeliveryFeeToSet(order);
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
          {shopName && <p className="text-xs text-content-brand truncate">{shopName}</p>}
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

      {feeToSet && (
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
            <Button className="h-12" loading={busy} disabled={feeToSet} onClick={() => onCollect('cash')}>
              <Banknote className="w-4 h-4" /> Espèces
            </Button>
            <Button variant="secondary" className="h-12" disabled={busy || feeToSet} onClick={() => onCollect('mobile_money')}>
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

function ClaimCard({ order, fmt, busy, full, shopName, onClaim, onRelease }: {
  order: ClaimableOrder;
  shopName?: string;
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
        {shopName && <p className="text-xs text-content-brand truncate">{shopName}</p>}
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
          title={full ? `${order.claim_limit} commandes en cours dans cette boutique : terminez-en une d'abord` : 'Je m\'en charge une fois la commande prête'}>
          ✋
        </Button>
      )}
    </div>
  );
}
