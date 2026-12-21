'use client';

import { useEffect, useState } from 'react';
import { Bike, Check, MapPin, MessageCircle, Package, PackageCheck, RotateCcw, Truck, UserCheck } from 'lucide-react';
import { Button } from '@/components/ui';
import { toUserError } from '@/lib/user-error';
import { useCan } from '@/hooks/usePermission';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { startOrderPicking } from '@services/supabase/orders';
import { useDeliveryCode } from './useDeliveryCode';
import { useDeliveryFailure } from './useDeliveryFailure';
import { canRemindDeliveryCode, DeliveryCodeReminder } from './DeliveryCodeReminder';
import {
  assignClientLivreur, assignLivreur, dismissClientLivreur, getLivreurs, getLivreursAppStatus, relaunchOrderDelivery,
  reportDeliveryFailed, startOrderDelivery,
  type Livreur, type LivreurAppStatus,
} from '@services/supabase/livreurs';
import { deliveryFailedText, isCashOnDelivery, isDeliveryFailed } from '@/lib/order-delivery';
import { formatDate } from '@/lib/utils';
import { notifyLivreurOnWhatsApp } from '@/lib/delivery-share';
import type { Order } from '@pos-types';

interface Props {
  order: Order;
  /** Reste à encaisser (0 : commande soldée). */
  remaining: number;
  /** Applique le changement d'étape à la commande affichée (liste + panneau). */
  onChanged: (patch: Partial<Order>) => void;
}

type StepAction = 'prepare' | 'assign' | 'out' | 'delivered' | 'failed' | 'relaunch';
type Step = { key: string; label: string; done: boolean; current: boolean };

/**
 * Étapes d'une commande à livrer, dans le panneau « Commandes en ligne » :
 * préparer pour livraison, attribuer au livreur, démarrer la livraison, marquer
 * livrée. L'encaissement reste le bouton « Encaisser » du panneau (avant les
 * étapes si payé d'avance, à la remise si le client paie à la livraison).
 */
export function OrderDeliverySteps({ order, remaining, onChanged }: Props) {
  const { business, user } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const can = useCan();
  const canAssign  = can('assign_livreur');
  const canConfirm = can('confirm_delivery');

  const [livreurs, setLivreurs] = useState<Livreur[]>([]);
  // ✋ Un livreur s'est proposé (migration 206) : proposé par défaut
  const [livreurId, setLivreurId] = useState(order.livreur_id ?? order.livreur_claim_id ?? '');
  const [busy, setBusy] = useState<null | StepAction>(null);

  useEffect(() => {
    setLivreurId(order.livreur_id ?? order.livreur_claim_id ?? '');
  }, [order.id, order.livreur_id, order.livreur_claim_id]);
  useEffect(() => {
    if (!business?.id) return;
    getLivreurs(business.id).then(setLivreurs).catch(() => {});
  }, [business?.id]);

  // Le livreur attribué a-t-il l'appli ? (migration 207 ; absente : rien n'est proposé)
  const [appStatus, setAppStatus] = useState<Record<string, LivreurAppStatus>>({});
  useEffect(() => {
    if (!business?.id || !canAssign || !order.livreur_id) return;
    getLivreursAppStatus(business.id).then(setAppStatus).catch(() => {});
  }, [business?.id, canAssign, order.livreur_id]);

  const cod      = isCashOnDelivery(order);
  const paid     = remaining <= 0.01;
  const status   = order.delivery_status;
  // En préparation (start_order_picking) : on peut attribuer le livreur
  const toPrepare = status === 'pending';
  const prepared  = status === 'picking' || status === 'assigned';
  const onTheWay  = status === 'out_for_delivery';
  const assigned = livreurs.find((l) => l.id === order.livreur_id);
  const claimer  = !order.livreur_id && order.livreur_claim_id
    ? livreurs.find((l) => l.id === order.livreur_claim_id) : undefined;
  // Payée d'avance mais pas encore encaissée : on encaisse d'abord (bouton du panneau)
  const waitingPayment = !paid && !cod;
  // Livreur attribué sans l'appli : le prévenir par WhatsApp
  const assignedStatus = order.livreur_id ? appStatus[order.livreur_id] : undefined;
  const withoutApp = !!assigned && assignedStatus?.has_app === false && status !== 'delivered';

  const steps: Step[] = [
    // Mêmes mots que le statut de la commande (onlineOrderStatus, lib/order-delivery.ts)
    ...(cod ? [] : [{ key: 'pay', label: 'Payée', done: paid, current: !paid }]),
    { key: 'prepare', label: 'En préparation', done: !toPrepare, current: !waitingPayment && toPrepare },
    { key: 'assign', label: 'À livrer · livreur attribué', done: !!order.livreur_id || onTheWay, current: !waitingPayment && prepared && !order.livreur_id },
    { key: 'out', label: 'En route', done: onTheWay, current: !waitingPayment && prepared && !!order.livreur_id },
    ...(cod ? [{ key: 'pay', label: 'Payée au livreur', done: paid, current: onTheWay && !paid }] : []),
    { key: 'delivered', label: 'Payée & Livrée', done: status === 'delivered', current: onTheWay && paid },
  ];

  const { deliver, codeDialog } = useDeliveryCode();
  const { askFailure, failureDialog } = useDeliveryFailure();
  const failed = isDeliveryFailed(order);
  // Livraison démarrée : rappel du code proposé pour cette commande
  const [remindFor, setRemindFor] = useState<string | null>(null);

  // Dite par la boutique, pour un livreur sans compte dans l'app
  async function reportFailed() {
    const failure = await askFailure();
    if (!failure) return;
    await run('failed', () => reportDeliveryFailed(order.id, failure.reason, failure.note), {
      delivery_status: 'assigned', out_for_delivery_at: null, delivery_arriving_at: null,
      delivery_failed_at: new Date().toISOString(), delivery_failed_reason: failure.reason,
      delivery_failed_note: failure.note || null, delivery_failed_count: (order.delivery_failed_count ?? 0) + 1,
    }, 'Livraison non aboutie enregistrée');
  }

  // fn renvoie false si l'action a été abandonnée (code du client non saisi)
  async function run(kind: StepAction, fn: () => Promise<void | boolean>, patch: Partial<Order>, message: string) {
    setBusy(kind);
    try {
      if ((await fn()) === false) return;
      success(message);
      onChanged(patch);
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setBusy(null);
    }
  }

  const address = order.delivery_address?.trim() || order.delivery_location?.address || '';
  const mapsUrl = order.delivery_location
    ? `https://www.google.com/maps/search/?api=1&query=${order.delivery_location.latitude},${order.delivery_location.longitude}`
    : address ? `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(address)}` : null;

  return (
    <div className="rounded-xl border border-surface-border bg-surface-input p-3 space-y-3">
      {codeDialog}
      {failureDialog}
      {remindFor === order.id && (
        <DeliveryCodeReminder order={order} shopName={business?.name ?? ''} currency={business?.currency}
          onClose={() => setRemindFor(null)} />
      )}
      <div className="flex items-start gap-2">
        <Truck className="w-4 h-4 text-content-brand shrink-0 mt-0.5" />
        <div className="min-w-0 flex-1">
          <p className="text-sm font-semibold text-content-primary">
            À livrer{cod ? ' · paiement à la livraison' : ''}
          </p>
          {address && (
            <p className="text-xs text-content-secondary break-words">
              {address}
              {mapsUrl && (
                <a href={mapsUrl} target="_blank" rel="noreferrer" className="ml-1 inline-flex items-center gap-0.5 text-content-brand hover:underline">
                  <MapPin className="w-3 h-3" /> Itinéraire
                </a>
              )}
            </p>
          )}
        </div>
      </div>

      {claimer && (
        <p className="text-xs rounded-lg bg-badge-info text-status-info px-2.5 py-1.5">
          ✋ <span className="font-semibold">{claimer.name}</span> se charge de cette commande : il vous sera proposé à l&apos;attribution.
        </p>
      )}

      {/* Livreur choisi par le client au checkout (migration 232) */}
      {order.client_livreur_status && order.client_livreur_status !== 'dismissed' && (
        <div className="rounded-lg bg-badge-info px-2.5 py-2 space-y-2">
          <p className="text-sm text-content-primary">
            🛵 Le client a choisi son livreur : <span className="font-semibold">{order.client_livreur_label || 'Livreur ELM'}</span>
          </p>
          <p className="text-xs text-content-secondary">
            {order.client_livreur_status === 'invited' && 'Il n’a pas encore l’application : le client l’a invité. La commande lui sera proposée dès qu’il se connecte (7 jours). Vous pouvez aussi livrer avec vos livreurs.'}
            {order.client_livreur_status === 'pending' && 'En attente de sa réponse. Le client le paie lui-même : pas de frais de livraison boutique.'}
            {order.client_livreur_status === 'raised' && (paid
              ? '✋ Il est prêt : confiez-lui la commande. Il viendra la chercher.'
              : '✋ Il est prêt. Encaissez d\'abord la commande : il ne peut pas encaisser pour vous.')}
            {order.client_livreur_status === 'declined' && 'Il ne peut pas livrer cette commande : livrez-la avec vos livreurs, ou voyez avec le client.'}
            {order.client_livreur_status === 'assigned' && 'Commande confiée à ce livreur. Il la marquera livrée avec le code du client.'}
          </p>
          {canAssign && order.client_livreur_status !== 'assigned' && !order.livreur_id && status !== 'delivered' && (
            <div className="flex flex-col sm:flex-row gap-2">
              {order.client_livreur_status === 'raised' && (
                <Button className="h-11 flex-1" loading={busy === 'assign'} disabled={busy !== null || !paid}
                  onClick={() => run('assign', () => assignClientLivreur(order.id), {
                    client_livreur_status: 'assigned',
                    delivery_status: status === 'pending' || status === 'picking' ? 'assigned' : status,
                  }, 'Commande confiée au livreur du client')}>
                  <UserCheck className="w-4 h-4" /> Confier à {order.client_livreur_label || 'ce livreur'}
                </Button>
              )}
              <Button variant="ghost" className="h-11" disabled={busy !== null}
                onClick={() => run('assign', () => dismissClientLivreur(order.id), { client_livreur_status: 'dismissed' },
                  'Vous livrez cette commande avec vos livreurs')}>
                Livrer avec mes livreurs
              </Button>
            </div>
          )}
        </div>
      )}

      {failed && (
        <div className="rounded-lg bg-badge-warning px-2.5 py-2 space-y-2">
          <p className="text-sm font-semibold text-status-warning">Non livrée : {deliveryFailedText(order)}</p>
          <p className="text-xs text-content-secondary">
            {formatDate(order.delivery_failed_at!)}
            {(order.delivery_failed_count ?? 0) > 1 && ` · ${order.delivery_failed_count} tentatives sans succès`}
          </p>
          <p className="text-xs text-content-secondary">
            Voyez avec le client, puis relancez la livraison, changez de livreur ou annulez la commande.
          </p>
          {canAssign && (
            <Button className="w-full h-11" loading={busy === 'relaunch'} disabled={busy !== null}
              onClick={() => run('relaunch', () => relaunchOrderDelivery(order.id), { delivery_failed_at: null }, 'Livraison relancée')}>
              <RotateCcw className="w-4 h-4" />
              Relancer la livraison
            </Button>
          )}
        </div>
      )}

      {/* Étapes */}
      <ol className="space-y-1">
        {steps.map((s) => (
          <li key={s.key} className={`flex items-center gap-2 text-xs ${s.done ? 'text-status-success' : s.current ? 'text-content-primary font-semibold' : 'text-content-muted'}`}>
            <span className={`w-4 h-4 rounded-full border flex items-center justify-center shrink-0 ${s.done ? 'bg-badge-success border-status-success' : s.current ? 'border-brand-500' : 'border-surface-border'}`}>
              {s.done && <Check className="w-3 h-3" />}
            </span>
            {s.label}
            {s.key === 'assign' && assigned && <span className="font-normal text-content-secondary">— {assigned.name}</span>}
            {s.key === 'assign' && !assigned && order.client_livreur_status === 'assigned' && (
              <span className="font-normal text-content-secondary">— {order.client_livreur_label || 'livreur du client'}</span>
            )}
          </li>
        ))}
      </ol>

      {waitingPayment && (
        <p className="text-xs text-content-secondary">Encaissez la commande, puis préparez-la pour la livraison.</p>
      )}

      {/* Préparer pour livraison (avant l'attribution) */}
      {!waitingPayment && toPrepare && canAssign && (
        <Button
          className="w-full h-11"
          loading={busy === 'prepare'}
          disabled={busy !== null}
          onClick={() => run('prepare', () => startOrderPicking(order.id),
            { delivery_status: 'picking' },
            'Commande en préparation : attribuez-la au livreur dès qu’elle est prête')}
        >
          <Package className="w-4 h-4" />
          Préparer pour livraison
        </Button>
      )}

      {/* Attribuer au livreur (une fois préparée) */}
      {!waitingPayment && prepared && canAssign && (
        <div className="space-y-1.5">
          <label htmlFor={`livreur-${order.id}`} className="text-xs text-content-secondary block">Livreur</label>
          {livreurs.length === 0 ? (
            <p className="text-xs text-content-muted">
              Aucun livreur actif. Ajoutez-en dans « Gestion Livreurs » ou invitez un compte Livreur dans l&apos;équipe.
            </p>
          ) : (
            <div className="flex gap-2">
              <select
                id={`livreur-${order.id}`}
                value={livreurId}
                onChange={(e) => setLivreurId(e.target.value)}
                className="input h-10 text-sm flex-1 min-w-0"
              >
                <option value="">Choisir…</option>
                {livreurs.map((l) => (
                  <option key={l.id} value={l.id}>{l.name}{l.id === order.livreur_claim_id && !order.livreur_id ? ' ✋' : ''}</option>
                ))}
              </select>
              <Button
                variant={order.livreur_id ? 'secondary' : 'primary'}
                size="sm"
                className="h-10"
                loading={busy === 'assign'}
                disabled={!livreurId || livreurId === order.livreur_id || busy !== null}
                onClick={() => run('assign', () => assignLivreur(order.id, livreurId),
                  { livreur_id: livreurId, delivery_status: 'assigned', delivery_failed_at: null },
                  'Commande attribuée au livreur')}
              >
                <UserCheck className="w-4 h-4" />
                {order.livreur_id ? 'Changer' : 'Attribuer'}
              </Button>
            </div>
          )}
        </div>
      )}

      {/* Livreur sans l'appli : WhatsApp s'ouvre sur son numéro, message prêt */}
      {withoutApp && canAssign && assigned && assignedStatus && (
        <div className="rounded-lg bg-badge-warning px-2.5 py-2 space-y-2">
          <p className="text-xs text-status-warning">
            <span className="font-semibold">{assigned.name}</span> n&apos;a pas encore l&apos;appli : prévenez-le par
            WhatsApp avec la commande et le lien pour l&apos;installer, indispensable pour effectuer la livraison.
          </p>
          {!assignedStatus.has_account && (
            <p className="text-xs text-content-secondary">
              Il n&apos;a pas non plus de compte livreur : invitez-le dans Administration › Équipe (rôle « Livreur »).
            </p>
          )}
          {assigned.phone?.trim() ? (
            <Button
              variant="secondary"
              size="sm"
              className="w-full h-10"
              onClick={() => notifyLivreurOnWhatsApp(assigned.phone, {
                order,
                shopName: business?.name ?? '',
                currency: business?.currency,
                remaining,
                hasAccount: assignedStatus.has_account,
              })}
            >
              <MessageCircle className="w-4 h-4" />
              Prévenir par WhatsApp
            </Button>
          ) : (
            <p className="text-xs text-content-secondary">
              Ajoutez son numéro dans « Gestion Livreurs » pour le prévenir par WhatsApp.
            </p>
          )}
        </div>
      )}

      {/* Démarrer la livraison : normalement le livreur (« Mes livraisons ») ; ici
          pour un livreur sans compte dans l'app */}
      {!waitingPayment && prepared && !failed && !!order.livreur_id && canAssign && (
        <Button
          variant="secondary"
          className="w-full h-11"
          loading={busy === 'out'}
          disabled={busy !== null}
          onClick={() => run('out', async () => {
            await startOrderDelivery(order.id);
            if (canRemindDeliveryCode(order)) setRemindFor(order.id);
          },
            { delivery_status: 'out_for_delivery', out_for_delivery_at: new Date().toISOString() },
            'Livraison démarrée : le client est prévenu')}
        >
          <Bike className="w-4 h-4" />
          Démarrer la livraison
        </Button>
      )}

      {/* Livrée : une fois encaissée */}
      {onTheWay && canConfirm && (
        paid ? (
          <Button
            className="w-full h-11"
            loading={busy === 'delivered'}
            disabled={busy !== null || !user}
            onClick={() => user && run('delivered', () => deliver(order.id, user.id),
              { delivery_status: 'delivered', delivered_at: new Date().toISOString() },
              'Commande livrée ✓')}
          >
            <PackageCheck className="w-4 h-4" />
            Marquer livrée
          </Button>
        ) : (
          <p className="text-xs text-content-secondary">
            Le livreur encaisse à la remise, puis marque la commande livrée.
          </p>
        )
      )}
      {onTheWay && canConfirm && order.delivery_failed_at !== undefined && (
        <Button variant="ghost" className="w-full h-11" loading={busy === 'failed'} disabled={busy !== null} onClick={reportFailed}>
          Non livrée
        </Button>
      )}
    </div>
  );
}
