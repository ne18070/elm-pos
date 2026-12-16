-- ============================================================================
-- Migration 241 : l'argent d'une commande en ligne tel que le client l'a vu
--
-- 1. Encaisser une commande dont les frais de livraison sont « à fixer » (217 :
--    frais non annoncés à la commande) est refusé (FRAIS_A_FIXER, hint
--    delivery_fee_to_set). Avant : le livreur ou la boutique encaissait le total sans
--    les frais, la commande passait « payée » et set_order_delivery_fee refusait
--    ensuite de les ajouter — frais perdus. La boutique les fixe d'abord, 0 si offerts.
--    complete_order_payment est le seul chemin d'encaissement d'une commande en
--    ligne (fiche commande web, /mes-livraisons, espace partenaire, LivreurHome).
--
-- 2. create_boutique_order compare le total des articles avec celui que le client a
--    vu (order_data.expected_subtotal, envoyé par l'appli et le site) : prix changés
--    entre-temps → refusé (PRIX_MODIFIES, hint prices_changed), le client revoit son
--    panier. Les prix restaient ceux du catalogue (jamais ceux du client), mais une
--    hausse passait sans que le client la voie. Sans expected_subtotal (anciennes
--    versions) : rien n'est vérifié, comme les frais de livraison (212).
--
-- Corps repris de la 204 (complete_order_payment) et de la 233
-- (create_boutique_order), seule la vérification est ajoutée.
-- À appliquer APRÈS la 240. Rejouable.
-- ============================================================================

-- ── 1. Pas d'encaissement avant les frais de livraison ──────────────────────
CREATE OR REPLACE FUNCTION public.complete_order_payment(
  p_order_id UUID,
  p_method   TEXT,
  p_amount   NUMERIC
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order      orders%ROWTYPE;
  v_total_paid NUMERIC;
  v_due        NUMERIC;
  v_item       order_items%ROWTYPE;
BEGIN
  -- Verrouiller la commande
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;

  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  IF v_order.status NOT IN ('pending') THEN
    RAISE EXCEPTION 'Cette commande ne peut plus recevoir de paiement complémentaire (statut : %)', v_order.status;
  END IF;

  -- Frais de livraison « à voir avec la boutique » pas encore fixés (217) : encaisser
  -- maintenant passerait la commande « payée » SANS les frais, et une commande payée
  -- ne change plus de frais. La boutique les fixe d'abord (0 = livraison offerte).
  IF v_order.source = 'boutique' AND v_order.delivery_type = 'delivery'
     AND v_order.delivery_fee_open AND v_order.delivery_fee_set_at IS NULL THEN
    RAISE EXCEPTION 'FRAIS_A_FIXER: Les frais de livraison ne sont pas encore fixés. La boutique doit les indiquer (0 si la livraison est offerte) avant l''encaissement.'
      USING ERRCODE = 'check_violation', HINT = 'delivery_fee_to_set';
  END IF;

  IF p_amount <= 0 THEN
    RAISE EXCEPTION 'Le montant doit être positif';
  END IF;

  -- Reste dû, relu sous le verrou
  SELECT COALESCE(SUM(amount), 0) INTO v_total_paid
  FROM payments WHERE order_id = p_order_id;
  v_due := v_order.total - v_total_paid;

  IF p_amount > v_due + 0.01 THEN
    RAISE EXCEPTION 'MONTANT_SUPERIEUR_AU_RESTE: le reste dû est de % (un paiement a pu être enregistré entre-temps). Actualisez la commande.',
      GREATEST(v_due, 0);
  END IF;

  -- Insérer le paiement complémentaire (orders.amount_paid suit via le trigger
  -- payments_sync_order_amount_paid, migration 112)
  INSERT INTO payments (order_id, method, amount)
  VALUES (p_order_id, p_method, p_amount);

  v_total_paid := v_total_paid + p_amount;

  -- Marquer comme payée si solde atteint
  IF v_total_paid >= v_order.total - 0.01 THEN
    UPDATE orders SET status = 'paid', updated_at = NOW() WHERE id = p_order_id;

    -- Commandes WhatsApp : stock décrémenté au paiement (les autres l'ont été à
    -- la création). stock_qty NULL = pas encore décrémenté → idempotent.
    IF v_order.source = 'whatsapp' THEN
      FOR v_item IN
        SELECT * FROM order_items
        WHERE order_id = p_order_id AND stock_qty IS NULL AND product_id IS NOT NULL
      LOOP
        PERFORM public.decrement_stock(v_item.product_id, v_item.quantity, p_order_id);
        UPDATE order_items SET stock_qty = v_item.quantity WHERE id = v_item.id;
      END LOOP;
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.complete_order_payment(uuid, text, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_order_payment(uuid, text, numeric) TO authenticated, service_role;

-- ── 2. Total des articles vu par le client ──────────────────────────────────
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
      -- Frais non annoncés au client (217) : la boutique les fixera. Ancienne version de
      -- l'appli comprise : elle n'affiche aucun frais, même si la boutique en a réglé.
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

NOTIFY pgrst, 'reload schema';
