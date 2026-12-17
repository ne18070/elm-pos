-- Hôtel : un paiement compté une seule fois dans le montant payé d'une réservation.
--
-- Avant, le navigateur lisait hotel_reservations.paid_amount, ajoutait le paiement
-- et réécrivait le total :
--   • au check-out, checkOut écrivait déjà « payé + X » puis appelait addHotelPayment,
--     qui relisait ce nouveau total et ajoutait X une seconde fois : une réservation
--     soldée au départ affichait X de trop (la ligne hotel_payments, elle, était
--     unique : caisse et recettes justes) ;
--   • deux paiements enregistrés en même temps (deux postes) : l'un écrasait l'autre ;
--   • l'erreur de la mise à jour n'était pas lue : paiement enregistré, réservation
--     toujours « à payer ».
--
-- Désormais :
--   • add_hotel_payment : insère le paiement ET ajoute son montant à paid_amount dans
--     la même transaction (paid_amount = paid_amount + montant, jamais une valeur
--     calculée par le navigateur). Renvoie le nouveau montant payé.
--   • hotel_check_out : prestations recomptées, total, statut et paiement final en
--     une transaction. Refusé si la réservation est déjà partie, annulée ou absente
--     (hint 'reservation_closed') : un double clic n'encaisse plus deux fois.
--   • Réparation des réservations déjà touchées (section 3).
--
-- SECURITY INVOKER : les politiques RLS de hotel_reservations / hotel_payments
-- s'appliquent comme pour les écritures directes qu'elles remplacent.
--
-- Règle : paid_amount d'une réservation = somme de ses hotel_payments. Tout ce qui
-- encaisse pour une réservation passe par add_hotel_payment.

-- ─── 1. Paiement ───────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.add_hotel_payment(
  p_reservation_id uuid,
  p_amount         numeric,
  p_method         text DEFAULT 'cash',
  p_session_id     uuid DEFAULT NULL
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_business_id uuid;
  v_paid        numeric;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'Montant invalide.';
  END IF;

  -- Ligne verrouillée : deux paiements simultanés s'additionnent l'un après l'autre
  SELECT business_id INTO v_business_id
    FROM hotel_reservations
   WHERE id = p_reservation_id
     FOR UPDATE;
  IF v_business_id IS NULL THEN
    RAISE EXCEPTION 'Réservation introuvable.';
  END IF;

  INSERT INTO hotel_payments (business_id, reservation_id, session_id, amount, method)
  VALUES (v_business_id, p_reservation_id, p_session_id, p_amount, coalesce(p_method, 'cash'));

  UPDATE hotel_reservations
     SET paid_amount = paid_amount + p_amount,
         updated_at  = now()
   WHERE id = p_reservation_id
  RETURNING paid_amount INTO v_paid;

  -- RLS : lecture permise mais pas la mise à jour → rien ne doit rester
  IF v_paid IS NULL THEN
    RAISE EXCEPTION 'Paiement refusé : vérifiez vos droits sur cet établissement.';
  END IF;

  RETURN v_paid;
END;
$$;

REVOKE ALL ON FUNCTION public.add_hotel_payment(uuid, numeric, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_hotel_payment(uuid, numeric, text, uuid) TO authenticated, service_role;

-- ─── 2. Check-out ──────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.hotel_check_out(
  p_reservation_id uuid,
  p_payment        numeric DEFAULT 0,
  p_method         text DEFAULT 'cash',
  p_session_id     uuid DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_row      hotel_reservations;
  v_services numeric;
BEGIN
  SELECT * INTO v_row FROM hotel_reservations WHERE id = p_reservation_id FOR UPDATE;
  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'Réservation introuvable.';
  END IF;
  IF v_row.status IN ('checked_out', 'cancelled', 'no_show') THEN
    RAISE EXCEPTION 'Cette réservation est déjà close. Rechargez la page.'
      USING HINT = 'reservation_closed';
  END IF;

  SELECT coalesce(sum(amount), 0) INTO v_services
    FROM hotel_services WHERE reservation_id = p_reservation_id;

  UPDATE hotel_reservations
     SET status           = 'checked_out',
         actual_check_out = now(),
         total_services   = v_services,
         total            = total_room + v_services,
         updated_at       = now()
   WHERE id = p_reservation_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Check-out refusé : vérifiez vos droits sur cet établissement.';
  END IF;

  IF coalesce(p_payment, 0) > 0 THEN
    PERFORM public.add_hotel_payment(p_reservation_id, p_payment, p_method, p_session_id);
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.hotel_check_out(uuid, numeric, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.hotel_check_out(uuid, numeric, text, uuid) TO authenticated, service_role;

-- ─── 3. Réparation ─────────────────────────────────────────────────────────────
-- Signature exacte du double comptage : paid_amount dépasse la somme des paiements
-- d'EXACTEMENT le montant d'un paiement fait au moment du check-out (à 10 min près).
-- Les autres écarts (anciennes données sans lignes de paiement…) ne sont pas touchés.
--
-- Pour voir les réservations concernées AVANT d'appliquer :
--   SELECT r.id, r.paid_amount, s.paid_sum
--     FROM hotel_reservations r
--     JOIN (SELECT reservation_id, sum(amount) AS paid_sum FROM hotel_payments GROUP BY 1) s
--       ON s.reservation_id = r.id
--    WHERE r.status = 'checked_out' AND r.paid_amount > s.paid_sum
--      AND EXISTS (SELECT 1 FROM hotel_payments p
--                   WHERE p.reservation_id = r.id
--                     AND p.amount = r.paid_amount - s.paid_sum
--                     AND abs(extract(epoch FROM p.paid_at - r.actual_check_out)) < 600);
UPDATE hotel_reservations r
   SET paid_amount = s.paid_sum,
       updated_at  = now()
  FROM (SELECT reservation_id, sum(amount) AS paid_sum FROM hotel_payments GROUP BY 1) s
 WHERE s.reservation_id = r.id
   AND r.status = 'checked_out'
   AND r.actual_check_out IS NOT NULL
   AND r.paid_amount > s.paid_sum
   AND EXISTS (
     SELECT 1 FROM hotel_payments p
      WHERE p.reservation_id = r.id
        AND p.amount = r.paid_amount - s.paid_sum
        AND abs(extract(epoch FROM p.paid_at - r.actual_check_out)) < 600
   );
