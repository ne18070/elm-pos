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
  pending:          'À préparer',
  picking:          'Préparée',
  assigned:         'À livrer',
  out_for_delivery: 'En cours de livraison',
  delivered:        'Livrée',
};

/** Badge de livraison (null : rien de particulier à montrer). */
export function deliveryStatusBadge(order: Pick<Order, 'status' | 'delivery_type' | 'delivery_status'>): { label: string; tone: BadgeTone } | null {
  if (!isDeliveryOrder(order)) return null;
  switch (order.delivery_status) {
    case 'picking':          return { label: 'Préparée', tone: 'info' };
    case 'assigned':         return { label: 'À livrer', tone: 'info' };
    case 'out_for_delivery': return { label: 'En cours de livraison', tone: 'brand' };
    case 'delivered':        return { label: 'Livrée', tone: 'success' };
    default:                 return null;
  }
}
