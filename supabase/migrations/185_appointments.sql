-- ============================================================================
-- Migration 185 : demandes de rendez-vous (salons, garages, ateliers…)
--
-- Modèle « demande + confirmation » : le client (app ELM Boutique, sans compte)
-- choisit une prestation, un jour et un créneau souhaité ; la boutique confirme
-- (heure fixée), propose une autre heure ou refuse — depuis l'espace partenaire de
-- l'app ou le dashboard web (module Services). Le client accepte une proposition
-- ou annule. Pas d'agenda à paramétrer.
--
-- Statuts : requested → confirmed | proposed | declined ; proposed → confirmed
-- (client accepte) ; requested / proposed / confirmed → cancelled (client) ;
-- confirmed → done | no_show (boutique).
--
-- Accès client par le jeton public du rendez-vous (comme les commandes en ligne) ;
-- notifications par /api/client-push/appointment-notify (trigger pg_net, même
-- secret Vault que les ordres de service).
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.appointments (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  token            uuid        NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  business_id      uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  service_item_id  uuid        REFERENCES public.service_catalog(id) ON DELETE SET NULL,
  service_name     text        CHECK (char_length(service_name) <= 200),
  client_name      text        NOT NULL CHECK (char_length(btrim(client_name)) BETWEEN 2 AND 120),
  client_phone     text        NOT NULL CHECK (char_length(client_phone) <= 30),
  requested_date   date        NOT NULL,
  requested_slot   text        NOT NULL CHECK (requested_slot IN ('morning', 'afternoon', 'evening', 'exact')),
  requested_time   time,
  client_note      text        CHECK (char_length(client_note) <= 500),
  status           text        NOT NULL DEFAULT 'requested'
                   CHECK (status IN ('requested', 'confirmed', 'proposed', 'declined', 'cancelled', 'done', 'no_show')),
  scheduled_at     timestamptz,
  shop_message     text        CHECK (char_length(shop_message) <= 500),
  responded_by     uuid        REFERENCES public.users(id) ON DELETE SET NULL,
  -- Auteur du dernier changement : décide qui prévenir (shop → client, client → boutique)
  last_actor       text        CHECK (last_actor IN ('client', 'shop')),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CHECK (requested_slot <> 'exact' OR requested_time IS NOT NULL)
);

CREATE INDEX IF NOT EXISTS idx_appointments_business_status
  ON public.appointments(business_id, status, requested_date);
CREATE INDEX IF NOT EXISTS idx_appointments_business_scheduled
  ON public.appointments(business_id, scheduled_at);

ALTER TABLE public.appointments ENABLE ROW LEVEL SECURITY;

-- Membres de l'établissement : lecture. Écriture uniquement par les RPC (transitions contrôlées).
DROP POLICY IF EXISTS "appointments_member_select" ON public.appointments;
CREATE POLICY "appointments_member_select" ON public.appointments
  FOR SELECT TO authenticated
  USING (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()));

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.appointments TO authenticated;
GRANT ALL ON TABLE public.appointments TO service_role;

CREATE OR REPLACE FUNCTION public._appointments_touch()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_appointments_touch ON public.appointments;
CREATE TRIGGER trg_appointments_touch
  BEFORE UPDATE ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public._appointments_touch();

-- ── Vue publique d'un rendez-vous (par jeton) ───────────────────────────────
CREATE OR REPLACE FUNCTION public._appointment_json(a public.appointments)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'id',             a.id,
    'token',          a.token,
    'business_id',    a.business_id,
    'business_name',  b.name,
    'logo_url',       b.logo_url,
    'business_phone', b.phone,
    'service_name',   a.service_name,
    'client_name',    a.client_name,
    'requested_date', a.requested_date,
    'requested_slot', a.requested_slot,
    'requested_time', a.requested_time,
    'client_note',    a.client_note,
    'status',         a.status,
    'scheduled_at',   a.scheduled_at,
    'shop_message',   a.shop_message,
    'created_at',     a.created_at,
    'updated_at',     a.updated_at
  )
  FROM businesses b WHERE b.id = a.business_id;
$$;

REVOKE ALL ON FUNCTION public._appointment_json(public.appointments) FROM PUBLIC, anon, authenticated;

-- ── Client : demander un rendez-vous ────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.request_appointment(
  p_business_id     uuid,
  p_client_name     text,
  p_client_phone    text,
  p_requested_date  date,
  p_requested_slot  text,
  p_requested_time  time DEFAULT NULL,
  p_service_item_id uuid DEFAULT NULL,
  p_client_note     text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_service_name text;
  v_row          appointments;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM businesses WHERE id = p_business_id)
     OR public.is_business_blocked(p_business_id) THEN
    RAISE EXCEPTION 'Établissement introuvable';
  END IF;
  -- Seuls les établissements qui proposent des prestations en ligne prennent des RDV
  IF NOT EXISTS (SELECT 1 FROM service_catalog WHERE business_id = p_business_id AND is_active) THEN
    RAISE EXCEPTION 'Cet établissement ne prend pas de rendez-vous en ligne.';
  END IF;
  IF p_requested_date < current_date OR p_requested_date > current_date + 90 THEN
    RAISE EXCEPTION 'Choisissez une date dans les 3 prochains mois.';
  END IF;
  IF length(public.normalize_phone(p_client_phone)) < 8 THEN
    RAISE EXCEPTION 'Numéro de téléphone invalide.';
  END IF;
  -- Anti-abus : 3 demandes en attente au plus par numéro et par établissement
  IF (SELECT count(*) FROM appointments
       WHERE business_id = p_business_id
         AND public.normalize_phone(client_phone) = public.normalize_phone(p_client_phone)
         AND status IN ('requested', 'proposed')) >= 3 THEN
    RAISE EXCEPTION 'Vous avez déjà 3 demandes en attente chez cet établissement.';
  END IF;
  -- Anti-abus (numéros changeants) : 20 demandes par heure au plus par établissement
  IF (SELECT count(*) FROM appointments
       WHERE business_id = p_business_id
         AND created_at > now() - interval '1 hour') >= 20 THEN
    RAISE EXCEPTION 'Trop de demandes reçues par cet établissement, réessayez dans un moment.';
  END IF;

  IF p_service_item_id IS NOT NULL THEN
    SELECT name INTO v_service_name FROM service_catalog
     WHERE id = p_service_item_id AND business_id = p_business_id AND is_active;
    IF v_service_name IS NULL THEN
      RAISE EXCEPTION 'Cette prestation n''est plus proposée.';
    END IF;
  END IF;

  INSERT INTO appointments (
    business_id, service_item_id, service_name, client_name, client_phone,
    requested_date, requested_slot, requested_time, client_note
  ) VALUES (
    p_business_id, p_service_item_id, v_service_name, btrim(p_client_name), btrim(p_client_phone),
    p_requested_date, p_requested_slot,
    CASE WHEN p_requested_slot = 'exact' THEN p_requested_time END,
    nullif(btrim(coalesce(p_client_note, '')), '')
  )
  RETURNING * INTO v_row;

  RETURN public._appointment_json(v_row);
END;
$$;

GRANT EXECUTE ON FUNCTION public.request_appointment(uuid, text, text, date, text, time, uuid, text)
  TO anon, authenticated, service_role;

-- ── Client : lire, accepter une proposition, annuler ────────────────────────
CREATE OR REPLACE FUNCTION public.get_appointment(p_token uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public._appointment_json(a) FROM appointments a WHERE a.token = p_token;
$$;

GRANT EXECUTE ON FUNCTION public.get_appointment(uuid) TO anon, authenticated, service_role;

-- accept : p_expected_scheduled_at = l'horaire affiché au client ; refusé si la
-- boutique a proposé autre chose entre-temps.
CREATE OR REPLACE FUNCTION public.client_respond_appointment(
  p_token                 uuid,
  p_action                text,
  p_expected_scheduled_at timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row appointments;
BEGIN
  SELECT * INTO v_row FROM appointments WHERE token = p_token FOR UPDATE;
  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'Rendez-vous introuvable';
  END IF;

  IF p_action = 'accept' THEN
    IF v_row.status <> 'proposed' THEN
      RAISE EXCEPTION 'Aucune proposition à accepter.';
    END IF;
    IF p_expected_scheduled_at IS NULL
       OR date_trunc('minute', p_expected_scheduled_at) IS DISTINCT FROM date_trunc('minute', v_row.scheduled_at) THEN
      RAISE EXCEPTION 'L''établissement a changé sa proposition : vérifiez le nouvel horaire.';
    END IF;
    UPDATE appointments SET status = 'confirmed', last_actor = 'client'
     WHERE id = v_row.id RETURNING * INTO v_row;
  ELSIF p_action = 'cancel' THEN
    IF v_row.status NOT IN ('requested', 'proposed', 'confirmed') THEN
      RAISE EXCEPTION 'Ce rendez-vous ne peut plus être annulé.';
    END IF;
    UPDATE appointments SET status = 'cancelled', last_actor = 'client'
     WHERE id = v_row.id RETURNING * INTO v_row;
  ELSE
    RAISE EXCEPTION 'Action inconnue';
  END IF;

  RETURN public._appointment_json(v_row);
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_respond_appointment(uuid, text, timestamptz) TO anon, authenticated, service_role;

-- ── Boutique : répondre ─────────────────────────────────────────────────────
-- confirm (heure obligatoire), propose (autre heure obligatoire), decline (message
-- conseillé), done, no_show.
CREATE OR REPLACE FUNCTION public.respond_appointment(
  p_appointment_id uuid,
  p_action         text,
  p_scheduled_at   timestamptz DEFAULT NULL,
  p_message        text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row  appointments;
  v_next text;
BEGIN
  SELECT * INTO v_row FROM appointments WHERE id = p_appointment_id FOR UPDATE;
  IF v_row.id IS NULL OR NOT public._is_business_member(v_row.business_id, auth.uid()) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: rendez-vous introuvable';
  END IF;

  CASE p_action
    WHEN 'confirm' THEN
      IF v_row.status NOT IN ('requested', 'proposed', 'confirmed') THEN
        RAISE EXCEPTION 'Ce rendez-vous ne peut plus être confirmé.';
      END IF;
      IF p_scheduled_at IS NULL THEN RAISE EXCEPTION 'Indiquez l''heure du rendez-vous.'; END IF;
      v_next := 'confirmed';
    WHEN 'propose' THEN
      IF v_row.status NOT IN ('requested', 'proposed', 'confirmed') THEN
        RAISE EXCEPTION 'Ce rendez-vous est clos.';
      END IF;
      IF p_scheduled_at IS NULL THEN RAISE EXCEPTION 'Indiquez l''heure proposée.'; END IF;
      v_next := 'proposed';
    WHEN 'decline' THEN
      IF v_row.status NOT IN ('requested', 'proposed') THEN
        RAISE EXCEPTION 'Ce rendez-vous ne peut plus être refusé.';
      END IF;
      v_next := 'declined';
    WHEN 'done' THEN
      IF v_row.status <> 'confirmed' THEN RAISE EXCEPTION 'Rendez-vous non confirmé.'; END IF;
      v_next := 'done';
    WHEN 'no_show' THEN
      IF v_row.status <> 'confirmed' THEN RAISE EXCEPTION 'Rendez-vous non confirmé.'; END IF;
      v_next := 'no_show';
    ELSE
      RAISE EXCEPTION 'Action inconnue';
  END CASE;

  IF p_action IN ('confirm', 'propose') AND p_scheduled_at < now() - interval '5 minutes' THEN
    RAISE EXCEPTION 'Cet horaire est déjà passé : choisissez une date à venir.';
  END IF;

  UPDATE appointments
     SET status       = v_next,
         scheduled_at = CASE WHEN p_action IN ('confirm', 'propose') THEN p_scheduled_at ELSE scheduled_at END,
         shop_message = CASE WHEN p_message IS NOT NULL THEN nullif(btrim(p_message), '') ELSE shop_message END,
         responded_by = auth.uid(),
         last_actor   = 'shop'
   WHERE id = v_row.id
   RETURNING * INTO v_row;

  RETURN public._appointment_json(v_row);
END;
$$;

GRANT EXECUTE ON FUNCTION public.respond_appointment(uuid, text, timestamptz, text) TO authenticated, service_role;

-- ── Notifications au client ─────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.appointment_push_devices (
  appointment_id uuid        NOT NULL REFERENCES public.appointments(id) ON DELETE CASCADE,
  fcm_token      text        NOT NULL,
  platform       text        NOT NULL CHECK (platform IN ('android', 'ios')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (appointment_id, fcm_token)
);

ALTER TABLE public.appointment_push_devices ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.appointment_push_devices TO authenticated;
GRANT ALL ON TABLE public.appointment_push_devices TO service_role;

CREATE OR REPLACE FUNCTION public.register_appointment_push_device(
  p_token     uuid,
  p_fcm_token text,
  p_platform  text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_platform NOT IN ('android', 'ios') OR length(coalesce(p_fcm_token, '')) < 20 THEN
    RAISE EXCEPTION 'Appareil invalide';
  END IF;
  SELECT id INTO v_id FROM appointments WHERE token = p_token;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Rendez-vous introuvable'; END IF;
  INSERT INTO appointment_push_devices (appointment_id, fcm_token, platform)
  VALUES (v_id, p_fcm_token, p_platform)
  ON CONFLICT (appointment_id, fcm_token) DO UPDATE SET platform = EXCLUDED.platform;
END;
$$;

GRANT EXECUTE ON FUNCTION public.register_appointment_push_device(uuid, text, text)
  TO anon, authenticated, service_role;

CREATE EXTENSION IF NOT EXISTS pg_net;

-- Réponse de la boutique (confirm / propose / decline) → notification ; les
-- changements faits par le client lui-même ne le notifient pas.
CREATE OR REPLACE FUNCTION public._notify_appointment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  -- Seules les réponses de la boutique notifient le client (pas ses propres actions)
  IF NEW.status NOT IN ('confirmed', 'proposed', 'declined')
     OR NEW.last_actor IS DISTINCT FROM 'shop'
     OR NOT EXISTS (SELECT 1 FROM appointment_push_devices WHERE appointment_id = NEW.id) THEN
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
      url     := regexp_replace(v_url, '/notify/?$', '/appointment-notify'),
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
      body    := jsonb_build_object('appointmentId', NEW.id)
    );
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Notification de rendez-vous ignorée : %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._notify_appointment() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_appointments_notify ON public.appointments;
CREATE TRIGGER trg_appointments_notify
  AFTER UPDATE OF status, scheduled_at, shop_message ON public.appointments
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status
        OR OLD.scheduled_at IS DISTINCT FROM NEW.scheduled_at
        OR OLD.shop_message IS DISTINCT FROM NEW.shop_message)
  EXECUTE FUNCTION public._notify_appointment();

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
