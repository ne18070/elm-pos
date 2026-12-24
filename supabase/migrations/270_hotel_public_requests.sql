-- ============================================================================
-- Migration 270 : réservation d'hôtel en ligne = une demande que l'hôtel confirme
--
-- Avant (014) : la page publique créait une réservation « confirmée » aussitôt, sans
-- acompte ni contact vérifié : n'importe qui pouvait bloquer toutes les chambres.
-- Le tarif week-end était ignoré, une arrivée déjà passée acceptée, et deux clients
-- pouvaient obtenir la même chambre au même instant.
--
--   * Statuts ajoutés : 'requested' (demande, NE BLOQUE PAS la chambre) et 'declined'
--     (refusée par l'hôtel). respond_hotel_reservation confirme ou refuse ; la
--     disponibilité est vérifiée à ce moment-là.
--   * Demande dont le jour d'arrivée est passé = « Sans réponse » (calculé à la lecture,
--     aucun cron) : ni confirmable, ni comptée dans la limite. Même règle dans
--     domain/hotel-stay.ts (isRequestExpired).
--   * 3 demandes en attente au plus par numéro et par hôtel ; request_id : un renvoi
--     après une coupure rend la demande déjà créée.
--   * Total = _hotel_room_total (vendredi et samedi au tarif week-end), même règle que
--     computeRoomTotal (domain/hotel-stay.ts). expected_total = montant affiché au client,
--     refusé s'il a changé (hint prices_changed).
--   * Abonnement expiré : refusé comme les autres demandes en ligne (253, hint shop_closed).
--   * Alerte de l'équipe : /shop-alert kind 'hotel_reservation' (navigateurs + téléphones).
--   * Fuite fermée : la politique hotel_reservations_public_read laissait tout visiteur
--     lister les réservations en ligne de tous les hôtels, jetons compris (donc nom,
--     téléphone et email par get_public_reservation). get_room_conflicts rendait le nom
--     du client à tout visiteur connaissant une chambre.
--
-- Refus destinés au client : message sans code, code dans HINT (254).
-- À appliquer APRÈS la 253 (indépendante de la 264). Rejouable.
-- ============================================================================

-- ─── 1. Statuts ───────────────────────────────────────────────────────────────

ALTER TABLE public.hotel_reservations DROP CONSTRAINT IF EXISTS chk_res_status;
ALTER TABLE public.hotel_reservations ADD  CONSTRAINT chk_res_status CHECK (
  status IN ('requested', 'declined', 'confirmed', 'checked_in', 'checked_out', 'cancelled', 'no_show'));

ALTER TABLE public.hotel_reservations ADD COLUMN IF NOT EXISTS public_request_id uuid;
CREATE UNIQUE INDEX IF NOT EXISTS uq_hotel_res_public_request
  ON public.hotel_reservations (business_id, public_request_id) WHERE public_request_id IS NOT NULL;

-- ─── 2. Accès publics trop larges ─────────────────────────────────────────────

-- La page publique lit SA réservation par get_public_reservation(token), jamais la table
DROP POLICY IF EXISTS "hotel_reservations_public_read" ON public.hotel_reservations;

-- Appelée par le dashboard seulement : la RLS de l'appelant suffit
ALTER FUNCTION public.get_room_conflicts(uuid, date, date, uuid) SECURITY INVOKER;
REVOKE ALL ON FUNCTION public.get_room_conflicts(uuid, date, date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_room_conflicts(uuid, date, date, uuid) TO authenticated, service_role;

-- ─── 3. Une chambre, une seule réservation à la fois ──────────────────────────

CREATE OR REPLACE FUNCTION public.check_hotel_room_availability()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.status NOT IN ('confirmed', 'checked_in') THEN
    RETURN NEW;
  END IF;
  -- Paiement, prestation, check-in : la chambre est déjà tenue par cette réservation
  IF TG_OP = 'UPDATE' AND OLD.status IN ('confirmed', 'checked_in')
     AND NEW.room_id = OLD.room_id AND NEW.check_in = OLD.check_in AND NEW.check_out = OLD.check_out THEN
    RETURN NEW;
  END IF;

  -- Deux réservations simultanées de la même chambre passent l'une après l'autre :
  -- la seconde voit la première
  PERFORM pg_advisory_xact_lock(hashtextextended('hotel_room:' || NEW.room_id::text, 0));

  IF EXISTS (
    SELECT 1 FROM hotel_reservations
     WHERE room_id   = NEW.room_id
       AND id       <> NEW.id
       AND status   IN ('confirmed', 'checked_in')
       AND check_in  < NEW.check_out
       AND check_out > NEW.check_in
  ) THEN
    -- Code gardé : l'API v1 le reconnaît (409)
    RAISE EXCEPTION 'ROOM_UNAVAILABLE: Cette chambre est déjà réservée sur cette période.'
      USING HINT = 'room_unavailable';
  END IF;
  RETURN NEW;
END;
$$;

-- ─── 4. Prix du séjour ────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public._hotel_room_total(
  p_check_in date, p_check_out date, p_price numeric, p_weekend_price numeric)
RETURNS numeric
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  -- Nuits de vendredi (5) et samedi (6) ; tarif week-end absent ou 0 = tarif normal
  SELECT coalesce(sum(CASE WHEN extract(isodow FROM p_check_in + n) IN (5, 6)
                           THEN coalesce(nullif(p_weekend_price, 0), p_price)
                           ELSE p_price END), 0)
    FROM generate_series(0, (p_check_out - p_check_in) - 1) AS n;
$$;
REVOKE ALL ON FUNCTION public._hotel_room_total(date, date, numeric, numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._hotel_room_total(date, date, numeric, numeric) TO service_role;

-- ─── 5. Chambres proposées ────────────────────────────────────────────────────

-- Le statut du moment (occupée, ménage) ne dit rien d'une date future : avant, une chambre
-- occupée ce soir disparaissait aussi des séjours du mois prochain.
CREATE OR REPLACE FUNCTION public.get_available_rooms(
  p_business_id UUID,
  p_check_in    DATE,
  p_check_out   DATE
)
RETURNS SETOF hotel_rooms
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT r.*
  FROM hotel_rooms r
  JOIN businesses b ON b.id = r.business_id
  WHERE r.business_id = p_business_id
    AND r.is_active   = true
    AND r.status     <> 'maintenance'
    -- Arrivée aujourd'hui : pas une chambre dont l'occupant n'est pas encore parti
    AND (r.status <> 'occupied' OR p_check_in > public._shop_local_time(now(), b.timezone)::date)
    AND NOT EXISTS (
      SELECT 1
      FROM hotel_reservations res
      WHERE res.room_id    = r.id
        AND res.status    IN ('confirmed', 'checked_in')
        AND res.check_in   < p_check_out
        AND res.check_out  > p_check_in
    )
  ORDER BY r.floor NULLS FIRST, r.number;
$$;
GRANT EXECUTE ON FUNCTION public.get_available_rooms(UUID, DATE, DATE) TO anon, authenticated, service_role;

-- ─── 6. Demande du client ─────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.create_public_reservation(p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business  RECORD;
  v_room      RECORD;
  v_existing  RECORD;
  v_guest_id  UUID;
  v_res_id    UUID := gen_random_uuid();
  v_token     UUID := gen_random_uuid();
  v_request   UUID := nullif(p_data->>'request_id', '')::uuid;
  v_check_in  DATE := (p_data->>'check_in')::date;
  v_check_out DATE := (p_data->>'check_out')::date;
  v_guests    INTEGER := coalesce((p_data->>'num_guests')::integer, 1);
  v_name      TEXT := left(btrim(coalesce(p_data->>'guest_name', '')), 120);
  v_phone     TEXT := left(btrim(coalesce(p_data->>'guest_phone', '')), 30);
  v_norm      TEXT := public.normalize_phone(p_data->>'guest_phone');
  v_notes     TEXT := nullif(left(btrim(coalesce(p_data->>'notes', '')), 1000), '');
  v_today     DATE;
  v_total     NUMERIC;
BEGIN
  SELECT id, timezone INTO v_business FROM businesses WHERE id = (p_data->>'business_id')::uuid;
  IF NOT FOUND THEN RAISE EXCEPTION 'Hôtel introuvable.'; END IF;

  -- Un même numéro passe une demande à la fois : la limite et le renvoi sont fiables
  PERFORM pg_advisory_xact_lock(hashtextextended('hotel_request:' || v_business.id::text || coalesce(v_norm, ''), 0));

  -- Déjà reçue (réponse perdue en route) : la même demande, pas une seconde
  IF v_request IS NOT NULL THEN
    SELECT id, confirmation_token, total, check_out - check_in AS nights INTO v_existing
      FROM hotel_reservations
     WHERE business_id = v_business.id AND public_request_id = v_request;
    IF FOUND THEN
      RETURN jsonb_build_object('id', v_existing.id, 'confirmation_token', v_existing.confirmation_token,
                                'total', v_existing.total, 'nights', v_existing.nights);
    END IF;
  END IF;

  IF v_name = '' THEN
    RAISE EXCEPTION 'Indiquez votre nom.' USING HINT = 'guest_name';
  END IF;
  IF length(coalesce(v_norm, '')) < 8 THEN
    RAISE EXCEPTION 'Indiquez un numéro de téléphone valide : l''hôtel vous répondra dessus.' USING HINT = 'guest_phone';
  END IF;

  v_today := public._shop_local_time(now(), v_business.timezone)::date;
  IF v_check_in IS NULL OR v_check_out IS NULL OR v_check_out <= v_check_in THEN
    RAISE EXCEPTION 'La date de départ doit être après la date d''arrivée.' USING HINT = 'dates';
  END IF;
  IF v_check_in < v_today THEN
    RAISE EXCEPTION 'Cette date d''arrivée est déjà passée. Choisissez une autre date.' USING HINT = 'date_past';
  END IF;
  IF v_check_out - v_check_in > 90 THEN
    RAISE EXCEPTION 'Pour un séjour de plus de 90 nuits, contactez directement l''hôtel.' USING HINT = 'dates';
  END IF;

  SELECT id, price_per_night, weekend_price_per_night, capacity, status INTO v_room
    FROM hotel_rooms
   WHERE id = (p_data->>'room_id')::uuid AND business_id = v_business.id AND is_active;
  IF NOT FOUND OR v_room.status = 'maintenance' OR EXISTS (
    SELECT 1 FROM hotel_reservations
     WHERE room_id = v_room.id AND status IN ('confirmed', 'checked_in')
       AND check_in < v_check_out AND check_out > v_check_in
  ) THEN
    RAISE EXCEPTION 'Cette chambre n''est plus disponible pour ces dates. Choisissez-en une autre.'
      USING HINT = 'room_unavailable';
  END IF;

  IF v_guests < 1 OR v_guests > v_room.capacity THEN
    RAISE EXCEPTION 'Cette chambre accueille % personne(s) au plus.', v_room.capacity USING HINT = 'capacity';
  END IF;

  v_total := public._hotel_room_total(v_check_in, v_check_out, v_room.price_per_night, v_room.weekend_price_per_night);
  -- Ancienne version de la page : pas de montant envoyé, pas de contrôle
  IF nullif(p_data->>'expected_total', '') IS NOT NULL AND (p_data->>'expected_total')::numeric <> v_total THEN
    RAISE EXCEPTION 'Le prix de cette chambre vient de changer. Vérifiez le nouveau total avant d''envoyer votre demande.'
      USING HINT = 'prices_changed';
  END IF;

  IF (SELECT count(*) FROM hotel_reservations r JOIN hotel_guests g ON g.id = r.guest_id
       WHERE r.business_id = v_business.id AND r.source = 'public' AND r.status = 'requested'
         AND r.check_in >= v_today AND public.normalize_phone(g.phone) = v_norm) >= 3 THEN
    RAISE EXCEPTION 'Vous avez déjà 3 demandes en attente dans cet hôtel. Attendez sa réponse ou appelez-le.'
      USING HINT = 'too_many_requests';
  END IF;

  -- Toujours une nouvelle fiche : relier à une fiche existante par le numéro en
  -- montrerait l'email à quiconque connaît ce numéro
  INSERT INTO hotel_guests (business_id, full_name, phone, email, notes)
  VALUES (v_business.id, v_name, v_phone, nullif(left(btrim(coalesce(p_data->>'guest_email', '')), 200), ''), v_notes)
  RETURNING id INTO v_guest_id;

  INSERT INTO hotel_reservations (
    id, business_id, room_id, guest_id, check_in, check_out, num_guests,
    price_per_night, total_room, total_services, total, paid_amount, status,
    notes, source, confirmation_token, public_request_id
  ) VALUES (
    v_res_id, v_business.id, v_room.id, v_guest_id, v_check_in, v_check_out, v_guests,
    v_room.price_per_night, v_total, 0, v_total, 0, 'requested',
    v_notes, 'public', v_token, v_request
  );

  RETURN jsonb_build_object('id', v_res_id, 'confirmation_token', v_token,
                            'total', v_total, 'nights', v_check_out - v_check_in);
END;
$$;
GRANT EXECUTE ON FUNCTION public.create_public_reservation(JSONB) TO anon, authenticated, service_role;

-- Abonnement expiré : mêmes règle et message que les autres demandes en ligne (253)
DROP TRIGGER IF EXISTS trg_hotel_reservations_shop_takes_orders ON public.hotel_reservations;
CREATE TRIGGER trg_hotel_reservations_shop_takes_orders
  BEFORE INSERT ON public.hotel_reservations
  FOR EACH ROW
  WHEN (NEW.source = 'public')
  EXECUTE FUNCTION public._assert_shop_takes_orders();

-- ─── 7. Réponse de l'hôtel ────────────────────────────────────────────────────

-- SECURITY INVOKER : la RLS limite aux membres de l'établissement
CREATE OR REPLACE FUNCTION public.respond_hotel_reservation(p_reservation_id uuid, p_accept boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_row hotel_reservations;
  v_tz  text;
BEGIN
  SELECT * INTO v_row FROM hotel_reservations WHERE id = p_reservation_id FOR UPDATE;
  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'Demande introuvable.';
  END IF;
  IF v_row.status <> 'requested' THEN
    RAISE EXCEPTION 'Cette demande a déjà reçu une réponse. Rechargez la page.' USING HINT = 'request_answered';
  END IF;
  SELECT timezone INTO v_tz FROM businesses WHERE id = v_row.business_id;
  IF p_accept AND v_row.check_in < (now() AT TIME ZONE coalesce(nullif(btrim(v_tz), ''), 'Africa/Dakar'))::date THEN
    RAISE EXCEPTION 'La date d''arrivée est passée : cette demande ne peut plus être confirmée.' USING HINT = 'date_past';
  END IF;

  -- Confirmer : check_hotel_room_availability refuse si la chambre a été prise entre-temps
  UPDATE hotel_reservations
     SET status = CASE WHEN p_accept THEN 'confirmed' ELSE 'declined' END, updated_at = now()
   WHERE id = p_reservation_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Réponse refusée : vérifiez vos droits sur cet établissement.';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.respond_hotel_reservation(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.respond_hotel_reservation(uuid, boolean) TO authenticated, service_role;

-- ─── 8. Suivi par le client ───────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.get_public_reservation(p_token UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'id',              r.id,
    'status',          r.status,
    -- Jour d'arrivée passé sans réponse de l'hôtel
    'expired',         r.status = 'requested' AND r.check_in < public._shop_local_time(now(), b.timezone)::date,
    'check_in',        r.check_in,
    'check_out',       r.check_out,
    'num_guests',      r.num_guests,
    'price_per_night', r.price_per_night,
    'total_room',      r.total_room,
    'total',           r.total,
    'paid_amount',     r.paid_amount,
    'notes',           r.notes,
    'created_at',      r.created_at,
    'guest_name',      g.full_name,
    'guest_phone',     g.phone,
    'guest_email',     g.email,
    'room_number',     hr.number,
    'room_type',       hr.type,
    'room_floor',      hr.floor,
    'room_capacity',   hr.capacity,
    'room_amenities',  hr.amenities,
    'business_name',   b.name,
    'business_phone',  b.phone,
    'logo_url',        b.logo_url,
    'currency',        b.currency,
    'deposit_info',    b.hotel_deposit_info,
    'cancellation_policy', b.hotel_cancellation_policy
  )
  FROM hotel_reservations r
  JOIN hotel_guests g ON g.id  = r.guest_id
  JOIN hotel_rooms hr ON hr.id = r.room_id
  JOIN businesses b   ON b.id  = r.business_id
  WHERE r.confirmation_token = p_token AND r.source = 'public'
  LIMIT 1;
$$;
GRANT EXECUTE ON FUNCTION public.get_public_reservation(UUID) TO anon, authenticated, service_role;

-- ─── 9. Alerte de l'équipe ────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public._alert_hotel_request()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public._shop_has_alert_targets(NEW.business_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'hotel_reservation', 'reservationId', NEW.id));
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._alert_hotel_request() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_hotel_reservations_alert ON public.hotel_reservations;
CREATE TRIGGER trg_hotel_reservations_alert
  AFTER INSERT ON public.hotel_reservations
  FOR EACH ROW
  WHEN (NEW.source = 'public' AND NEW.status = 'requested')
  EXECUTE FUNCTION public._alert_hotel_request();

NOTIFY pgrst, 'reload schema';
