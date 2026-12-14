-- ============================================================================
-- Migration 217 : la boutique fixe les frais de livraison « à voir avec la boutique »
--
--   orders.delivery_fee_open   : aucun montant n'a été annoncé au client en commandant
--                                (pas de tarif, trop loin, sans position, ancienne appli)
--   orders.delivery_fee_set_at : la boutique a fixé ou modifié les frais
--   À fixer = delivery_fee_open ET delivery_fee_set_at NULL.
--
-- set_order_delivery_fee : seulement une commande en ligne à livrer, pas encore payée
-- ni livrée. Montant annoncé au client en commandant : il peut baisser, jamais
-- monter. Le client est prévenu du nouveau total (trigger → /order-notify).
--
-- Corps repris, avec ces seuls ajouts : create_boutique_order (211),
-- get_boutique_order (213 : + delivery_fee_pending), _notify_client_order (199 :
-- + évènement). _boutique_delivery_fee (212, 216) : même règle, écrite une seule fois
-- dans _boutique_delivery_fee_known.
-- ============================================================================

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_fee_open   boolean NOT NULL DEFAULT false;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_fee_set_at timestamptz;

COMMENT ON COLUMN public.orders.delivery_fee_open   IS 'Frais non annoncés au client en commandant : la boutique les fixe (migration 217)';
COMMENT ON COLUMN public.orders.delivery_fee_set_at IS 'Frais fixés ou modifiés par la boutique (migration 217)';

-- Frais connus, NULL = à voir avec la boutique. p_by_distance : l'application connaît
-- les tarifs par distance (216), sinon montant unique.
CREATE OR REPLACE FUNCTION public._boutique_delivery_fee_known(
  p_business_id uuid, p_subtotal numeric, p_point jsonb, p_by_distance boolean
)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
           WHEN p_by_distance AND b.delivery_zones IS NOT NULL AND b.latitude IS NOT NULL THEN COALESCE(
             (SELECT CASE WHEN p_subtotal >= b.delivery_free_from THEN 0 ELSE (z ->> 'fee')::numeric END
                FROM jsonb_array_elements(b.delivery_zones) z
               WHERE public._distance_m(b.latitude, b.longitude,
                       (p_point ->> 'latitude')::double precision,
                       (p_point ->> 'longitude')::double precision) <= round((z ->> 'km')::numeric * 1000)
               ORDER BY (z ->> 'km')::numeric
               LIMIT 1),
             b.delivery_fee)
           WHEN p_subtotal >= b.delivery_free_from THEN 0
           ELSE b.delivery_fee
         END
  FROM businesses b WHERE b.id = p_business_id;
$$;
REVOKE ALL ON FUNCTION public._boutique_delivery_fee_known(uuid, numeric, jsonb, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._boutique_delivery_fee_known(uuid, numeric, jsonb, boolean) TO service_role;

CREATE OR REPLACE FUNCTION public._boutique_delivery_fee(p_business_id uuid, p_subtotal numeric)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$ SELECT COALESCE(public._boutique_delivery_fee_known(p_business_id, p_subtotal, NULL, false), 0); $$;

CREATE OR REPLACE FUNCTION public._boutique_delivery_fee(p_business_id uuid, p_subtotal numeric, p_point jsonb)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$ SELECT COALESCE(public._boutique_delivery_fee_known(p_business_id, p_subtotal, p_point, true), 0); $$;

-- Commandes en cours chez une boutique qui n'a rien réglé : frais à fixer aussi
UPDATE public.orders o
   SET delivery_fee_open = true
  FROM public.businesses b
 WHERE b.id = o.business_id
   AND o.source = 'boutique' AND o.delivery_type = 'delivery' AND o.status = 'pending'
   AND o.delivery_status IS DISTINCT FROM 'delivered'
   AND o.delivery_fee = 0 AND o.delivery_fee_set_at IS NULL AND NOT o.delivery_fee_open
   AND o.created_at > now() - INTERVAL '30 days'
   AND public._boutique_delivery_fee_known(b.id, o.subtotal, NULL, false) IS NULL;

-- ── Commande : frais à fixer ou non ─────────────────────────────────────────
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

    -- Frais non annoncés au client (217) : la boutique les fixera. Ancienne version de
    -- l'appli comprise : elle n'affiche aucun frais, même si la boutique en a réglé.
    SELECT public._boutique_delivery_fee_known(o.business_id, o.subtotal, v_location,
             COALESCE(order_data->'delivery_fee_by_distance' = 'true'::jsonb, false))
      INTO v_known FROM public.orders o WHERE o.id = (v_result->>'id')::uuid;
    UPDATE public.orders SET delivery_fee_open = true
     WHERE id = (v_result->>'id')::uuid AND delivery_fee = 0 AND v_known IS DISTINCT FROM 0;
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

-- ── La boutique fixe les frais ──────────────────────────────────────────────
-- Renvoie { delivery_fee, total, client_notified } ; client_notified = false : aucun
-- téléphone du client à prévenir, la boutique lui écrit elle-même.
CREATE OR REPLACE FUNCTION public.set_order_delivery_fee(p_order_id uuid, p_fee numeric)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
  v_fee   numeric := round(p_fee, 2);
  v_total numeric;
  v_paid  numeric;
BEGIN
  -- NOT BETWEEN refuse aussi NaN
  IF v_fee IS NULL OR v_fee NOT BETWEEN 0 AND 99999999 THEN
    RAISE EXCEPTION 'Montant des frais de livraison invalide.';
  END IF;

  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable.';
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.source IS DISTINCT FROM 'boutique' OR v_order.delivery_type IS DISTINCT FROM 'delivery' THEN
    RAISE EXCEPTION 'Seules les commandes en ligne à livrer ont des frais de livraison.';
  END IF;
  IF v_order.status = 'paid' THEN
    RAISE EXCEPTION 'Commande déjà payée : ses frais ne changent plus.';
  END IF;
  IF v_order.status <> 'pending' OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Commande terminée : ses frais ne changent plus.';
  END IF;
  IF NOT v_order.delivery_fee_open AND v_fee > v_order.delivery_fee THEN
    RAISE EXCEPTION 'Le client a commandé avec ces frais : vous pouvez seulement les baisser.';
  END IF;

  v_total := v_order.total - v_order.delivery_fee + v_fee;
  SELECT COALESCE(SUM(amount), 0) INTO v_paid FROM payments WHERE order_id = p_order_id;
  IF v_paid > 0 AND v_total <= v_paid THEN
    RAISE EXCEPTION 'Le client a déjà versé ce montant ou plus : frais trop bas.';
  END IF;

  -- Déjà ce montant : rien à changer, client pas dérangé deux fois
  IF v_fee <> v_order.delivery_fee OR (v_order.delivery_fee_open AND v_order.delivery_fee_set_at IS NULL) THEN
    UPDATE orders
       SET delivery_fee = v_fee, total = v_total, delivery_fee_set_at = clock_timestamp(), updated_at = now()
     WHERE id = p_order_id;
  END IF;

  RETURN jsonb_build_object(
    'delivery_fee', v_fee, 'total', v_total,
    'client_notified', EXISTS (SELECT 1 FROM client_order_push_devices WHERE order_id = p_order_id)
                    OR EXISTS (SELECT 1 FROM public.client_app_order_push_targets(p_order_id)));
END;
$$;
REVOKE ALL ON FUNCTION public.set_order_delivery_fee(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_order_delivery_fee(uuid, numeric) TO authenticated, service_role;

-- ── Client prévenu du nouveau total ─────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._notify_client_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  -- Personne à prévenir : on n'appelle pas le serveur
  IF NOT EXISTS (SELECT 1 FROM client_order_push_devices WHERE order_id = NEW.id)
     AND NOT (
       NEW.customer_phone IS NOT NULL AND EXISTS (
         SELECT 1 FROM client_app_links l
          WHERE l.business_id = NEW.business_id
            AND l.phone_normalized = public.normalize_phone(NEW.customer_phone)
            AND l.unlinked_at IS NULL
       )
     ) THEN
    RETURN NEW;
  END IF;

  BEGIN
    SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
    SELECT decrypted_secret INTO v_secret
      FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
    IF v_url IS NULL OR v_secret IS NULL THEN
      RETURN NEW;
    END IF;
    PERFORM net.http_post(
      url     := regexp_replace(v_url, '/notify/?$', '/order-notify'),
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
      -- Argument du trigger : l'évènement, absent pour un changement d'étape
      body    := jsonb_strip_nulls(jsonb_build_object('orderId', NEW.id, 'event', TG_ARGV[0]))
    );
  EXCEPTION WHEN OTHERS THEN
    -- Une notification ne doit jamais empêcher un encaissement ou une remise
    RAISE WARNING 'Notification de commande ignorée : %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._notify_client_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_client_notify_fee ON public.orders;
CREATE TRIGGER trg_orders_client_notify_fee
  AFTER UPDATE OF delivery_fee_set_at ON public.orders
  FOR EACH ROW
  WHEN (NEW.delivery_fee_set_at IS DISTINCT FROM OLD.delivery_fee_set_at)
  EXECUTE FUNCTION public._notify_client_order('delivery_fee');

-- ── Lecture par le client ───────────────────────────────────────────────────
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
         o.delivery_fee_open AND o.delivery_fee_set_at IS NULL AS fee_pending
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
    'delivery_code',    v_code
  );
END;
$$;
GRANT EXECUTE ON FUNCTION public.get_boutique_order(UUID) TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
