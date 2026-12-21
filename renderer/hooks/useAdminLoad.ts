import { useCallback, useEffect, useRef, useState } from 'react';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';

/**
 * Chargement d'un onglet du backoffice, lancé à l'ouverture puis par `reload`.
 * - `failed` : rien n'a encore pu être chargé → afficher `LoadError`.
 * - Une actualisation ratée garde les données affichées et prévient par un message.
 */
export function useAdminLoad(load: () => Promise<void>) {
  const latest = useRef(load);
  latest.current = load;
  const loadedOnce = useRef(false);
  const [refreshing, setRefreshing] = useState(true);
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);

  const reload = useCallback(async () => {
    setRefreshing(true);
    try {
      await latest.current();
      loadedOnce.current = true;
      setLoaded(true);
      setFailed(false);
    } catch (e) {
      console.error(e);
      if (loadedOnce.current) {
        useNotificationStore.getState().error(`Actualisation impossible. ${toUserError(e)}`);
      } else {
        setFailed(true);
      }
    } finally {
      setRefreshing(false);
    }
  }, []);

  useEffect(() => { reload(); }, [reload]);

  return { loading: !loaded && !failed, failed, refreshing, reload };
}
