'use client';

import { useEffect, useRef } from 'react';
import { getOrderAlertStates } from '@services/supabase/orders';
import { getAppointmentStatuses } from '@services/supabase/appointments';
import { getReservationStatuses } from '@services/supabase/hotel';
import { getAwaitingProblemIds } from '@services/supabase/order-problems';
import {
  APPOINTMENT_ALERT_PREFIX, FAILURE_ALERT_PREFIX, HOTEL_ALERT_PREFIX, ORDER_ALERT_PREFIX, PROBLEM_ALERT_PREFIX,
  appointmentAlertDone, failureAlertDone, hotelAlertDone, orderAlertDone, shownAlerts,
} from '@/lib/alert-cleanup';

/**
 * Ferme les alertes Web Push déjà traitées (ici, sur un autre poste ou dans l'appli) :
 * à l'ouverture, à chaque changement de commande (temps réel) et au retour sur la
 * fenêtre. Sans réseau ou sans droit de lecture, rien n'est fermé.
 */
export function useAlertCleanup(enabled: boolean) {
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    if (!enabled) return;
    let running = false;

    const sweep = async () => {
      if (running) return;
      running = true;
      try {
        const orders = await shownAlerts(ORDER_ALERT_PREFIX);
        const failures = await shownAlerts(FAILURE_ALERT_PREFIX);
        if (orders.length + failures.length > 0) {
          const ids = [...new Set([...orders, ...failures].map((a) => a.id))];
          const states = new Map((await getOrderAlertStates(ids)).map((o) => [o.id, o]));
          for (const a of orders) if (orderAlertDone(states.get(a.id))) a.close();
          for (const a of failures) if (failureAlertDone(states.get(a.id))) a.close();
        }
        const problems = await shownAlerts(PROBLEM_ALERT_PREFIX);
        if (problems.length > 0) {
          const awaiting = await getAwaitingProblemIds(problems.map((a) => a.id));
          for (const a of problems) if (!awaiting.has(a.id)) a.close();
        }
        const rdv = await shownAlerts(APPOINTMENT_ALERT_PREFIX);
        if (rdv.length > 0) {
          const statuses = await getAppointmentStatuses(rdv.map((a) => a.id));
          for (const a of rdv) if (appointmentAlertDone(statuses.get(a.id))) a.close();
        }
        const hotel = await shownAlerts(HOTEL_ALERT_PREFIX);
        if (hotel.length > 0) {
          const statuses = await getReservationStatuses(hotel.map((a) => a.id));
          for (const a of hotel) if (hotelAlertDone(statuses.get(a.id))) a.close();
        }
      } catch {
        /* hors ligne : on réessaiera au prochain changement */
      } finally {
        running = false;
      }
    };

    // Une rafale de changements (paiement + articles) → un seul passage
    const schedule = () => {
      if (timer.current) clearTimeout(timer.current);
      timer.current = setTimeout(sweep, 1000);
    };
    const onVisible = () => { if (document.visibilityState === 'visible') schedule(); };

    sweep();
    window.addEventListener('elm-pos:orders:changed', schedule);
    window.addEventListener('focus', schedule);
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      window.removeEventListener('elm-pos:orders:changed', schedule);
      window.removeEventListener('focus', schedule);
      document.removeEventListener('visibilitychange', onVisible);
      if (timer.current) clearTimeout(timer.current);
    };
  }, [enabled]);
}
