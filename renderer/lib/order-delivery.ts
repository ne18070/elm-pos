import type { Order, DeliveryStatus } from '@pos-types';
import type { BadgeTone } from '@/components/ui/Badge';

/**
 * Circuit des commandes à livrer (migration 204) :
 *
 * - payée d'avance : Encaisser → Préparer pour livraison → Attribuer au livreur →
 *   (livreur) Démarrer la livraison → Livrée ;
 * - paiement à la livraison (le client a choisi « espèces » en commandant) :
 *   Préparer pour livraison → Attribuer au livreur → (livreur) Démarrer la livraison
 *   → Encaisser → Livrée.
 *
 * Le serveur refuse « Livrée » tant qu'une commande à livrer n'est pas encaissée
 * (ENCAISSER_AVANT_LIVRAISON).
 */

function isOpen(order: Pick<Order, 'status'>): boolean {
  return order.status !== 'cancelled' && order.status !== 'refunded';
}

/** Commande à livrer chez le client, encore ouverte. */
export function isDeliveryOrder(order: Pick<Order, 'status' | 'delivery_type'>): boolean {
  return isOpen(order) && order.delivery_type === 'delivery';
}

/** Le client paie à la livraison : la première étape est « Préparer pour livraison », pas « Encaisser ». */
export function isCashOnDelivery(order: Pick<Order, 'status' | 'delivery_type' | 'requested_payment_method'>): boolean {
  return isDeliveryOrder(order) && order.status === 'pending' && order.requested_payment_method === 'cash';
}

/** La commande a quitté la boutique (ou est attribuée) : l'étape préparation est passée. */
export function isOutForDelivery(order: Pick<Order, 'delivery_status'>): boolean {
  return order.delivery_status === 'out_for_delivery';
}

export const DELIVERY_STATUS_LABEL: Record<DeliveryStatus, string> = {
  pending:          'Nouvelle',
  picking:          'En préparation',
  assigned:         'À livrer',
  out_for_delivery: 'À livrer · en route',
  delivered:        'Livrée',
};

/** Motifs d'une livraison non aboutie (migration 218) — mêmes textes que l'appli
 *  (deliveryFailedReasons, buyer_app/lib/partner/delivery_failure.dart) */
export const DELIVERY_FAILED_REASONS = {
  absent:      'Client absent',
  unreachable: 'Client injoignable',
  address:     'Adresse introuvable',
  refused:     'Commande refusée par le client',
  postponed:   'Le client veut un autre moment',
} as const;
export type DeliveryFailedReason = keyof typeof DELIVERY_FAILED_REASONS;

/** Non livrée, et pas encore repartie */
export function isDeliveryFailed(order: Pick<Order, 'status' | 'delivery_status' | 'delivery_failed_at'>): boolean {
  return isOpen(order) && order.delivery_status === 'assigned' && !!order.delivery_failed_at;
}

/** « Client absent · Le voisin dit demain », vide si aucune tentative n'a échoué */
export function deliveryFailedText(order: Pick<Order, 'delivery_failed_reason' | 'delivery_failed_note'>): string {
  if (!order.delivery_failed_reason) return '';
  return [DELIVERY_FAILED_REASONS[order.delivery_failed_reason], order.delivery_failed_note?.trim()].filter(Boolean).join(' · ');
}

/** Badge de livraison (null : rien de particulier à montrer). */
export function deliveryStatusBadge(order: Pick<Order, 'status' | 'delivery_type' | 'delivery_status' | 'delivery_failed_at'>): { label: string; tone: BadgeTone } | null {
  if (!isDeliveryOrder(order)) return null;
  if (isDeliveryFailed(order)) return { label: 'Non livrée', tone: 'orange' };
  switch (order.delivery_status) {
    case 'picking':          return { label: 'En préparation', tone: 'info' };
    case 'assigned':         return { label: 'À livrer', tone: 'info' };
    case 'out_for_delivery': return { label: 'À livrer · en route', tone: 'brand' };
    case 'delivered':        return { label: 'Livrée', tone: 'success' };
    default:                 return null;
  }
}

/**
 * Statut UNIQUE d'une commande en ligne (boutique, WhatsApp) — même règle que
 * l'appli partenaire (`orderStatusOf`, buyer_app/lib/partner/orders_tab.dart) :
 *
 *   Nouvelle → Payée · à préparer → En préparation → À livrer (· en route)
 *   → Payée & Livrée (Payée & Retirée pour un retrait), ou Annulée.
 *   « Non livrée · à relancer » après une tentative sans succès (migration 218).
 *
 * L'étape (préparation, livreur) l'emporte sur le paiement : une commande payée
 * à la livraison passe de « À livrer · en route » à « Payée & Livrée ». Payée
 * d'avance mais pas encore traitée : en orange, c'est une action à faire.
 */
export function onlineOrderStatus(order: Pick<Order, 'status' | 'delivery_type' | 'delivery_status' | 'delivery_failed_at'>): { label: string; tone: BadgeTone } {
  const paid = order.status === 'paid';
  if (order.status === 'refunded')  return { label: 'Remboursée', tone: 'purple' };
  if (order.status === 'cancelled') return { label: 'Annulée', tone: 'error' };
  if (order.delivery_status === 'delivered') {
    // Retrait en boutique : « Retirée », comme le voit le client. Remise sans
    // encaissement : seulement un retrait (une livraison doit être soldée avant)
    const handedOver = order.delivery_type === 'delivery' ? 'Livrée' : 'Retirée';
    return paid
      ? { label: `Payée & ${handedOver}`, tone: 'success' }
      : { label: `${handedOver} · à encaisser`, tone: 'warning' };
  }
  if (isDeliveryFailed(order)) return { label: 'Non livrée · à relancer', tone: 'orange' };
  switch (order.delivery_status) {
    case 'out_for_delivery': return { label: 'À livrer · en route', tone: 'brand' };
    case 'assigned':         return { label: 'À livrer', tone: 'info' };
    case 'picking':          return { label: 'En préparation', tone: 'info' };
  }
  if (paid) return { label: order.delivery_type === 'delivery' ? 'Payée · à préparer' : 'Payée · à remettre', tone: 'orange' };
  return { label: 'Nouvelle', tone: 'info' };
}

/**
 * La même étape dans les mots du CLIENT (page de confirmation du site) — mêmes textes
 * que « Mon espace » de l'appli (`MyOrder.stageLabel`, buyer_app/lib/models/my_order.dart).
 */
export function clientOrderStatus(order: {
  status: string; delivery_type: string | null; delivery_status: string | null;
}): { label: string; tone: BadgeTone } {
  const delivery = order.delivery_type === 'delivery';
  const step = order.delivery_status;
  if (order.status === 'refunded')  return { label: 'Remboursée', tone: 'purple' };
  if (order.status === 'cancelled') return { label: 'Annulée', tone: 'error' };
  if (order.status === 'paid') {
    if (step === 'delivered') return { label: delivery ? 'Payée & Livrée' : 'Payée & Retirée', tone: 'success' };
    if (step === 'picking')   return { label: 'Payée · en préparation', tone: 'info' };
    if (!delivery)            return { label: 'Payée · à retirer', tone: 'info' };
    return { label: step === 'out_for_delivery' ? 'Payée · en route' : 'Payée · à livrer', tone: 'info' };
  }
  if (step === 'delivered') return { label: delivery ? 'Livrée · à régler' : 'Retirée · à régler', tone: 'warning' };
  if (delivery) {
    switch (step) {
      case 'out_for_delivery': return { label: 'En route · à régler au livreur', tone: 'brand' };
      case 'picking':          return { label: 'En préparation · à régler au livreur', tone: 'info' };
      case 'assigned':         return { label: 'À livrer · à régler au livreur', tone: 'info' };
    }
  }
  return { label: 'En attente de paiement', tone: 'warning' };
}

type FeeOrder = Pick<Order,
  'source' | 'status' | 'delivery_type' | 'delivery_status' | 'delivery_fee' | 'delivery_fee_open' | 'delivery_fee_set_at'>;

/** Frais de livraison modifiables par la boutique : mêmes conditions que set_order_delivery_fee (217) */
export function canSetDeliveryFee(order: FeeOrder): boolean {
  return order.delivery_fee_open !== undefined && order.source === 'boutique' && order.delivery_type === 'delivery'
    && order.status === 'pending' && order.delivery_status !== 'delivered'
    && (order.delivery_fee_open || Number(order.delivery_fee ?? 0) > 0);
}

/** « À voir avec la boutique » : frais à fixer avant d'encaisser */
export function isDeliveryFeeToSet(order: FeeOrder): boolean {
  return canSetDeliveryFee(order) && !!order.delivery_fee_open && !order.delivery_fee_set_at;
}

/** Preuve de remise au client (migration 213), vide si la commande n'a pas de code */
export function handoverLabel(order: Pick<Order, 'handover_check' | 'handover_note'>): string {
  switch (order.handover_check) {
    case 'code':      return 'Livraison confirmée par le code du client';
    case 'no_code':   return `Livrée sans le code du client${order.handover_note ? ` : ${order.handover_note.toLowerCase()}` : ''}`;
    case 'unchecked': return 'Livrée sans que le code du client soit demandé';
    default:          return '';
  }
}

/** « à 450 m », « à 1,2 km » — même règle que l'appli (distanceLabel) */
export function distanceLabel(meters: number): string {
  if (meters < 100) return 'à moins de 100 m';
  if (meters < 975) return `à ${Math.round(meters / 50) * 50} m`;
  const km = meters / 1000;
  return `à ${km < 9.95 ? km.toFixed(1).replace('.0', '').replace('.', ',') : Math.round(km)} km`;
}

/** Où était le livreur à « Livrée » (migration 215), vide si sa position manque */
export function handoverPlaceLabel(order: Pick<Order, 'handover_location' | 'handover_distance_m'>): string {
  if (!order.handover_location) return '';
  const accuracy = order.handover_location.accuracy ?? 0;
  const place = order.handover_distance_m == null
    ? 'Lieu de livraison enregistré'
    : `Livrée ${distanceLabel(order.handover_distance_m)} du point indiqué par le client`;
  return accuracy > 100 ? `${place} (GPS peu précis : ± ${accuracy} m)` : place;
}
