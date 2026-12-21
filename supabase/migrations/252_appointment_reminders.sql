-- ============================================================================
-- Migration 252 : rappels à la boutique pour une demande de rendez-vous sans réponse
--
-- Une demande ne prévenait la boutique qu'une fois, à son arrivée (186) : oubliée, elle
-- restait « En attente de réponse » jusqu'à devenir « Sans réponse » (246). Deux rappels
-- au plus par demande, toujours AVANT le moment demandé :
--   * 'reminder'  : 3 h après la demande ;
--   * 'last_call' : 3 h avant le moment demandé (la veille à 18 h si cela tombe avant 8 h),
--     et au moins 30 min après la demande.
-- Envoyés entre 8 h et 20 h, heure de la boutique. Si les deux sont dus, seul le dernier part.
--
-- Table à part (pas de colonne dans appointments) : un rappel n'est pas un changement du
-- rendez-vous (updated_at, déclencheurs, lecture par l'équipe).
-- L'envoi passe par /api/client-push/shop-alert ({ appointmentId, event }), même
-- notification « shop-rdv-<id> » que la demande : elle disparaît dès que la boutique répond.
-- Toutes les 15 min par pg_cron. À appliquer APRÈS la 251. Rejouable.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.appointment_reminders (
  appointment_id uuid        PRIMARY KEY REFERENCES public.appointments(id) ON DELETE CASCADE,
  reminded_at    timestamptz,
  last_call_at   timestamptz
);
-- Aucun accès direct : seule la tâche planifiée l'utilise
ALTER TABLE public.appointment_reminders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.appointment_reminders FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.appointment_reminders TO service_role;

CREATE INDEX IF NOT EXISTS idx_appointments_requested
  ON public.appointments(requested_date) WHERE status = 'requested';

-- Heure locale d'un établissement ; fuseau vide ou inconnu : Dakar (comme la 246)
CREATE OR REPLACE FUNCTION public._shop_local_time(p_at timestamptz, p_timezone text)
RETURNS timestamp
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
BEGIN
  RETURN p_at AT TIME ZONE coalesce(nullif(btrim(p_timezone), ''), 'Africa/Dakar');
EXCEPTION WHEN invalid_parameter_value THEN
  RETURN p_at AT TIME ZONE 'Africa/Dakar';
END;
$$;
REVOKE ALL ON FUNCTION public._shop_local_time(timestamptz, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._shop_local_time(timestamptz, text) TO service_role;

-- Renvoie le nombre de rappels envoyés. p_now : pour les tests.
CREATE OR REPLACE FUNCTION public.send_appointment_reminders(p_now timestamptz DEFAULT now())
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r           record;
  v_start     timestamp;  -- début du moment demandé (heure locale)
  v_end       timestamp;  -- après : plus de rappel
  v_call      timestamp;  -- à partir de quand le dernier rappel est dû
  v_last_call boolean;
  v_sent      integer := 0;
BEGIN
  FOR r IN
    SELECT a.id, a.business_id, a.requested_date, a.requested_slot, a.requested_time, a.created_at,
           m.reminded_at, m.last_call_at,
           public._shop_local_time(p_now, b.timezone) AS local_now
      FROM appointments a
      JOIN businesses b ON b.id = a.business_id
      LEFT JOIN appointment_reminders m ON m.appointment_id = a.id
     WHERE a.status = 'requested'
       AND a.requested_date >= (p_now - interval '1 day')::date
       AND a.created_at <= p_now - interval '30 minutes'
       AND m.last_call_at IS NULL
     ORDER BY a.requested_date, a.created_at
  LOOP
    CONTINUE WHEN r.local_now::time < time '08:00' OR r.local_now::time >= time '20:00';

    v_start := r.requested_date + CASE r.requested_slot
      WHEN 'morning'   THEN time '08:00'
      WHEN 'afternoon' THEN time '12:00'
      WHEN 'evening'   THEN time '17:00'
      ELSE r.requested_time
    END;
    -- Mêmes fins de créneau que request_appointment (246)
    v_end := CASE r.requested_slot
      WHEN 'morning'   THEN r.requested_date + time '12:00'
      WHEN 'afternoon' THEN r.requested_date + time '17:00'
      WHEN 'evening'   THEN r.requested_date + time '20:00'
      ELSE v_start
    END;
    CONTINUE WHEN r.local_now >= v_end;

    v_call := v_start - interval '3 hours';
    IF v_call < r.requested_date + time '08:00' THEN
      v_call := r.requested_date - 1 + time '18:00';
    END IF;
    v_last_call := r.local_now >= v_call;
    CONTINUE WHEN NOT v_last_call
      AND (r.reminded_at IS NOT NULL OR r.created_at > p_now - interval '3 hours');
    CONTINUE WHEN NOT public._shop_has_alert_targets(r.business_id);

    INSERT INTO appointment_reminders AS m (appointment_id, reminded_at, last_call_at)
    VALUES (r.id, p_now, CASE WHEN v_last_call THEN p_now END)
    ON CONFLICT (appointment_id) DO UPDATE
      SET reminded_at  = COALESCE(m.reminded_at, EXCLUDED.reminded_at),
          last_call_at = EXCLUDED.last_call_at;
    PERFORM public._post_shop_alert(jsonb_build_object(
      'appointmentId', r.id, 'event', CASE WHEN v_last_call THEN 'last_call' ELSE 'reminder' END));
    v_sent := v_sent + 1;
    EXIT WHEN v_sent >= 200;  -- le reste au passage suivant
  END LOOP;
  RETURN v_sent;
END;
$$;
REVOKE ALL ON FUNCTION public.send_appointment_reminders(timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.send_appointment_reminders(timestamptz) TO service_role;

DO $cron$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobname) FROM cron.job WHERE jobname = 'appointment-reminders';
    PERFORM cron.schedule('appointment-reminders', '*/15 * * * *', 'SELECT public.send_appointment_reminders()');
  ELSE
    RAISE NOTICE 'pg_cron absent : rappels de rendez-vous non planifiés';
  END IF;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'Rappels de rendez-vous non planifiés : %', SQLERRM;
END
$cron$;
