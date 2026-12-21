/**
 * Abonnement expiré : les commandes déjà passées se terminent (encaisser, livrer,
 * rembourser). La boutique garde ses commandes, le livreur ses livraisons ; tout le
 * reste renvoie à /billing. Les nouvelles demandes en ligne sont refusées par le
 * serveur (migration 253).
 */
const OPEN_WHEN_EXPIRED = ['/orders', '/mes-livraisons'];

export function isOpenWhenExpired(pathname: string): boolean {
  return OPEN_WHEN_EXPIRED.some((p) => pathname === p || pathname.startsWith(`${p}/`));
}
