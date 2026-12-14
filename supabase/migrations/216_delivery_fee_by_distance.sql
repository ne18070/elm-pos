-- ============================================================================
-- Migration 216 : frais de livraison selon la distance
--
--   businesses.delivery_zones : [{"km": 3, "fee": 1000}, {"km": 8, "fee": 2000}]
--   = jusqu'à 3 km : 1000, jusqu'à 8 km : 2000. NULL = montant unique (212).
--
-- Distance à vol d'oiseau entre la boutique (214) et le point choisi par le client
-- (208). Avec des tarifs par distance :
--   * delivery_fee devient le tarif « plus loin, ou sans position » (NULL = à voir
--     avec la boutique) ;
--   * delivery_free_from ne vaut que dans les distances réglées : la boutique n'offre
--     pas une livraison à l'autre bout du pays.
-- Boutique sans position : montant unique, comme avant.
--
-- Même règle dans l'app (DeliveryPricing) et sur la vitrine web (boutiqueDeliveryFee).
-- _create_boutique_order_impl : corps repris de la 212, seul le calcul de v_fee change.
-- ============================================================================

-- 1 à 6 distances, de la plus proche à la plus lointaine
CREATE OR REPLACE FUNCTION public._valid_delivery_zones(p jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_zone jsonb;
  v_last numeric := 0;
BEGIN
  IF p IS NULL THEN
    RETURN true;
  END IF;
  IF jsonb_typeof(p) <> 'array' THEN
    RETURN false;
  END IF;
  IF jsonb_array_length(p) NOT BETWEEN 1 AND 6 THEN
    RETURN false;
  END IF;
  FOR v_zone IN SELECT * FROM jsonb_array_elements(p) LOOP
    IF jsonb_typeof(v_zone -> 'km') IS DISTINCT FROM 'number'
       OR jsonb_typeof(v_zone -> 'fee') IS DISTINCT FROM 'number' THEN
      RETURN false;
    END IF;
    IF (v_zone ->> 'km')::numeric <= v_last OR (v_zone ->> 'km')::numeric > 500
       OR (v_zone ->> 'fee')::numeric NOT BETWEEN 0 AND 999999999 THEN
      RETURN false;
    END IF;
    v_last := (v_zone ->> 'km')::numeric;
  END LOOP;
  RETURN true;
END;
$$;
-- Appelée par la contrainte avec les droits de qui modifie la boutique
REVOKE ALL ON FUNCTION public._valid_delivery_zones(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._valid_delivery_zones(jsonb) TO authenticated, service_role;

ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS delivery_zones jsonb;
ALTER TABLE public.businesses DROP CONSTRAINT IF EXISTS businesses_delivery_zones_check;
ALTER TABLE public.businesses ADD  CONSTRAINT businesses_delivery_zones_check
  CHECK (public._valid_delivery_zones(delivery_zones));

COMMENT ON COLUMN public.businesses.delivery_zones IS
  'Frais de livraison par distance [{km, fee}], NULL = montant unique delivery_fee (migration 216)';

-- Frais pour ce sous-total et ce point ({latitude, longitude}, NULL = pas indiqué).
-- round(km * 1000) : même seuil en mètres que l'app et le web (2,3 × 1000 ≠ 2300 en
-- virgule flottante)
CREATE OR REPLACE FUNCTION public._boutique_delivery_fee(p_business_id uuid, p_subtotal numeric, p_point jsonb)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
           WHEN b.delivery_zones IS NULL OR b.latitude IS NULL
             THEN public._boutique_delivery_fee(p_business_id, p_subtotal)
           ELSE COALESCE(
             (SELECT CASE WHEN p_subtotal >= b.delivery_free_from THEN 0 ELSE (z ->> 'fee')::numeric END
                FROM jsonb_array_elements(b.delivery_zones) z
               WHERE public._distance_m(b.latitude, b.longitude,
                       (p_point ->> 'latitude')::double precision,
                       (p_point ->> 'longitude')::double precision) <= round((z ->> 'km')::numeric * 1000)
               ORDER BY (z ->> 'km')::numeric
               LIMIT 1),
             b.delivery_fee, 0)
         END
  FROM businesses b WHERE b.id = p_business_id;
$$;
REVOKE ALL ON FUNCTION public._boutique_delivery_fee(uuid, numeric, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._boutique_delivery_fee(uuid, numeric, jsonb) TO service_role;


CREATE OR REPLACE FUNCTION public._create_boutique_order_impl(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business       RECORD;
  v_order_id       UUID;
  v_token          UUID;
  v_item           JSONB;
  v_subtotal       NUMERIC := 0;
  v_fee            NUMERIC := 0;
  v_qty            NUMERIC;
  v_pid            UUID;
  v_vid            TEXT;
  v_need           NUMERIC;
  v_stock          NUMERIC;
  v_track          BOOLEAN;
  v_pname          TEXT;
  v_base_price     NUMERIC;
  v_variant        JSONB;
  v_price          NUMERIC;
  v_name           TEXT;
  v_lines          JSONB := '[]'::jsonb;
  v_line           JSONB;
BEGIN
  -- Charger le business et vérifier qu'il existe
  SELECT id, owner_id, tax_rate, tax_inclusive
  INTO v_business
  FROM businesses
  WHERE id = (order_data->>'business_id')::UUID;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Business introuvable';
  END IF;

  -- Vérifier que le business owner existe dans la table users
  IF NOT EXISTS (SELECT 1 FROM users WHERE id = v_business.owner_id) THEN
    RAISE EXCEPTION 'Propriétaire du business introuvable';
  END IF;

  IF order_data->'items' IS NULL OR jsonb_typeof(order_data->'items') <> 'array'
     OR jsonb_array_length(order_data->'items') = 0 THEN
    RAISE EXCEPTION 'Au moins un article est requis';
  END IF;

  -- 1re passe : valider chaque ligne et fixer prix/libellé depuis le catalogue
  FOR v_item IN SELECT * FROM jsonb_array_elements(order_data->'items')
  LOOP
    v_qty := (v_item->>'quantity')::NUMERIC;
    IF v_qty IS NULL OR v_qty <= 0 OR v_qty <> trunc(v_qty) THEN
      RAISE EXCEPTION 'QUANTITE_INVALIDE: %', COALESCE(v_item->>'name', '?')
        USING ERRCODE = 'check_violation';
    END IF;

    v_pid := (v_item->>'product_id')::UUID;
    v_vid := NULLIF(v_item->>'variant_id', '');

    SELECT p.price, p.name,
           CASE WHEN jsonb_typeof(p.variants) = 'array' THEN p.variants ELSE '[]'::jsonb END
      INTO v_base_price, v_pname, v_variant
    FROM products p
    WHERE p.id = v_pid AND p.business_id = v_business.id AND p.is_active;

    IF NOT FOUND THEN
      -- Message affiché tel quel par la boutique web et l'app
      RAISE EXCEPTION 'Un article de votre panier n''est plus disponible. Actualisez la boutique.'
        USING ERRCODE = 'check_violation';
    END IF;

    v_price := COALESCE(v_base_price, 0);
    v_name  := v_pname;

    IF v_vid IS NOT NULL THEN
      SELECT v INTO v_variant
      FROM jsonb_array_elements(v_variant) v
      WHERE v->>'id' = v_vid
      LIMIT 1;

      IF v_variant IS NULL THEN
        RAISE EXCEPTION 'L''option choisie pour « % » n''est plus disponible. Actualisez la boutique.', v_pname
          USING ERRCODE = 'check_violation';
      END IF;

      IF jsonb_typeof(v_variant->'price_modifier') = 'number' THEN
        v_price := v_price + (v_variant->>'price_modifier')::NUMERIC;
      END IF;
      v_name := v_pname || ' — ' || COALESCE(v_variant->>'name', '');
    END IF;

    v_price := GREATEST(v_price, 0);
    v_subtotal := v_subtotal + v_price * v_qty;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_pid, 'variant_id', v_vid, 'quantity', v_qty,
      'price', v_price, 'name', v_name
    ));
  END LOOP;

  -- Frais de livraison (212) : calculés ici, jamais repris du client. Il envoie le
  -- montant qu'il a VU ; s'il a changé entre-temps, la commande est refusée. Une
  -- ancienne version de l'appli n'envoie rien et n'affiche aucun frais : aucun
  -- frais ajouté, le client ne paie jamais plus que le total affiché.
  IF COALESCE(order_data->>'delivery_type', 'pickup') = 'delivery'
     AND jsonb_typeof(order_data->'delivery_fee') = 'number' THEN
    -- delivery_fee_by_distance : l'application connaît les tarifs par distance (216).
    -- Les anciennes affichent le montant unique : c'est lui qui est vérifié, sinon
    -- toutes leurs commandes seraient refusées.
    v_fee := CASE
      WHEN order_data->'delivery_fee_by_distance' = 'true'::jsonb
        THEN public._boutique_delivery_fee(v_business.id, v_subtotal,
               public._clean_delivery_location(order_data->'delivery_location'))
      ELSE public._boutique_delivery_fee(v_business.id, v_subtotal)
    END;
    IF v_fee <> (order_data->>'delivery_fee')::NUMERIC THEN
      RAISE EXCEPTION 'FRAIS_LIVRAISON_MODIFIES: Les frais de livraison de la boutique ont changé. Vérifiez le nouveau total avant de commander.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_order_id := gen_random_uuid();
  v_token    := gen_random_uuid();

  -- Insérer la commande
  INSERT INTO orders (
    id, business_id, cashier_id, status,
    subtotal, tax_amount, discount_amount, delivery_fee, total,
    customer_name, customer_phone, delivery_address,
    delivery_type, delivery_status,
    source, payment_token,
    notes,
    created_at, updated_at
  ) VALUES (
    v_order_id,
    v_business.id,
    v_business.owner_id,
    'pending',
    v_subtotal, 0, 0, v_fee, v_subtotal + v_fee,
    order_data->>'customer_name',
    order_data->>'customer_phone',
    order_data->>'delivery_address',
    COALESCE(order_data->>'delivery_type', 'pickup'),
    'pending',
    'boutique',
    v_token,
    order_data->>'notes',
    NOW(), NOW()
  );

  PERFORM set_config('app.stock_reason', 'vente', true);
  PERFORM set_config('app.stock_source_id', v_order_id::text, true);

  -- 2e passe : articles + décrément du stock
  FOR v_line IN SELECT * FROM jsonb_array_elements(v_lines)
  LOOP
    v_qty := (v_line->>'quantity')::NUMERIC;
    v_pid := (v_line->>'product_id')::UUID;
    v_vid := v_line->>'variant_id';

    SELECT stock, track_stock, name
      INTO v_stock, v_track, v_pname
    FROM products
    WHERE id = v_pid AND business_id = v_business.id
    FOR UPDATE;

    v_need := v_qty * _variant_stock_consumption(v_pid, v_vid);

    IF COALESCE(v_track, FALSE) AND COALESCE(v_stock, 0) < v_need THEN
      RAISE EXCEPTION 'STOCK_INSUFFISANT: % (reste %, demandé %)',
        v_pname, COALESCE(v_stock, 0), v_need
        USING ERRCODE = 'check_violation';
    END IF;

    INSERT INTO order_items (
      id, order_id, product_id, variant_id,
      name, price, quantity, discount_amount, total, stock_qty
    ) VALUES (
      gen_random_uuid(),
      v_order_id,
      v_pid,
      v_vid,
      v_line->>'name',
      (v_line->>'price')::NUMERIC,
      v_qty::INTEGER,
      0,
      (v_line->>'price')::NUMERIC * v_qty,
      v_need
    );

    UPDATE products
    SET stock      = COALESCE(stock, 0) - v_need,
        updated_at = NOW()
    WHERE id = v_pid
      AND track_stock = true;
  END LOOP;

  RETURN jsonb_build_object(
    'id',            v_order_id,
    'payment_token', v_token
  );
END;
$$;

REVOKE ALL ON FUNCTION public._create_boutique_order_impl(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._create_boutique_order_impl(jsonb) TO service_role;

NOTIFY pgrst, 'reload schema';
