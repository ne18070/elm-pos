import type { Order } from '@pos-types';

/**
 * Adresse « Livraison sur : … » imprimée en bas du reçu quand le client a demandé
 * une livraison. Texte libre saisi par le client : échappé avant insertion HTML.
 */
export function receiptDeliveryAddressHtml(order: Pick<Order, 'delivery_type' | 'delivery_address' | 'delivery_location'>): string | null {
  if (order.delivery_type !== 'delivery') return null;
  const address = (order.delivery_address ?? order.delivery_location?.address ?? '').trim();
  if (!address) return null;
  return address.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
}
