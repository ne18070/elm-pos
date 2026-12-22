/**
 * Identifiant de la création d'établissement à l'onboarding (migration 256), gardé
 * jusqu'au succès : réessayer après une coupure réseau retrouve l'établissement déjà
 * créé au lieu d'en créer un second. Par compte : un autre compte ouvert dans ce
 * navigateur crée le sien. Même règle que l'appli (`pendingBusinessRequestId`).
 */
const KEY = 'elm-business-request:';

/** undefined : stockage refusé ou navigateur trop ancien, la création part sans identifiant */
export function businessRequestId(userId: string): string | undefined {
  try {
    const saved = localStorage.getItem(KEY + userId);
    if (saved) return saved;
    const id = crypto.randomUUID();
    localStorage.setItem(KEY + userId, id);
    return id;
  } catch {
    return undefined;
  }
}

/** Établissement créé : la prochaine création sera une nouvelle création */
export function clearBusinessRequest(userId: string): void {
  try {
    localStorage.removeItem(KEY + userId);
  } catch {
    // Stockage refusé : rien n'était gardé
  }
}
