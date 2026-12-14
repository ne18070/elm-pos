-- ============================================================================
-- Migration 212 : frais de livraison des commandes en ligne
--
-- Réglés par la boutique (« Ma boutique » dans l'app, Paramètres sur le web) :
--   businesses.delivery_fee       montant unique ; NULL = pas réglé (« à voir avec
--                                 la boutique »), 0 = livraison gratuite ;
--   businesses.delivery_free_from livraison gratuite à partir de ce sous-total.
-- Gardés sur la commande : orders.delivery_fee, COMPRIS dans orders.total
--   total = subtotal - discount_amount (+ TVA) + delivery_fee
-- donc encaissement, reste à payer et remboursement fonctionnent sans changement.
--
-- Corps repris tels quels des dernières versions, avec ces seuls ajouts :
--   _create_boutique_order_impl (162), update_pending_order (157 : une commande
--   modifiée garde ses frais), get_boutique_order (192 : renvoie delivery_fee).
-- ============================================================================

ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS delivery_fee       NUMERIC(12,2);
ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS delivery_free_from NUMERIC(12,2);
ALTER TABLE public.orders     ADD COLUMN IF NOT EXISTS delivery_fee       NUMERIC(12,2) NOT NULL DEFAULT 0;

ALTER TABLE public.businesses DROP CONSTRAINT IF EXISTS businesses_delivery_fee_check;
ALTER TABLE public.businesses ADD  CONSTRAINT businesses_delivery_fee_check
  CHECK (delivery_fee >= 0 AND delivery_free_from > 0);
ALTER TABLE public.orders     DROP CONSTRAINT IF EXISTS orders_delivery_fee_check;
ALTER TABLE public.orders     ADD  CONSTRAINT orders_delivery_fee_check CHECK (delivery_fee >= 0);

COMMENT ON COLUMN public.businesses.delivery_fee       IS 'Frais de livraison ; NULL = pas réglé, 0 = gratuit (migration 212)';
COMMENT ON COLUMN public.businesses.delivery_free_from IS 'Livraison gratuite à partir de ce sous-total (migration 212)';
COMMENT ON COLUMN public.orders.delivery_fee           IS 'Frais de livraison, compris dans total (migration 212)';


-- Frais pour ce sous-total. Même règle dans l'app (BoutiqueInfo.deliveryFeeFor) et
-- sur la vitrine web (boutiqueDeliveryFee).
CREATE OR REPLACE FUNCTION public._boutique_delivery_fee(p_business_id uuid, p_subtotal numeric)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
           WHEN b.delivery_free_from IS NOT NULL AND p_subtotal >= b.delivery_free_from THEN 0
           ELSE COALESCE(b.delivery_fee, 0)
         END
  FROM businesses b WHERE b.id = p_business_id;
$$;

REVOKE ALL ON FUNCTION public._boutique_delivery_fee(uuid, numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._boutique_delivery_fee(uuid, numeric) TO service_role;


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
    v_fee := public._boutique_delivery_fee(v_business.id, v_subtotal);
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


CREATE OR REPLACE FUNCTION public.update_pending_order(
  p_order_id        uuid,
  p_items           jsonb,
  p_tax_rate        numeric DEFAULT 0,
  p_tax_inclusive   boolean DEFAULT false,
  p_customer_name   text    DEFAULT NULL,
  p_customer_phone  text    DEFAULT NULL,
  p_notes           text    DEFAULT NULL,
  p_discount_amount numeric DEFAULT NULL,
  p_remove_coupon   boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order    orders%ROWTYPE;
  v_item     order_items%ROWTYPE;
  v_row      jsonb;
  v_old      jsonb;
  v_paid     numeric;
  v_qty      numeric;
  v_price    numeric;
  v_pid      uuid;
  v_vid      text;
  v_cons     numeric;
  v_need     numeric;
  v_stock    numeric;
  v_track    boolean;
  v_subtotal numeric := 0;
  v_taxable  numeric;
  v_tax      numeric;
  v_total    numeric;
  v_discount numeric;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  IF v_order.business_id <> get_user_business_id() THEN
    RAISE EXCEPTION 'Non autorisé';
  END IF;
  IF v_order.status <> 'pending' THEN
    RAISE EXCEPTION 'Seules les commandes en attente sont modifiables (statut : %)', v_order.status;
  END IF;

  SELECT COALESCE(SUM(amount), 0) INTO v_paid FROM payments WHERE order_id = p_order_id;
  IF v_paid > 0 THEN
    RAISE EXCEPTION 'Commande déjà partiellement encaissée — modification impossible';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Au moins un article est requis';
  END IF;

  PERFORM set_config('app.stock_reason', 'modif_commande', true);
  PERFORM set_config('app.stock_source_id', p_order_id::text, true);

  -- Consommation par unité des lignes d'origine, avant suppression.
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'product_id', product_id,
           'variant_id', variant_id,
           'price',      price,
           'cons',       COALESCE(stock_qty, quantity)::numeric / NULLIF(quantity, 0)
         )), '[]'::jsonb)
    INTO v_old
  FROM order_items WHERE order_id = p_order_id;

  FOR v_item IN SELECT * FROM order_items WHERE order_id = p_order_id LOOP
    UPDATE products
    SET stock = COALESCE(stock, 0) + COALESCE(v_item.stock_qty, v_item.quantity), updated_at = NOW()
    WHERE id = v_item.product_id AND track_stock = true;
  END LOOP;

  DELETE FROM order_items WHERE order_id = p_order_id;

  FOR v_row IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_qty   := COALESCE((v_row->>'quantity')::numeric, 0);
    v_price := COALESCE((v_row->>'price')::numeric, 0);
    v_pid   := (v_row->>'product_id')::uuid;
    v_vid   := NULLIF(v_row->>'variant_id', '');
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Quantité invalide pour « % »', COALESCE(v_row->>'name', '?');
    END IF;
    IF v_qty <> trunc(v_qty) THEN
      RAISE EXCEPTION 'Quantité entière requise pour « % » (reçu %)', COALESCE(v_row->>'name', '?'), v_qty;
    END IF;

    SELECT (o->>'cons')::numeric INTO v_cons
    FROM jsonb_array_elements(v_old) o
    WHERE o->>'product_id' = v_pid::text
      AND (o->>'variant_id') IS NOT DISTINCT FROM v_vid
    ORDER BY ((o->>'price')::numeric = v_price) DESC
    LIMIT 1;
    v_cons := COALESCE(NULLIF(v_cons, 0), _variant_stock_consumption(v_pid, v_vid));
    v_need := v_qty * v_cons;

    SELECT stock, track_stock INTO v_stock, v_track
    FROM products WHERE id = v_pid FOR UPDATE;

    IF COALESCE(v_track, false) AND COALESCE(v_stock, 0) < v_need THEN
      RAISE EXCEPTION 'Stock insuffisant pour « % » : % en stock, % demandé(s)',
        COALESCE(v_row->>'name', '?'), COALESCE(v_stock, 0), v_need;
    END IF;

    INSERT INTO order_items
      (order_id, product_id, variant_id, name, price, quantity, discount_amount, total, notes, stock_qty)
    VALUES (
      p_order_id,
      v_pid,
      v_vid,
      COALESCE(v_row->>'name', ''),
      v_price,
      v_qty,
      0,
      v_price * v_qty,
      v_row->>'notes',
      v_need
    );

    UPDATE products
    SET stock = COALESCE(stock, 0) - v_need, updated_at = NOW()
    WHERE id = v_pid AND track_stock = true;

    v_subtotal := v_subtotal + v_price * v_qty;
  END LOOP;

  v_discount := COALESCE(p_discount_amount, v_order.discount_amount, 0);
  IF v_discount < 0 THEN
    RAISE EXCEPTION 'La remise ne peut pas être négative';
  END IF;
  IF v_discount > v_subtotal THEN
    RAISE EXCEPTION 'La remise (%) dépasse le sous-total (%)', v_discount, v_subtotal;
  END IF;

  IF p_remove_coupon THEN
    PERFORM _release_order_coupons(v_order.coupon_id, v_order.coupon_ids);
  END IF;

  v_taxable := v_subtotal - v_discount;
  IF p_tax_inclusive THEN
    v_total := v_taxable;
    v_tax   := CASE WHEN p_tax_rate > 0 THEN round(v_taxable * p_tax_rate / (100 + p_tax_rate), 2) ELSE 0 END;
  ELSE
    v_tax   := round(v_taxable * p_tax_rate / 100, 2);
    v_total := v_taxable + v_tax;
  END IF;

  UPDATE orders SET
    subtotal        = v_subtotal,
    tax_amount      = v_tax,
    discount_amount = v_discount,
    coupon_id       = CASE WHEN p_remove_coupon THEN NULL ELSE coupon_id END,
    coupon_code     = CASE WHEN p_remove_coupon THEN NULL ELSE coupon_code END,
    coupon_notes    = CASE WHEN p_remove_coupon THEN NULL ELSE coupon_notes END,
    coupon_ids      = CASE WHEN p_remove_coupon THEN '[]'::jsonb ELSE coupon_ids END,
    coupon_codes    = CASE WHEN p_remove_coupon THEN '[]'::jsonb ELSE coupon_codes END,
    total           = v_total + COALESCE(v_order.delivery_fee, 0),
    customer_name   = COALESCE(p_customer_name, customer_name),
    customer_phone  = COALESCE(p_customer_phone, customer_phone),
    notes           = COALESCE(p_notes, notes),
    updated_at      = NOW()
  WHERE id = p_order_id;

  RETURN (SELECT to_jsonb(o.*) FROM orders o WHERE o.id = p_order_id);
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_pending_order(uuid, jsonb, numeric, boolean, text, text, text, numeric, boolean)
  TO authenticated, service_role;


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
BEGIN
  SELECT o.id, o.status, o.subtotal, o.delivery_fee, o.total,
         o.customer_name, o.customer_phone, o.delivery_address,
         o.delivery_type, o.delivery_status, o.source,
         o.notes, o.created_at
  INTO v_order
  FROM orders o
  WHERE o.payment_token = p_token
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

  RETURN jsonb_build_object(
    'id',               v_order.id,
    'status',           v_order.status,
    'subtotal',         v_order.subtotal,
    'delivery_fee',     v_order.delivery_fee,
    'total',            v_order.total,
    'customer_name',    v_order.customer_name,
    'customer_phone',   v_order.customer_phone,
    'delivery_address', v_order.delivery_address,
    'delivery_type',    v_order.delivery_type,
    'delivery_status',  v_order.delivery_status,
    'notes',            v_order.notes,
    'created_at',       v_order.created_at,
    'items',            COALESCE(v_items, '[]'::JSONB),
    'review_rating',    v_rating
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_boutique_order(UUID) TO anon, authenticated, service_role;
