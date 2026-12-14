-- ============================================================================
-- Migration 215 : position du livreur au moment de « Livrée »
--
-- Complète le code de livraison (213) : où était le livreur, et à quelle distance du
-- point choisi par le client (208). Envoyée par SON téléphone, s'il l'a accepté, APRÈS
-- la livraison : sans GPS ni réseau, la commande est livrée quand même. Jamais de
-- suivi pendant le trajet.
--
--   orders.handover_location   : { latitude, longitude, accuracy? (mètres) }
--   orders.handover_distance_m : distance au point du client, NULL sans ce point
--
-- Seul le livreur attribué, qui vient de livrer, peut l'écrire, une seule fois : la
-- boutique qui touche « Livrée » à sa place enverrait la position de la boutique.
-- support_events garde la même chose, que la boutique ne peut pas modifier.
-- Réutilise _distance_m (214).
-- ============================================================================

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS handover_location   jsonb;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS handover_distance_m integer;

ALTER TABLE public.support_events DROP CONSTRAINT IF EXISTS support_events_event_check;
ALTER TABLE public.support_events ADD  CONSTRAINT support_events_event_check CHECK (event IN
  ('changed', 'deleted', 'payment_changed', 'payment_deleted', 'note',
   'handover', 'handover_wrong_code', 'handover_location'));

-- Renvoie true si la position est enregistrée, false si elle ne peut pas l'être (pas
-- livrée par cette personne, trop tard, déjà reçue, point invalide)
CREATE OR REPLACE FUNCTION public.record_handover_location(
  p_order_id   uuid,
  p_latitude   double precision,
  p_longitude  double precision,
  p_accuracy_m double precision DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order    orders%ROWTYPE;
  v_accuracy integer;
  v_location jsonb;
  v_distance integer;
BEGIN
  -- 0,0 = GPS sans signal. BETWEEN refuse aussi NaN et l'infini.
  IF p_latitude IS NULL OR p_longitude IS NULL
     OR NOT (p_latitude BETWEEN -90 AND 90 AND p_longitude BETWEEN -180 AND 180)
     OR (p_latitude = 0 AND p_longitude = 0) THEN
    RETURN false;
  END IF;
  IF p_accuracy_m > 0 AND p_accuracy_m < 1000000 THEN
    v_accuracy := ceil(p_accuracy_m)::int;
  END IF;

  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND
     OR v_order.delivery_status IS DISTINCT FROM 'delivered'
     OR v_order.delivered_by IS DISTINCT FROM auth.uid()
     OR public.is_my_livreur(v_order.livreur_id) IS NOT TRUE
     OR v_order.handover_location IS NOT NULL
     OR v_order.delivered_at IS NULL
     OR v_order.delivered_at < now() - INTERVAL '5 minutes' THEN
    RETURN false;
  END IF;

  IF jsonb_typeof(v_order.delivery_location -> 'latitude') = 'number'
     AND jsonb_typeof(v_order.delivery_location -> 'longitude') = 'number' THEN
    v_distance := public._distance_m(p_latitude, p_longitude,
      (v_order.delivery_location ->> 'latitude')::double precision,
      (v_order.delivery_location ->> 'longitude')::double precision);
  END IF;

  -- 6 décimales ≈ 10 cm
  v_location := jsonb_strip_nulls(jsonb_build_object(
    'latitude', round(p_latitude::numeric, 6), 'longitude', round(p_longitude::numeric, 6),
    'accuracy', v_accuracy));

  UPDATE orders SET handover_location = v_location, handover_distance_m = v_distance
   WHERE id = p_order_id;
  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'handover_location',
    v_location || jsonb_strip_nulls(jsonb_build_object('distance_m', v_distance)));
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.record_handover_location(uuid, double precision, double precision, double precision)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_handover_location(uuid, double precision, double precision, double precision)
  TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
