/**
 * Identifiant de l'envoi d'une commande en ligne (migration 255), gardé jusqu'à la réponse
 * du serveur : renvoyer la commande après une coupure réseau retrouve celle déjà créée au
 * lieu d'en créer une seconde. Oublié après une heure : une commande passée plus tard est
 * une nouvelle commande. Même règle que l'appli (`LocalStore.orderRequestId`).
 */
const KEY = 'elm-order-request:';
const MAX_AGE_MS = 60 * 60 * 1000;

/** undefined : navigateur trop ancien, la commande part sans identifiant (comme avant) */
export function orderRequestId(businessId: string): string | undefined {
  try {
    const saved = JSON.parse(localStorage.getItem(KEY + businessId) ?? 'null') as { id?: string; at?: number } | null;
    if (saved?.id && saved.at && Math.abs(Date.now() - saved.at) < MAX_AGE_MS) return saved.id;
    const id = crypto.randomUUID();
    localStorage.setItem(KEY + businessId, JSON.stringify({ id, at: Date.now() }));
    return id;
  } catch {
    return undefined;
  }
}

/** Réponse reçue : la prochaine commande sera une nouvelle commande */
export function clearOrderRequest(businessId: string): void {
  try {
    localStorage.removeItem(KEY + businessId);
  } catch {
    // Stockage refusé : rien n'était gardé
  }
}

const CHANGED_KEY = 'elm-order-already-sent:';

/** Commande déjà reçue, modifiée avant d'être renvoyée : dit sur la confirmation */
export function rememberAlreadySent(orderToken: string): void {
  try {
    sessionStorage.setItem(CHANGED_KEY + orderToken, '1');
  } catch {
    // Stockage refusé : la confirmation montre quand même la commande reçue
  }
}

export function wasAlreadySent(orderToken: string): boolean {
  try {
    return sessionStorage.getItem(CHANGED_KEY + orderToken) === '1';
  } catch {
    return false;
  }
}
