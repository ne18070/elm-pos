'use client';

import { useEffect, useState } from 'react';
import { getPointsToReturn } from '@services/supabase/loyalty';

/**
 * Points de fidélité que l'annulation rendra au client (migration 225).
 * 0 tant qu'on ne le sait pas, ou en cas d'erreur : l'écran ne promet alors rien.
 * D'anciennes ventes ont un paiement en points sans retrait : il n'y a rien à rendre.
 */
export function usePointsToReturn(
  source: 'order_id' | 'service_order_id',
  id: string,
  payments: Array<{ method: string }> | undefined,
): number {
  const [points, setPoints] = useState(0);
  const paidWithPoints = payments?.some((p) => p.method === 'loyalty') ?? false;

  useEffect(() => {
    setPoints(0);
    if (!paidWithPoints) return;
    let stale = false;
    getPointsToReturn(source, id).then((n) => { if (!stale) setPoints(n); }).catch(() => {});
    return () => { stale = true; };
  }, [source, id, paidWithPoints]);

  return points;
}
