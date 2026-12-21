-- ============================================================================
-- Migration 255 : une commande renvoyée n'est jamais créée deux fois
--
-- 1. Réseau coupé après l'enregistrement de la commande : l'appli et le site disaient
--    « réessayez », et le client passait une seconde commande. Chaque envoi porte
--    maintenant un identifiant (order_data.request_id) gardé jusqu'à la réponse ; le même
--    identifiant renvoie la commande déjà créée, avec son jeton. « changed » : le contenu
--    renvoyé n'est plus celui de la commande enregistrée (le client en est averti).
--    Sans request_id (anciennes versions) : comme avant.
-- 2. get_boutique_order dit si le client a choisi son propre livreur (own_livreur) : la
--    consigne de paiement était « à la livraison », alors que la boutique ne confie la
--    commande à ce livreur qu'une fois payée. Et le moyen de paiement choisi
--    (payment_method) : la confirmation web annonçait toujours des espèces.
--
-- create_boutique_order : corps de la 244 (message sans code, 254). get_boutique_order :
-- corps de la 220. À appliquer APRÈS la 254. Rejouable.
-- ============================================================================

-- Aucune policy : retrouver une commande par son envoi donne son jeton client.
CREATE TABLE IF NOT EXISTS public.boutique_order_requests (
  request_id   uuid PRIMARY KEY,
  business_id  uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  order_id     uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  payload_hash text NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS boutique_order_requests_order_idx ON public.boutique_order_requests (order_id);
ALTER TABLE public.boutique_order_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.boutique_order_requests FROM PUBLIC, anon, authenticated;
GRANT  ALL ON TABLE public.boutique_order_requests TO service_role;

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
  v_request  uuid;
  v_hash     text;
  v_previous record;
BEGIN
  -- Même envoi déjà reçu (255) : la commande existe, sa réponse s'était perdue. Avant les
  -- limites de fréquence et les contrôles : rien n'est créé, stock et prix ne comptent plus.
  IF COALESCE(order_data->>'request_id', '') ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' THEN
    v_request := (order_data->>'request_id')::uuid;
    v_hash    := md5((order_data - 'request_id')::text);
    -- Deux envois simultanés : le second attend la fin du premier
    PERFORM pg_advisory_xact_lock(hashtextextended('boutique_order:' || v_request::text, 0));
    SELECT r.order_id, r.payload_hash, t.token INTO v_previous
      FROM boutique_order_requests r
      JOIN order_client_tokens t ON t.order_id = r.order_id
     WHERE r.request_id = v_request
       AND r.business_id::text = order_data->>'business_id';
    IF FOUND THEN
      RETURN jsonb_build_object(
        'id',            v_previous.order_id,
        'payment_token', v_previous.token,
        -- Panier ou coordonnées modifiés avant de renvoyer : la première version fait foi
        'changed',       v_previous.payload_hash IS DISTINCT FROM v_hash
      );
    END IF;
  END IF;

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
    RAISE EXCEPTION 'Cette boutique ne propose pas la livraison pour le moment. Choisissez le retrait en boutique.'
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

  IF v_request IS NOT NULL THEN
    INSERT INTO boutique_order_requests (request_id, business_id, order_id, payload_hash)
    SELECT v_request, o.business_id, o.id, v_hash
      FROM public.orders o WHERE o.id = (v_result->>'id')::uuid;
  END IF;

  RETURN v_result;
END;
$$;
GRANT EXECUTE ON FUNCTION public.create_boutique_order(JSONB) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_boutique_order(p_token UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order  RECORD;
  v_items  JSONB;
  v_rating SMALLINT;
  v_code   TEXT;
BEGIN
  SELECT o.id, o.status, o.subtotal, o.delivery_fee, o.total,
         o.customer_name, o.customer_phone, o.delivery_address,
         o.delivery_type, o.delivery_status, o.source,
         o.notes, o.created_at,
         o.delivery_fee_open AND o.delivery_fee_set_at IS NULL AS fee_pending,
         o.delivery_failed_at, o.delivery_failed_reason, o.delivery_arriving_at,
         o.client_livreur_status, o.requested_payment_method
  INTO v_order
  FROM orders o
  WHERE o.id = public._order_id_by_token(p_token)
    AND o.source = 'boutique'
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT jsonb_agg(
    jsonb_build_object(
      'name',     oi.name,
      'price',    oi.price,
      'quantity', oi.quantity,
      'total',    oi.total
    )
  )
  INTO v_items
  FROM order_items oi
  WHERE oi.order_id = v_order.id;

  SELECT r.rating INTO v_rating
  FROM business_reviews r
  WHERE r.source = 'boutique_order' AND r.source_id = v_order.id;

  -- Code à donner au livreur : seulement tant que la livraison est attendue
  IF v_order.status IN ('pending', 'paid') AND v_order.delivery_status IS DISTINCT FROM 'delivered' THEN
    SELECT c.code INTO v_code FROM order_delivery_codes c WHERE c.order_id = v_order.id;
  END IF;

  RETURN jsonb_build_object(
    'id',               v_order.id,
    'status',           v_order.status,
    'subtotal',         v_order.subtotal,
    'delivery_fee',     v_order.delivery_fee,
    'delivery_fee_pending', v_order.fee_pending AND v_order.status = 'pending',
    'total',            v_order.total,
    'customer_name',    v_order.customer_name,
    'customer_phone',   v_order.customer_phone,
    'delivery_address', v_order.delivery_address,
    'delivery_type',    v_order.delivery_type,
    'delivery_status',  v_order.delivery_status,
    'notes',            v_order.notes,
    'created_at',       v_order.created_at,
    'items',            COALESCE(v_items, '[]'::JSONB),
    'review_rating',    v_rating,
    'delivery_code',    v_code,
    -- Dernière tentative sans succès, tant que la livraison n'est pas repartie (218)
    'delivery_failed_reason', CASE WHEN v_order.status IN ('pending', 'paid') AND v_order.delivery_failed_at IS NOT NULL
                                   THEN v_order.delivery_failed_reason END,
    'delivery_arriving', v_order.status IN ('pending', 'paid') AND v_order.delivery_status = 'out_for_delivery'
                         AND v_order.delivery_arriving_at IS NOT NULL,
    -- Livreur choisi par le client (232 / 233) : la boutique est payée AVANT de lui confier
    -- la commande. Faux dès qu'elle livre avec les siens.
    'own_livreur', COALESCE(v_order.client_livreur_status <> 'dismissed', false),
    'payment_method', v_order.requested_payment_method
  );
END;
$$;

NOTIFY pgrst, 'reload schema';
