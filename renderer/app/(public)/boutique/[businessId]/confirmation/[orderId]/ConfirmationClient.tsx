'use client';

import { useCallback, useState, useEffect } from 'react';
import { boutiquePath, useBoutiqueParams } from '@/lib/boutique-routes';
import {
  CheckCircle2, Truck, Store, MessageCircle, Loader2, AlertCircle,
  ArrowLeft, Clock, XCircle, WifiOff,
} from 'lucide-react';
import { getBoutiqueOrder, getBoutiqueInfo, type BoutiqueOrderDetail, type BoutiqueInfo } from '@services/supabase/boutique';
import { formatCurrency } from '@/lib/utils';
import { clientOrderStatus } from '@/lib/order-delivery';
import { getClientProblem, type ClientProblemState } from '@services/supabase/order-problems';
import { ClientOrderProblem } from '@/components/orders/ClientOrderProblem';
import { PaymentCard } from '@/components/boutique/PaymentCard';
import { Badge, Button, Skeleton } from '@/components/ui';
import { readLivreurInvite, sendLivreurInvite, type LivreurInvite } from '@/lib/delivery-share';
import { forgetSentOrder, readSentOrder, wasAlreadySent, type SentOrder } from '@/lib/order-request';

/**
 * Confirmation, puis suivi : le client garde cette page. Ce que ce navigateur vient
 * d'envoyer s'affiche tout de suite, comment régler en premier ; le détail enregistré par la
 * boutique s'y ajoute. La commande EST envoyée : une coupure réseau ne remplace jamais cette
 * page par une erreur (même principe que `ConfirmationScreen` de l'appli).
 */
export default function ConfirmationPage() {
  const { businessId, orderToken: token } = useBoutiqueParams();

  const [order,   setOrder]   = useState<BoutiqueOrderDetail | null>(null);
  const [info,    setInfo]    = useState<BoutiqueInfo | null>(null);
  const [loading, setLoading] = useState(true);
  /** Aucune commande avec ce jeton */
  const [missing, setMissing] = useState(false);
  /** Commande envoyée depuis cet onglet, connue sans réseau */
  const [sent, setSent] = useState<SentOrder | null>(() => (token ? readSentOrder(token) : null));
  // Livreur sans l'appli choisi au checkout (migration 233) : invitation à lui envoyer
  const [invite,  setInvite]  = useState<LivreurInvite | null>(null);
  // Déjà reçue puis modifiée avant d'être renvoyée (migration 255)
  const [alreadySent, setAlreadySent] = useState(false);

  useEffect(() => {
    if (!token) return;
    setSent(readSentOrder(token));
    setInvite(readLivreurInvite(token));
    setAlreadySent(wasAlreadySent(token));
  }, [token]);

  // Problème signalé par le client (migration 251) ; illisible : rien n'est affiché
  const [problem, setProblem] = useState<ClientProblemState | null>(null);
  const loadProblem = useCallback(() => {
    if (token) getClientProblem(token).then(setProblem).catch(() => {});
  }, [token]);

  const load = useCallback(async () => {
    if (!token || !businessId) { setMissing(true); setLoading(false); return; }
    try {
      const [o, b] = await Promise.all([getBoutiqueOrder(token), getBoutiqueInfo(businessId)]);
      if (b) setInfo(b);
      if (o) {
        setOrder(o);
        // Payée ou annulée ensuite : rouvrir la page sans réseau ne doit pas redire « À régler »
        forgetSentOrder(token);
      }
      setMissing(!o);
      loadProblem();
    } catch {
      // Ce qui est affiché reste ; sinon « Réessayer »
    } finally {
      setLoading(false);
    }
  }, [token, businessId, loadProblem]);

  useEffect(() => { load(); }, [load]);

  // Page gardée ouverte, rouverte, ou réseau revenu : statut, code et problème du moment
  useEffect(() => {
    const refresh = () => { if (document.visibilityState === 'visible') load(); };
    document.addEventListener('visibilitychange', refresh);
    window.addEventListener('online', refresh);
    return () => {
      document.removeEventListener('visibilitychange', refresh);
      window.removeEventListener('online', refresh);
    };
  }, [load]);

  const retry = () => { setLoading(true); load(); };

  if (loading && !order && !sent) {
    return (
      <div data-theme="light" className="min-h-screen bg-slate-50 flex items-center justify-center">
        <Loader2 className="w-10 h-10 animate-spin text-brand-600" />
      </div>
    );
  }

  if (!order && !sent) {
    return (
      <div data-theme="light" className="min-h-screen bg-slate-50 flex items-center justify-center p-6">
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-8 text-center max-w-sm w-full space-y-4">
          <AlertCircle className="w-12 h-12 text-status-error mx-auto" />
          <p className="font-semibold text-slate-800">
            {missing ? 'Commande introuvable ou lien invalide.' : 'Impossible de charger votre commande. Vérifiez votre connexion.'}
          </p>
          {!missing && <Button onClick={retry} className="w-full min-h-[44px]">Réessayer</Button>}
          <a
            href={boutiquePath(businessId ?? '')}
            className="block w-full py-3 rounded-xl border border-slate-200 text-slate-700 font-semibold text-sm hover:bg-slate-50 transition-colors text-center"
          >
            Retour à la boutique
          </a>
        </div>
      </div>
    );
  }

  const currency     = info?.currency ?? sent?.currency ?? 'XOF';
  const shopName     = info?.name ?? sent?.shop_name ?? 'La boutique';
  const isDelivery   = (order ?? sent)?.delivery_type === 'delivery';
  const payment      = (order ?? sent)?.payment_method;
  const prepaid      = isDelivery && !!(order ?? sent)?.own_livreur;
  const isClosed     = order?.status === 'cancelled' || order?.status === 'refunded';
  const isHandedOver = !isClosed && order?.delivery_status === 'delivered';
  const toPay        = !order || order.status === 'pending';
  // La consigne dit de contacter la boutique pour savoir où payer
  const contactToPay = toPay && prepaid && payment !== 'lien_paiement';
  const headline = order?.status === 'cancelled'
    ? { title: 'Commande annulée', text: 'Cette commande ne sera pas préparée. Pour toute question, contactez la boutique.' }
    : order?.status === 'refunded'
      ? { title: 'Commande remboursée', text: 'La boutique indique vous avoir remboursé.' }
      : isHandedOver
        ? { title: isDelivery ? 'Commande livrée' : 'Commande retirée', text: 'Merci pour votre achat.' }
        : { title: 'Commande reçue !', text: `${shopName} a bien reçu votre commande. Gardez cette page : elle vous dit où elle en est.` };

  const contact = info?.phone && (
    <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 flex items-center justify-between gap-4">
      <div>
        <p className="font-semibold text-slate-800 text-sm">Une question ?</p>
        <p className="text-xs text-content-secondary mt-0.5">Contactez {info.name} directement</p>
      </div>
      <a
        href={`https://wa.me/${info.phone.replace(/[^0-9]/g, '')}`}
        target="_blank"
        rel="noopener noreferrer"
        className="flex items-center gap-2 bg-green-600 hover:bg-green-500 text-white px-4 py-2.5 rounded-xl text-sm font-semibold transition-colors shrink-0"
      >
        <MessageCircle className="w-4 h-4" />
        WhatsApp
      </a>
    </div>
  );

  return (
    <div data-theme="light" className="min-h-screen bg-slate-50 pb-16">

      {/* Header */}
      <header className="bg-white border-b border-slate-100 shadow-sm sticky top-0 z-10 pt-[env(safe-area-inset-top)]">
        <div className="max-w-lg mx-auto px-4 py-4 flex items-center gap-3">
          <a
            href={boutiquePath(businessId ?? '')}
            className="p-2 rounded-full hover:bg-slate-100 transition-colors"
          >
            <ArrowLeft className="w-5 h-5 text-content-muted" />
          </a>
          <h1 className="font-bold text-slate-900">Confirmation de commande</h1>
        </div>
      </header>

      <main className="max-w-lg mx-auto px-4 py-6 space-y-4">

        {/* Succès */}
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 text-center space-y-2">
          <div className={`w-14 h-14 rounded-full flex items-center justify-center mx-auto border-4 ${
            isClosed ? 'bg-slate-50 border-slate-100' : 'bg-green-50 border-green-100'}`}>
            {isClosed
              ? <XCircle className="w-8 h-8 text-content-muted" />
              : <CheckCircle2 className="w-8 h-8 text-status-success" />}
          </div>
          <div>
            <h2 className="font-black text-xl text-slate-900">{headline.title}</h2>
            <p className="text-content-muted text-sm mt-1">{headline.text}</p>
          </div>
        </div>

        {alreadySent && (
          <div className="bg-amber-50 border border-amber-200 rounded-2xl p-5 flex gap-3 text-sm text-amber-900">
            <AlertCircle className="w-5 h-5 shrink-0" />
            <p>
              Votre premier envoi était bien arrivé : voici la commande que la boutique a reçue. Vos changements
              faits ensuite n&apos;y sont pas. Pour la modifier, contactez la boutique.
            </p>
          </div>
        )}

        {/* Comment régler, en premier et sans attendre le détail */}
        {toPay && (
          <PaymentCard
            currency={currency}
            order={{
              total: (order ?? sent)!.total, isDelivery, payment, ownLivreur: prepaid,
              feePending: !!order?.delivery_fee_pending,
            }}
          />
        )}
        {contactToPay && contact}

        {isDelivery && invite && (
          <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-3">
            <h3 className="font-semibold text-slate-700 text-sm">
              Prévenez {invite.name || 'votre livreur'}
            </h3>
            <p className="text-sm text-content-muted">
              Il installe l&apos;application ELM Boutique et se connecte avec son numéro : votre commande
              l&apos;attend 7 jours.
            </p>
            <button
              type="button"
              onClick={() => sendLivreurInvite(invite)}
              className="w-full min-h-[44px] flex items-center justify-center gap-2 rounded-xl bg-brand-600 hover:bg-brand-700 text-white text-sm font-semibold"
            >
              <MessageCircle className="w-4 h-4" />
              Inviter {invite.name || 'mon livreur'} sur WhatsApp
            </button>
          </div>
        )}

        {!order && (loading ? (
          <div role="status" className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-3">
            <span className="sr-only">Chargement du détail…</span>
            {['w-1/3', 'w-full', 'w-2/3'].map((w) => <Skeleton key={w} className={`h-4 bg-slate-200 ${w}`} />)}
          </div>
        ) : (
          <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-3">
            <p className="flex gap-3 text-sm text-slate-700">
              <WifiOff className="w-5 h-5 shrink-0 text-slate-500" />
              <span>
                Le détail de la commande n&apos;a pas pu être chargé. Vérifiez votre connexion, puis réessayez
                {isDelivery ? ' pour voir votre code de livraison' : ''}.
              </span>
            </p>
            <Button variant="secondary" onClick={retry} className="w-full min-h-[44px]">Réessayer</Button>
          </div>
        ))}

        {isDelivery && order?.delivery_code && (
          <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 text-center space-y-2">
            <h3 className="font-semibold text-slate-700 text-sm">Votre code de livraison</h3>
            <p className="text-4xl font-black text-brand-600 tracking-[0.3em] pl-[0.3em]"
              aria-label={order.delivery_code.split('').join(' ')}>
              {order.delivery_code}
            </p>
            <p className="text-sm text-content-muted">
              Donnez-le au livreur seulement quand vous avez votre commande en main. Gardez cette page pour le retrouver.
            </p>
          </div>
        )}

        {order && (<>
        {/* Infos client */}
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-3">
          <h3 className="font-semibold text-slate-700 text-sm flex items-center gap-2">
            <Clock className="w-4 h-4 text-brand-500" />
            Votre commande
            <span className="ml-auto font-mono text-slate-800">#{order.id.slice(0, 8).toUpperCase()}</span>
          </h3>
          <div className="grid grid-cols-2 gap-3 text-sm">
            <div>
              <p className="text-xs text-content-secondary">Nom</p>
              <p className="font-semibold text-slate-800">{order.customer_name ?? '—'}</p>
            </div>
            <div>
              <p className="text-xs text-content-secondary">Téléphone</p>
              <p className="font-semibold text-slate-800">{order.customer_phone ?? '—'}</p>
            </div>
            <div>
              <p className="text-xs text-content-secondary">Mode</p>
              <div className="flex items-center gap-1.5 mt-0.5">
                {isDelivery ? (
                  <><Truck className="w-3.5 h-3.5 text-brand-500" /><span className="font-semibold text-slate-800">Livraison</span></>
                ) : (
                  <><Store className="w-3.5 h-3.5 text-brand-500" /><span className="font-semibold text-slate-800">En boutique</span></>
                )}
              </div>
            </div>
            <div>
              <p className="text-xs text-content-secondary">Statut</p>
              <OrderStatus order={order} />
            </div>
          </div>
          {isDelivery && order.delivery_address && (
            <div className="pt-2 border-t border-slate-100">
              <p className="text-xs text-content-secondary">Adresse de livraison</p>
              <p className="font-medium text-slate-800 text-sm mt-0.5">{order.delivery_address}</p>
            </div>
          )}
          {order.notes && (
            <div className="pt-2 border-t border-slate-100">
              <p className="text-xs text-content-secondary">Notes</p>
              <p className="text-slate-700 text-sm mt-0.5">{order.notes}</p>
            </div>
          )}
        </div>

        {/* Articles */}
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-3">
          <h3 className="font-semibold text-slate-700 text-sm">Articles commandés</h3>
          <div className="space-y-2">
            {order.items.map((item, i) => (
              <div key={i} className="flex items-center justify-between text-sm">
                <div className="flex items-center gap-2 min-w-0">
                  <span className="w-5 h-5 bg-slate-100 rounded-full text-xs font-bold text-content-muted flex items-center justify-center shrink-0">
                    {item.quantity}
                  </span>
                  <span className="text-slate-700 min-w-0 break-words">{item.name}</span>
                </div>
                <span className="font-semibold text-slate-800 shrink-0 ml-2">
                  {formatCurrency(item.total, currency)}
                </span>
              </div>
            ))}
          </div>
          {Number(order.delivery_fee ?? 0) > 0 && (
            <div className="flex items-center justify-between text-sm">
              <span className="text-slate-700">Livraison</span>
              <span className="font-semibold text-slate-800">{formatCurrency(Number(order.delivery_fee), currency)}</span>
            </div>
          )}
          <div className="border-t border-slate-100 pt-3 flex items-center justify-between">
            <span className="font-bold text-slate-800">Total</span>
            <span className="font-black text-brand-600 text-lg">{formatCurrency(order.total, currency)}</span>
          </div>
          {order.delivery_fee_pending && (
            <p className="text-xs text-slate-600">
              Frais de livraison pas encore compris : la boutique les fixe et vous communique le nouveau total.
            </p>
          )}
        </div>

        </>)}

        {token && problem && (
          <ClientOrderProblem token={token} shopName={info?.name ?? 'La boutique'} state={problem} onChange={setProblem} />
        )}

        {/* Contact business */}
        {!contactToPay && contact}

        {/* Retour boutique */}
        <a
          href={boutiquePath(businessId ?? '')}
          className="block w-full text-center py-3.5 rounded-xl border-2 border-slate-200 text-content-muted font-semibold text-sm hover:border-brand-400 hover:text-brand-600 transition-colors"
        >
          ← Retour à la boutique
        </a>

        {order && (
          <p className="text-center text-xs text-content-secondary pb-4">
            Commande passée le {new Date(order.created_at).toLocaleDateString('fr-FR', { day: 'numeric', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit' })}
          </p>
        )}
      </main>
    </div>
  );
}

function OrderStatus({ order }: { order: BoutiqueOrderDetail }) {
  const { tone, label } = clientOrderStatus(order);
  return <Badge tone={tone} className="whitespace-normal">{label}</Badge>;
}
