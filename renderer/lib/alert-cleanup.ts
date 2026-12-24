/**
 * Alertes Web Push du dashboard (/api/client-push/shop-alert) : affichées avec
 * `requireInteraction`, elles restent à l'écran tant qu'on ne les touche pas —
 * même une fois la commande traitée. On les ferme quand leur objet est traité.
 * Tags : `shop-order-<id>` (nouvelle commande en ligne), `shop-rdv-<id>` (demande
 * de rendez-vous), `shop-echec-<id>` (livraison non aboutie, migration 218),
 * `shop-probleme-<id>` (problème signalé par un client, migration 251),
 * `shop-hotel-<id>` (demande de réservation d'hôtel, migration 270 : web seulement). Mêmes règles que l'appli (`partner_alert_cleanup.dart`).
 */
import type { OrderAlertState } from '@services/supabase/orders';

export const ORDER_ALERT_PREFIX = 'shop-order-';
export const FAILURE_ALERT_PREFIX = 'shop-echec-';
export const PROBLEM_ALERT_PREFIX = 'shop-probleme-';
export const APPOINTMENT_ALERT_PREFIX = 'shop-rdv-';
export const HOTEL_ALERT_PREFIX = 'shop-hotel-';

/** « Nouvelle commande » traitée : annulée, remise, ou confiée à un livreur. Absente = plus visible. */
export function orderAlertDone(o: OrderAlertState | undefined): boolean {
  if (!o) return true;
  if (o.status === 'cancelled' || o.status === 'refunded') return true;
  if (o.delivery_status === 'delivered') return true;
  return o.delivery_type === 'delivery' && !!o.livreur_id;
}

/** « Non livrée » traitée : relancée, confiée à un autre livreur (delivery_failed_at effacé), repartie ou annulée */
export function failureAlertDone(o: OrderAlertState | undefined): boolean {
  return !o || o.status === 'cancelled' || o.status === 'refunded'
    || o.delivery_status !== 'assigned' || !o.delivery_failed_at;
}

/** Demande de rendez-vous à laquelle la boutique a répondu */
export function appointmentAlertDone(status: string | undefined): boolean {
  return status !== 'requested';
}

/** Demande de réservation d'hôtel à laquelle l'hôtel a répondu */
export function hotelAlertDone(status: string | undefined): boolean {
  return status !== 'requested';
}

async function registration(): Promise<ServiceWorkerRegistration | undefined> {
  if (typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return undefined;
  try {
    return await navigator.serviceWorker.getRegistration();
  } catch {
    return undefined;
  }
}

/** Notifications affichées dont le tag commence par `prefix`, avec l'identifiant qui suit */
export async function shownAlerts(prefix: string): Promise<{ id: string; close: () => void }[]> {
  const reg = await registration();
  if (!reg?.getNotifications) return [];
  try {
    const list = await reg.getNotifications();
    return list
      .filter((n) => n.tag.startsWith(prefix) && n.tag.length > prefix.length)
      .map((n) => ({ id: n.tag.slice(prefix.length), close: () => n.close() }));
  } catch {
    return [];
  }
}

async function closeAlert(prefix: string, id: string): Promise<void> {
  for (const a of await shownAlerts(prefix)) if (a.id === id) a.close();
}

/** Commande ouverte dans le dashboard : son alerte est vue */
export const closeOrderAlert = (orderId: string) =>
  Promise.all([
    closeAlert(ORDER_ALERT_PREFIX, orderId),
    closeAlert(FAILURE_ALERT_PREFIX, orderId),
    closeAlert(PROBLEM_ALERT_PREFIX, orderId),
  ]);

/** Réponse donnée au client */
export const closeProblemAlert = (orderId: string) => closeAlert(PROBLEM_ALERT_PREFIX, orderId);

/** Demande de réservation d'hôtel traitée depuis le dashboard */
export const closeHotelAlert = (reservationId: string) => closeAlert(HOTEL_ALERT_PREFIX, reservationId);

/** Demande de rendez-vous traitée depuis le dashboard */
export const closeAppointmentAlert = (appointmentId: string) => closeAlert(APPOINTMENT_ALERT_PREFIX, appointmentId);
