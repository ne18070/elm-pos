/**
 * Badges de la barre latérale du backoffice (demandes, support, modération) :
 * chargés par le layout, rechargés quand une page signale qu'elle a traité un
 * élément — sans quoi le compteur reste figé jusqu'au rechargement.
 */
export const BACKOFFICE_COUNTS_EVENT = 'backoffice:counts-changed';

export function refreshBackofficeCounts(): void {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event(BACKOFFICE_COUNTS_EVENT));
}
