-- ============================================================================
-- Migration 244 : pas de livraison sans frais indiqués
--
-- Une boutique sans frais de livraison (businesses.delivery_fee NULL, « à voir avec la
-- boutique ») obligeait le client et la boutique à s'appeler pour fixer le total. Désormais
-- la livraison n'est proposée que si la boutique a indiqué ses frais (0 = gratuite ; avec des
-- distances, delivery_fee = « plus loin, ou sans position », déjà exigé par les écrans).
-- Sans frais : retrait en boutique seulement — create_boutique_order refuse une livraison
-- (LIVRAISON_INDISPONIBLE, hint delivery_unavailable), sauf avec le propre livreur du client
-- (232 / 233). Les écrans (appli, web) cachent le choix « Livraison » de ces boutiques.
--
-- Les commandes « frais à fixer » (217) restent possibles pour les anciennes versions de
-- l'appli qui n'envoient pas les frais ; set_order_delivery_fee ne change pas.
--
-- À appliquer APRÈS la 243 (corps de create_boutique_order repris de la 241). Rejouable.
-- ============================================================================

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
  v_known    numeric;
  v_code     text := upper(regexp_replace(COALESCE(order_data->>'livreur_code', ''), '[^A-Za-z0-9]', '', 'g'));
  v_profile  livreur_profiles;
  v_delivery boolean := COALESCE(order_data->>'delivery_type', 'pickup') = 'delivery';
  v_lv_raw   text := btrim(COALESCE(order_data->>'livreur_phone', ''));
  v_lv_phone text;
  v_lv_name  text := NULLIF(btrim(COALESCE(order_data->>'livreur_name', '')), '');
  v_subtotal numeric;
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

  -- Livraison proposée seulement si la boutique a indiqué ses frais (244) : le client voit
  -- le total exact avant de commander, sans appel ni message. Son propre livreur (232 / 233)
  -- reste possible : la boutique ne livre pas, elle remet la commande.
  IF v_delivery AND v_code = '' AND v_lv_raw = ''
     AND NOT EXISTS (SELECT 1 FROM public.businesses b
                      WHERE b.id::text = order_data->>'business_id' AND b.delivery_fee IS NOT NULL) THEN
    RAISE EXCEPTION 'LIVRAISON_INDISPONIBLE: Cette boutique ne propose pas la livraison pour le moment. Choisissez le retrait en boutique.'
      USING ERRCODE = 'check_violation', HINT = 'delivery_unavailable';
  END IF;

  -- Livreur du client (232 / 233) : vérifié AVANT de créer la commande
  IF v_delivery AND v_code <> '' THEN
    IF v_code LIKE 'LV%' AND length(v_code) = 8 THEN
      v_code := substr(v_code, 3);
    END IF;
    SELECT * INTO v_profile FROM livreur_profiles WHERE code = 'LV-' || v_code;
    IF v_profile.id IS NULL THEN
      RAISE EXCEPTION 'CODE_LIVREUR_INCONNU: aucun livreur avec ce code. Vérifiez-le avec votre livreur.'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_delivery AND v_lv_raw <> '' THEN
    IF length(regexp_replace(v_lv_raw, '\D', '', 'g')) < 9 THEN
      RAISE EXCEPTION 'NUMERO_LIVREUR_INVALIDE: numéro de votre livreur incomplet (9 chiffres au Sénégal, ex. 77 123 45 67).'
        USING ERRCODE = 'check_violation';
    END IF;
    v_lv_phone := public.normalize_phone(v_lv_raw);
    -- Déjà livreur ELM (numéro prouvé) : comme avec son code. Jamais dit au client.
    SELECT * INTO v_profile FROM livreur_profiles WHERE verified_phone = v_lv_phone;
  END IF;
  IF v_delivery AND (v_code <> '' OR v_lv_phone IS NOT NULL)
     AND COALESCE(v_method, 'cash') = 'cash' THEN
    RAISE EXCEPTION 'PAIEMENT_AVANT_LIVREUR_CLIENT: avec votre propre livreur, payez la boutique avant la livraison (mobile money ou lien de paiement).'
      USING ERRCODE = 'check_violation';
  END IF;

  v_result := public._create_boutique_order_impl(order_data);

  -- Total des articles VU par le client (241) : prix changés depuis (boutique
  -- modifiée, catalogue hors ligne du téléphone) → refusé, comme les frais (212).
  -- L'exception annule aussi la commande créée juste au-dessus. Ancienne version de
  -- l'appli ou du site : rien envoyé, rien vérifié.
  IF jsonb_typeof(order_data->'expected_subtotal') = 'number' THEN
    SELECT o.subtotal INTO v_subtotal FROM public.orders o WHERE o.id = (v_result->>'id')::uuid;
    IF abs(v_subtotal - (order_data->>'expected_subtotal')::numeric) > 0.01 THEN
      RAISE EXCEPTION 'PRIX_MODIFIES: Des prix ont changé dans la boutique. Vérifiez le nouveau total avant de commander.'
        USING ERRCODE = 'check_violation', HINT = 'prices_changed';
    END IF;
  END IF;

  IF v_method NOT IN ('cash', 'mobile_money', 'lien_paiement') THEN
    v_method := NULL;
  END IF;
  IF v_delivery THEN
    v_location := public._clean_delivery_location(order_data->'delivery_location');

    IF v_profile.id IS NOT NULL OR v_lv_phone IS NOT NULL THEN
      -- Le client règle son livreur lui-même : pas de frais de livraison boutique
      UPDATE public.orders
         SET total                     = total - COALESCE(delivery_fee, 0),
             delivery_fee              = 0,
             delivery_fee_open         = false,
             client_livreur_profile_id = v_profile.id,
             client_livreur_phone      = CASE WHEN v_profile.id IS NULL THEN v_lv_phone END,
             client_livreur_label      = CASE
               WHEN v_profile.id IS NOT NULL THEN public._short_person_name(v_profile.name)
               ELSE public._short_person_name(left(v_lv_name, 80))
             END,
             client_livreur_status     = CASE WHEN v_profile.id IS NOT NULL THEN 'pending' ELSE 'invited' END
       WHERE id = (v_result->>'id')::uuid;
    ELSE
      -- Frais non annoncés au client (217) : la boutique les fixera. Depuis la 244, seulement
      -- pour une ancienne version de l'appli, qui n'affiche aucun frais.
      SELECT public._boutique_delivery_fee_known(o.business_id, o.subtotal, v_location,
               COALESCE(order_data->'delivery_fee_by_distance' = 'true'::jsonb, false))
        INTO v_known FROM public.orders o WHERE o.id = (v_result->>'id')::uuid;
      UPDATE public.orders SET delivery_fee_open = true
       WHERE id = (v_result->>'id')::uuid AND delivery_fee = 0 AND v_known IS DISTINCT FROM 0;
    END IF;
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

-- Boutiques qui proposaient la livraison sans frais : à prévenir (lecture seule)
--   SELECT b.id, b.name, b.phone, b.delivery_zones IS NOT NULL AS has_zones
--     FROM businesses b
--    WHERE b.delivery_fee IS NULL
--      AND EXISTS (SELECT 1 FROM orders o WHERE o.business_id = b.id AND o.source = 'boutique'
--                    AND o.delivery_type = 'delivery' AND o.created_at > now() - interval '90 days');

NOTIFY pgrst, 'reload schema';
