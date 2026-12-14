-- ============================================================================
-- Migration 211 : second numéro de téléphone (facultatif)
--
-- • businesses.phone2 : autre numéro de la boutique, saisi dans « Ma boutique »
--   (app partenaire) et proposé aux clients à côté du premier ;
-- • orders.customer_phone2 : autre numéro à appeler pour une commande en ligne,
--   saisi par le client dans l'appli, visible par la boutique et par le livreur
--   attribué (jamais avant l'attribution : livreur_claimable_orders ne le renvoie
--   pas, comme le premier).
--
-- Le second numéro sert seulement à appeler : il n'est ni vérifié, ni utilisé
-- pour lier un compte, la fidélité ou les notifications.
-- ============================================================================

ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS phone2          TEXT;
ALTER TABLE public.orders     ADD COLUMN IF NOT EXISTS customer_phone2 TEXT;

COMMENT ON COLUMN public.businesses.phone2      IS 'Second numéro de contact, facultatif (migration 211)';
COMMENT ON COLUMN public.orders.customer_phone2 IS 'Second numéro du client à appeler, facultatif (migration 211)';


-- Enveloppe de la migration 208, plus le second numéro. Un numéro incomplet,
-- trop long ou identique au premier est ignoré sans refuser la commande.
CREATE OR REPLACE FUNCTION public.create_boutique_order(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ip       text := public._request_client_ip();
  v_phone    text := regexp_replace(COALESCE(order_data->>'customer_phone', ''), '\D', '', 'g');
  v_phone2   text := btrim(COALESCE(order_data->>'customer_phone2', ''));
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
  IF v_phone2 !~ '^[0-9+() ./-]{7,30}$'
     OR length(regexp_replace(v_phone2, '\D', '', 'g')) < 7
     OR public.normalize_phone(v_phone2) IS NOT DISTINCT FROM public.normalize_phone(v_phone) THEN
    v_phone2 := NULL;
  END IF;

  IF v_method IS NOT NULL OR v_location IS NOT NULL OR v_phone2 IS NOT NULL THEN
    UPDATE public.orders
       SET requested_payment_method = COALESCE(v_method, requested_payment_method),
           delivery_location        = COALESCE(v_location, delivery_location),
           customer_phone2          = COALESCE(v_phone2, customer_phone2)
     WHERE id = (v_result->>'id')::uuid;
  END IF;

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_boutique_order(JSONB) TO anon, authenticated, service_role;
