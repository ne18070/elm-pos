-- ============================================================================
-- Migration 208 : point GPS de livraison des commandes en ligne
--
-- L'appli ELM Boutique laisse le client placer sa position sur une carte
-- (OpenStreetMap, « Ma position ») au moment de commander en livraison. Le point
-- arrive dans order_data->'delivery_location' = { latitude, longitude, address? }
-- et est gardé dans orders.delivery_location (colonne de la migration 003, même
-- forme que celle lue par le web : OrderDeliverySteps, /mes-livraisons, reçus) :
-- l'« Itinéraire » du livreur mène au point exact au lieu d'une recherche texte.
--
-- Le point n'est gardé que pour une commande à livrer et s'il est valide ; sinon
-- il est ignoré sans refuser la commande (une ancienne version de l'appli ou la
-- vitrine web n'en envoient pas). L'adresse saisie (delivery_address) reste
-- obligatoire côté appli : elle s'affiche dans les listes et sur les reçus.
-- ============================================================================


-- { latitude, longitude, address? } nettoyé, ou NULL si le point n'est pas valide
CREATE OR REPLACE FUNCTION public._clean_delivery_location(p JSONB)
RETURNS JSONB
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_lat     double precision;
  v_lng     double precision;
  v_address text;
BEGIN
  IF p IS NULL
     OR jsonb_typeof(p) <> 'object'
     OR COALESCE(jsonb_typeof(p->'latitude'), '') <> 'number'
     OR COALESCE(jsonb_typeof(p->'longitude'), '') <> 'number' THEN
    RETURN NULL;
  END IF;

  v_lat := (p->>'latitude')::double precision;
  v_lng := (p->>'longitude')::double precision;
  -- 0,0 : position par défaut d'un GPS qui n'a rien trouvé (golfe de Guinée)
  IF v_lat < -90 OR v_lat > 90 OR v_lng < -180 OR v_lng > 180 OR (v_lat = 0 AND v_lng = 0) THEN
    RETURN NULL;
  END IF;

  v_address := NULLIF(left(btrim(COALESCE(p->>'address', '')), 300), '');

  RETURN jsonb_build_object(
           'latitude',  round(v_lat::numeric, 6),
           'longitude', round(v_lng::numeric, 6)
         )
         || CASE WHEN v_address IS NULL THEN '{}'::jsonb
                 ELSE jsonb_build_object('address', v_address) END;
END;
$$;

GRANT EXECUTE ON FUNCTION public._clean_delivery_location(JSONB) TO authenticated, service_role;


-- Enveloppe (163 → 204) : limites de fréquence, _create_boutique_order_impl, puis
-- mode de paiement choisi (204) et point GPS (208) dans la même mise à jour. Elle
-- ne touche ni status ni delivery_status : le trigger de notification client (183)
-- ne se déclenche pas.
CREATE OR REPLACE FUNCTION public.create_boutique_order(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ip       text := public._request_client_ip();
  v_phone    text := regexp_replace(COALESCE(order_data->>'customer_phone', ''), '\D', '', 'g');
  v_result   jsonb;
  v_method   text := order_data->>'payment_method';
  v_location jsonb;
BEGIN
  IF v_ip IS NOT NULL
     AND NOT public.check_rate_limit('boutique_order_ip:' || v_ip, 30, 600) THEN
    RAISE EXCEPTION 'Trop de commandes en peu de temps. Réessayez dans quelques minutes.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_phone <> ''
     AND NOT public.check_rate_limit(
       'boutique_order_phone:' || COALESCE(order_data->>'business_id', '') || ':' || v_phone, 5, 600) THEN
    RAISE EXCEPTION 'Vous avez déjà passé plusieurs commandes. Réessayez dans quelques minutes ou contactez la boutique.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_result := public._create_boutique_order_impl(order_data);

  IF v_method NOT IN ('cash', 'mobile_money', 'lien_paiement') THEN
    v_method := NULL;
  END IF;
  IF COALESCE(order_data->>'delivery_type', 'pickup') = 'delivery' THEN
    v_location := public._clean_delivery_location(order_data->'delivery_location');
  END IF;

  IF v_method IS NOT NULL OR v_location IS NOT NULL THEN
    UPDATE public.orders
       SET requested_payment_method = COALESCE(v_method, requested_payment_method),
           delivery_location        = COALESCE(v_location, delivery_location)
     WHERE id = (v_result->>'id')::uuid;
  END IF;

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_boutique_order(JSONB) TO anon, authenticated, service_role;
