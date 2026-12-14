import type { DeliveryZone } from '@services/supabase/boutique';

/** Ligne de saisie d'un tarif par distance (migration 216) */
export interface ZoneRow { km: string; fee: string }

/** Limite de _valid_delivery_zones */
export const MAX_DELIVERY_ZONES = 6;

/**
 * Tarifs saisis, du plus proche au plus loin, ou l'erreur à afficher. `fallback` : frais
 * « plus loin, ou sans position » — moins cher que les distances, il suffirait au
 * client de ne pas donner sa position.
 */
export function parseDeliveryZones(
  rows: ZoneRow[], fallback: number | null,
): { zones: DeliveryZone[] } | { error: string } {
  const zones: DeliveryZone[] = [];
  for (const row of rows) {
    const km = Number(row.km);
    const fee = Number(row.fee);
    if (!row.km.trim() || !(km > 0 && km <= 500)) return { error: 'Frais par distance : indiquez chaque distance en km, ex. 3' };
    if (!row.fee.trim() || !(fee >= 0)) return { error: `Frais par distance : indiquez les frais jusqu'à ${km} km (0 = gratuit)` };
    if (zones.some((z) => z.km === km)) return { error: `Frais par distance : ${km} km est saisi deux fois` };
    zones.push({ km, fee });
  }
  zones.sort((a, b) => a.km - b.km);
  const highest = Math.max(0, ...zones.map((z) => z.fee));
  if (fallback !== null && fallback < highest) {
    return { error: `« Plus loin, ou sans position » : au moins ${highest}, votre tarif le plus élevé. Sinon, un client paierait moins en ne donnant pas sa position` };
  }
  return { zones };
}
