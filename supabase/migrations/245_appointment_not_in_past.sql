-- Rendez-vous : refuser un moment déjà passé aujourd'hui.
--
-- request_appointment (migration 185) ne refusait qu'une DATE passée : « aujourd'hui,
-- matin » demandé à 15 h, ou une heure précise de 9 h demandée à 15 h, étaient
-- acceptés (anciennes versions de l'app). L'app refuse désormais ces choix elle-même,
-- avec des marges (créneau : encore 1 h ; heure précise : au moins 30 min après
-- maintenant). Le serveur est volontairement plus souple — créneau refusé une fois
-- TERMINÉ, heure précise refusée passée de plus de 5 min — pour ne jamais refuser ce
-- que l'app a laissé passer à cause d'une horloge de téléphone un peu décalée.
--
-- Le « maintenant » et « aujourd'hui » sont ceux de l'établissement (businesses.timezone,
-- migration 091), y compris pour la vérification de date existante, qui utilisait
-- current_date (horloge du serveur, UTC).
--
-- Fins de créneau : mêmes heures que l'app (AppointmentSlot.endHour) — matin 12 h,
-- après-midi 17 h, fin de journée 20 h. Changer les deux ensemble.
--
-- Erreur : message lisible tel quel par le client (l'app l'affiche), HINT
-- 'appointment_past' pour les écrans qui veulent la reconnaître.
--
-- Même signature : CREATE OR REPLACE garde les droits (GRANT de 185) ; ils sont
-- redonnés ci-dessous par sécurité.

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
  v_tz           text;
  v_now          timestamp;  -- heure locale de l'établissement, sans fuseau
  v_today        date;
  v_slot_end     time;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM businesses WHERE id = p_business_id)
     OR public.is_business_blocked(p_business_id) THEN
    RAISE EXCEPTION 'Établissement introuvable';
  END IF;
  -- Seuls les établissements qui proposent des prestations en ligne prennent des RDV
  IF NOT EXISTS (SELECT 1 FROM service_catalog WHERE business_id = p_business_id AND is_active) THEN
    RAISE EXCEPTION 'Cet établissement ne prend pas de rendez-vous en ligne.';
  END IF;

  -- Heure locale de l'établissement ; fuseau inconnu ou vide : Dakar (défaut de 091)
  SELECT coalesce(nullif(btrim(timezone), ''), 'Africa/Dakar') INTO v_tz
    FROM businesses WHERE id = p_business_id;
  BEGIN
    v_now := now() AT TIME ZONE v_tz;
  EXCEPTION WHEN invalid_parameter_value THEN
    v_now := now() AT TIME ZONE 'Africa/Dakar';
  END;
  v_today := v_now::date;

  IF p_requested_date IS NULL OR p_requested_date < v_today OR p_requested_date > v_today + 90 THEN
    RAISE EXCEPTION 'Choisissez une date dans les 3 prochains mois.';
  END IF;

  -- Aujourd'hui : le moment demandé ne doit pas être déjà passé
  IF p_requested_date = v_today THEN
    IF p_requested_slot = 'exact' THEN
      IF p_requested_time IS NOT NULL AND p_requested_time < (v_now - interval '5 minutes')::time
         -- Juste après minuit, « maintenant − 5 min » est encore la veille : rien n'est passé
         AND v_now::time >= time '00:05' THEN
        RAISE EXCEPTION 'Cette heure est déjà passée. Choisissez une heure plus tard ou un autre jour.'
          USING HINT = 'appointment_past';
      END IF;
    ELSE
      v_slot_end := CASE p_requested_slot
        WHEN 'morning'   THEN time '12:00'
        WHEN 'afternoon' THEN time '17:00'
        WHEN 'evening'   THEN time '20:00'
      END;
      IF v_slot_end IS NOT NULL AND v_now::time >= v_slot_end THEN
        RAISE EXCEPTION 'Ce créneau est déjà passé pour aujourd''hui. Choisissez un autre créneau ou un autre jour.'
          USING HINT = 'appointment_past';
      END IF;
    END IF;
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
