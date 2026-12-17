-- Rendez-vous : les demandes expirées ne bloquent plus le client.
--
-- request_appointment refusait une 4e demande en attente chez un établissement
-- (anti-abus) en comptant TOUTES les demandes 'requested' / 'proposed', même celles
-- dont le jour est passé sans réponse de l'établissement. Un client avec 3 vieilles
-- demandes restées sans réponse ne pouvait donc plus jamais demander de rendez-vous
-- chez lui.
--
-- Ne comptent plus : une demande 'requested' dont le jour demandé est passé (heure
-- locale de l'établissement), une proposition 'proposed' dont l'horaire est passé
-- (ou, sans horaire, dont le jour demandé est passé). Le jour même, la demande compte
-- encore : l'établissement peut y répondre. Même règle que Appointment.isExpired
-- (buyer_app/lib/models/appointment.dart), qui les montre « Sans réponse ».
--
-- Remplace la fonction de la migration 245 (reprise entière, avec ses contrôles
-- d'heure passée) : appliquer 245 avant celle-ci, ou celle-ci seule.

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
  -- Anti-abus : 3 demandes en attente au plus par numéro et par établissement.
  -- Une demande restée sans réponse jusqu'à son jour, ou un horaire proposé passé
  -- sans réponse du client, ne compte plus (même règle que Appointment.isExpired
  -- dans l'app : changer les deux ensemble)
  IF (SELECT count(*) FROM appointments
       WHERE business_id = p_business_id
         AND public.normalize_phone(client_phone) = public.normalize_phone(p_client_phone)
         AND (
           (status = 'requested' AND requested_date >= v_today)
           OR (status = 'proposed' AND CASE
                 WHEN scheduled_at IS NOT NULL THEN scheduled_at >= now()
                 ELSE requested_date >= v_today
               END)
         )) >= 3 THEN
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
