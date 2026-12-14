/**
 * Position du livreur au moment de « Livrée » (migration 215) : son choix sur cet
 * appareil, fait dans « Mes livraisons ». La position se lit avec readCurrentPosition,
 * jamais pendant le trajet.
 */

const key = (userId: string) => `elm-handover-location:${userId}`;

/** Choix du livreur sur cet appareil ; null : pas encore demandé */
export function handoverLocationChoice(userId: string): boolean | null {
  try {
    const value = localStorage.getItem(key(userId));
    return value === null ? null : value === '1';
  } catch {
    return false;
  }
}

export function setHandoverLocationChoice(userId: string, on: boolean): void {
  try { localStorage.setItem(key(userId), on ? '1' : '0'); } catch { /* stockage bloqué */ }
}
