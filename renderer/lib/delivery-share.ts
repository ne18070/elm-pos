import { getPublicSiteUrl } from '@/lib/public-links';
import { isDeliveryFeeToSet } from '@/lib/order-delivery';
import { formatCurrency } from '@/lib/utils';
import { isMobileDevice, triggerWhatsAppShare } from '@/lib/whatsapp-direct';
import type { Order } from '@pos-types';

export interface LivreurAppMessageInput {
  order: Order;
  shopName: string;
  currency?: string;
  /** Reste à encaisser (0 : déjà payée) */
  remaining: number;
  /** Compte livreur relié à sa fiche (sinon la boutique doit l'inviter) */
  hasAccount: boolean;
}

/**
 * Message WhatsApp pour un livreur qui n'a pas encore l'appli : la commande à
 * livrer, puis l'appli à installer (obligatoire : c'est là qu'il démarre la
 * livraison, encaisse et la marque livrée). Même texte que l'app partenaire
 * (`livreurWhatsAppMessage`, buyer_app/lib/partner/orders_tab.dart).
 */
export function livreurAppMessage({ order, shopName, currency, remaining, hasAccount }: LivreurAppMessageInput): string {
  const name = order.customer_name?.trim() ?? '';
  const phone = order.customer_phone?.trim() ?? '';
  const phone2 = order.customer_phone2?.trim() ?? '';
  const client = [name, phone].filter(Boolean).join(' · ');
  const address = order.delivery_address?.trim() || order.delivery_location?.address?.trim() || '';
  const point = order.delivery_location;
  const notes = order.notes?.trim() ?? '';
  const items = (order.items ?? []).map((i) => `${i.quantity} × ${i.name}`).join(' · ');
  const cod = order.requested_payment_method === 'cash';
  const lines = [
    `🛵 *Nouvelle livraison — ${shopName.trim()}*`,
    `Commande #${order.id.slice(0, 8).toUpperCase()}`,
    '',
    ...(client ? [`Client : ${client}`] : []),
    ...(phone2 ? [`2ᵉ numéro : ${phone2}`] : []),
    ...(address ? [`Adresse : ${address}`] : []),
    // Point choisi par le client sur la carte de l'appli (migration 208)
    ...(point ? [`Position exacte : https://maps.google.com/?q=${Number(point.latitude).toFixed(6)},${Number(point.longitude).toFixed(6)}`] : []),
    ...(items ? [`Articles : ${items}`] : []),
    // Frais pas encore fixés : un montant annoncé maintenant serait trop bas
    isDeliveryFeeToSet(order)
      ? 'À encaisser : montant à confirmer, la boutique doit encore fixer les frais de livraison'
      : remaining > 0.005
      ? `À encaisser : ${formatCurrency(remaining, currency)}${cod ? ' (paiement à la livraison)' : ''}`
      : `Déjà payée (${formatCurrency(order.total, currency)})`,
    ...(notes ? [`Note : ${notes}`] : []),
    '',
    'Pour effectuer cette livraison, installez l’appli ELM Boutique (obligatoire) :',
    `${getPublicSiteUrl()}/telecharger`,
    hasAccount
      ? 'Ouvrez ensuite « Espace partenaire » et connectez-vous avec votre compte livreur : la commande vous y attend.'
      : 'La boutique vous envoie votre accès livreur : connectez-vous ensuite dans « Espace partenaire ».',
  ];
  return lines.join('\n');
}

/**
 * Frais de livraison fixés (migration 217), pour un client sans l'appli. Même texte que
 * l'app partenaire (`deliveryFeeWhatsAppMessage`, buyer_app/lib/partner/order_delivery_fee.dart).
 */
export function deliveryFeeMessage(
  order: Pick<Order, 'id' | 'customer_name' | 'delivery_fee' | 'total'>, shopName: string, currency?: string,
): string {
  const name = order.customer_name?.trim();
  const fee = Number(order.delivery_fee ?? 0);
  return `Bonjour${name ? ` ${name}` : ''}, pour votre commande #${order.id.slice(0, 8).toUpperCase()} chez ${shopName.trim()}, `
    + `${fee > 0 ? `les frais de livraison sont de ${formatCurrency(fee, currency)}` : 'la livraison est offerte'}. `
    + `Total à payer : ${formatCurrency(order.total, currency)}.\n\n${DELIVERY_CODE_REMINDER}`;
}

/**
 * La boutique ne connaît jamais le code de livraison (migration 213) : on dit seulement au
 * client où le trouver. Même texte que l'app (`deliveryCodeReminder`, order_delivery_fee.dart).
 */
export const DELIVERY_CODE_REMINDER = 'À la livraison, donnez au livreur votre code de livraison (4 chiffres) : '
  + 'il est sur la page de confirmation de votre commande, ou dans l’appli ELM Boutique, « Mon espace ».';

/**
 * « J'arrive » à un client sans l'appli (migration 218). Même texte que l'app
 * (`arrivingWhatsAppMessage`, buyer_app/lib/partner/delivery_failure.dart).
 * `toPay` 0 : déjà payée, ou montant pas encore connu (frais à fixer).
 */
export function arrivingMessage(
  order: Pick<Order, 'id' | 'customer_name'>, shopName: string, toPay: number, currency?: string,
): string {
  const name = order.customer_name?.trim();
  return `Bonjour${name ? ` ${name}` : ''}, j’arrive avec votre commande #${order.id.slice(0, 8).toUpperCase()} de ${shopName.trim()}.`
    + (toPay > 0.01 ? ` Merci de préparer ${formatCurrency(toPay, currency)}.` : '');
}

/**
 * Livraison démarrée : rappelle au client son code de livraison, sans le code lui-même
 * (ni la boutique ni le livreur ne le connaissent, migration 213). Même texte que l'app
 * (`departureWhatsAppMessage`, buyer_app/lib/partner/delivery_departure.dart).
 * `toPay` 0 : déjà payée, ou montant pas encore connu (frais à fixer).
 */
export function departureMessage(
  order: Pick<Order, 'id' | 'customer_name'>, shopName: string, toPay: number, currency?: string,
): string {
  const name = order.customer_name?.trim();
  return `Bonjour${name ? ` ${name}` : ''}, votre commande #${order.id.slice(0, 8).toUpperCase()} de ${shopName.trim()} est en route.`
    + (toPay > 0.01 ? ` Merci de préparer ${formatCurrency(toPay, currency)}.` : '')
    + `\n\n${DELIVERY_CODE_REMINDER}`;
}

/** Ouvre WhatsApp sur le numéro du livreur, message prêt : la boutique n'a plus qu'à envoyer. */
export function notifyLivreurOnWhatsApp(livreurPhone: string, input: LivreurAppMessageInput): void {
  triggerWhatsAppShare(livreurPhone, livreurAppMessage(input));
}

/**
 * Lien de préparation d'une commande, à envoyer au magasinier. Il ouvre
 * `/livraison` sur la commande (connexion requise : le magasinier a son
 * compte, avec l'accès « Suivi livraisons » ; après connexion il revient sur
 * ce lien grâce à `?next=`). Adresse publique du site, jamais l'origine
 * Electron ou localhost, que son téléphone ne saurait pas ouvrir.
 */
export function deliveryLink(orderId: string): string {
  return `${getPublicSiteUrl()}/livraison?order=${encodeURIComponent(orderId)}`;
}

export interface DeliveryShareInput {
  orderId: string;
  customerName?: string | null;
  itemCount?: number;
}

function message({ orderId, customerName, itemCount }: DeliveryShareInput): string {
  const lines = [`📦 Commande #${orderId.slice(0, 8).toUpperCase()} à préparer`];
  if (customerName) lines.push(`Client : ${customerName}`);
  if (itemCount) lines.push(`${itemCount} article${itemCount > 1 ? 's' : ''}`);
  lines.push('', `Ouvrir : ${deliveryLink(orderId)}`);
  return lines.join('\n');
}

/**
 * Envoie le lien au magasinier : feuille de partage native sur téléphone
 * (WhatsApp, SMS…), WhatsApp (choix du contact) ailleurs.
 */
export async function shareDeliveryLink(input: DeliveryShareInput): Promise<void> {
  const text = message(input);
  if (isMobileDevice() && typeof navigator !== 'undefined' && navigator.share) {
    try {
      await navigator.share({ text });
      return;
    } catch (e) {
      // Partage annulé par l'utilisateur : rien à faire
      if (e instanceof DOMException && e.name === 'AbortError') return;
    }
  }
  triggerWhatsAppShare(null, text);
}

/**
 * Invitation du client à son livreur qui n'a pas encore l'appli (migration 233) : il se
 * connecte avec CE numéro, la commande l'attend. Même texte que l'app
 * (`livreurInviteMessage`, buyer_app/lib/screens/checkout_screen.dart).
 */
export function livreurInviteMessage(livreurName: string, shopName: string, livreurPhone: string): string {
  const name = livreurName.trim();
  return `Bonjour${name ? ` ${name}` : ''}, j’ai commandé chez ${shopName.trim()} et je vous ai choisi pour me livrer.\n\n`
    + `1. Installez l’appli ELM Boutique : ${getPublicSiteUrl()}/telecharger\n`
    + `2. Ouvrez « Espace partenaire › Connexion livreur par numéro » avec ce numéro (${livreurPhone}).\n\n`
    + 'La commande vous attend 7 jours dans « Mes livraisons ». La livraison se règle entre nous.';
}

/** Livreur à inviter, gardé pour l'onglet entre le checkout et la confirmation */
export interface LivreurInvite { name: string; phone: string; shop: string }

const INVITE_KEY = 'elm-livreur-invite:';

export function rememberLivreurInvite(orderToken: string, invite: LivreurInvite): void {
  try {
    sessionStorage.setItem(INVITE_KEY + orderToken, JSON.stringify(invite));
  } catch {
    // Stockage refusé (navigation privée) : pas de bouton d'invitation
  }
}

export function readLivreurInvite(orderToken: string): LivreurInvite | null {
  try {
    const raw = sessionStorage.getItem(INVITE_KEY + orderToken);
    const value = raw ? JSON.parse(raw) as Partial<LivreurInvite> : null;
    return value?.phone ? { name: value.name ?? '', phone: value.phone, shop: value.shop ?? '' } : null;
  } catch {
    return null;
  }
}

/** Ouvre WhatsApp sur le numéro du livreur, invitation écrite */
export function sendLivreurInvite(invite: LivreurInvite): void {
  triggerWhatsAppShare(invite.phone, livreurInviteMessage(invite.name, invite.shop, invite.phone));
}
