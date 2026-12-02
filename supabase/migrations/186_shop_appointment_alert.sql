-- ============================================================================
-- Migration 186 : alerte à la boutique quand une demande de rendez-vous arrive
--
-- À chaque demande (appointments, migration 185), /api/client-push/shop-alert
-- prévient la boutique :
--   * navigateurs du dashboard abonnés aux notifications (push_subscriptions,
--     migration 015 — Web Push) ;
--   * téléphones des responsables connectés à l'espace partenaire de l'app ELM
--     Boutique (partner_push_devices, ci-dessous — FCM).
--
-- Événements : nouvelle demande (INSERT), le client accepte une proposition ou
-- annule (UPDATE avec last_actor = 'client').
--
-- Destinataires (shop_alert_recipients) : membres encore en poste uniquement —
-- owner / admin / manager pour les téléphones, tout membre pour le dashboard.
--
-- Déclenchement : trigger AFTER INSERT OR UPDATE, pg_net, même secret Vault que
-- les notifications client (client_push_notify_url → …/shop-alert).
-- ============================================================================

-- ── Téléphones de l'espace partenaire ───────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.partner_push_devices (
  user_id      uuid        NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  business_id  uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  fcm_token    text        NOT NULL,
  platform     text        NOT NULL CHECK (platform IN ('android', 'ios')),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (business_id, fcm_token)
);

CREATE INDEX IF NOT EXISTS idx_partner_push_devices_token ON public.partner_push_devices(fcm_token);

ALTER TABLE public.partner_push_devices ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.partner_push_devices TO authenticated;
GRANT ALL ON TABLE public.partner_push_devices TO service_role;

-- Un téléphone reçoit les alertes de la boutique choisie dans l'espace partenaire.
-- Rôles : ceux de l'espace partenaire (owner / admin / manager — migration 178).
CREATE OR REPLACE FUNCTION public.register_partner_push_device(
  p_business_id uuid,
  p_fcm_token   text,
  p_platform    text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_platform NOT IN ('android', 'ios') OR length(coalesce(p_fcm_token, '')) < 20 THEN
    RAISE EXCEPTION 'Appareil invalide';
  END IF;
  IF NOT public._is_client_app_manager(p_business_id, auth.uid()) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux responsables de l''établissement';
  END IF;
  -- Un téléphone suit une seule boutique : celle ouverte en dernier
  DELETE FROM partner_push_devices WHERE fcm_token = p_fcm_token AND business_id <> p_business_id;
  INSERT INTO partner_push_devices (user_id, business_id, fcm_token, platform)
  VALUES (auth.uid(), p_business_id, p_fcm_token, p_platform)
  ON CONFLICT (business_id, fcm_token)
  DO UPDATE SET user_id = EXCLUDED.user_id, platform = EXCLUDED.platform, updated_at = now();
END;
$$;

GRANT EXECUTE ON FUNCTION public.register_partner_push_device(uuid, text, text) TO authenticated, service_role;

-- Déconnexion de l'espace partenaire : ce téléphone ne reçoit plus d'alertes du compte
CREATE OR REPLACE FUNCTION public.unregister_partner_push_device(p_fcm_token text)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  DELETE FROM partner_push_devices WHERE fcm_token = p_fcm_token AND user_id = auth.uid();
$$;

GRANT EXECUTE ON FUNCTION public.unregister_partner_push_device(text) TO authenticated, service_role;

-- ── Destinataires d'une alerte (appelée par /api/client-push/shop-alert) ─────
-- Filtre les lignes périmées : membre retiré, rôle rétrogradé, déconnexion hors ligne.
CREATE OR REPLACE FUNCTION public.shop_alert_recipients(p_business_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', coalesce((
      SELECT jsonb_agg(DISTINCT d.fcm_token)
        FROM partner_push_devices d
       WHERE d.business_id = p_business_id
         AND public._is_client_app_manager(p_business_id, d.user_id)
    ), '[]'::jsonb),
    'web', coalesce((
      SELECT jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth))
        FROM push_subscriptions s
       WHERE s.business_id = p_business_id
         AND public._is_business_member(p_business_id, s.user_id)
    ), '[]'::jsonb)
  );
$$;

REVOKE ALL ON FUNCTION public.shop_alert_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.shop_alert_recipients(uuid) TO service_role;

-- ── Trigger : nouvelle demande / réponse du client → alerte ─────────────────
CREATE EXTENSION IF NOT EXISTS pg_net;

CREATE OR REPLACE FUNCTION public._alert_shop_new_appointment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
  v_event  text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_event := 'requested';
  ELSIF NEW.last_actor = 'client' AND NEW.status = 'cancelled' THEN
    v_event := 'cancelled';
  ELSIF NEW.last_actor = 'client' AND NEW.status = 'confirmed' THEN
    v_event := 'accepted';
  ELSE
    RETURN NEW;
  END IF;

  -- Personne à prévenir : pas d'appel
  IF NOT EXISTS (SELECT 1 FROM partner_push_devices WHERE business_id = NEW.business_id)
     AND NOT EXISTS (SELECT 1 FROM push_subscriptions WHERE business_id = NEW.business_id) THEN
    RETURN NEW;
  END IF;

  BEGIN
    SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
    SELECT decrypted_secret INTO v_secret
      FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
    IF v_url IS NULL OR v_secret IS NULL THEN
      RETURN NEW;
    END IF;
    PERFORM net.http_post(
      url     := regexp_replace(v_url, '/notify/?$', '/shop-alert'),
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
      body    := jsonb_build_object('appointmentId', NEW.id, 'event', v_event)
    );
  EXCEPTION WHEN OTHERS THEN
    -- Une alerte ne doit jamais empêcher l'enregistrement de la demande
    RAISE WARNING 'Alerte boutique ignorée : %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._alert_shop_new_appointment() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_appointments_shop_alert ON public.appointments;
CREATE TRIGGER trg_appointments_shop_alert
  AFTER INSERT ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public._alert_shop_new_appointment();

DROP TRIGGER IF EXISTS trg_appointments_shop_alert_update ON public.appointments;
CREATE TRIGGER trg_appointments_shop_alert_update
  AFTER UPDATE OF status ON public.appointments
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION public._alert_shop_new_appointment();
