'use client';

import { useEffect, useRef } from 'react';

/**
 * Relit des données tant que la page est affichée : à intervalle régulier et au
 * retour sur l'onglet. Pour les pages publiques ouvertes par un lien à jeton :
 * elles n'ont pas de temps réel, un visiteur ne pouvant lire aucune table (268).
 */
export function useRefreshWhileVisible(refresh: () => void, everyMs: number, enabled: boolean) {
  const latest = useRef(refresh);
  useEffect(() => { latest.current = refresh; });

  useEffect(() => {
    if (!enabled) return;
    const run = () => { if (document.visibilityState === 'visible') latest.current(); };
    const timer = setInterval(run, everyMs);
    document.addEventListener('visibilitychange', run);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', run);
    };
  }, [everyMs, enabled]);
}
