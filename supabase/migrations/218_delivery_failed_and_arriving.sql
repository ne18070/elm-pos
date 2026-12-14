-- Migration 218 : livraison non aboutie et « J'arrive »
--
-- 1. « Non livrée » : le livreur (ou la boutique, pour un livreur sans compte) dit
--    pourquoi (client absent, injoignable, adresse introuvable, refusée, reportée).
--    La commande revient à « À livrer » (delivery_status 'assigned', compris par les
--    anciennes versions) avec delivery_failed_at : « Non livrée » jusqu'à ce qu'elle
--    reparte, change de livreur ou que la boutique la relance. La boutique est alertée
--    (shop-alert `delivery_failed`), le client aussi (order-notify `delivery_failed`).
-- 2. « J'arrive » : delivery_arriving_at, un message au client par départ. Aucun
--    téléphone à prévenir : rien n'est enregistré, le livreur lui écrit par WhatsApp.
--
-- Chaque tentative reste dans support_events (litiges).
-- Dépend de : 204, 205, 210, 215, 217.

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_failed_at     timestamptz;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_failed_reason text;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_failed_note   text;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_failed_count  integer NOT NULL DEFAULT 0;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS delivery_arriving_at   timestamptz;

COMMENT ON COLUMN public.orders.delivery_failed_at IS
  'Dernière tentative sans succès, NULL une fois la livraison relancée (migration 218). Motif et nombre restent.';

ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_delivery_failed_reason_check;
ALTER TABLE public.orders ADD  CONSTRAINT orders_delivery_failed_reason_check
  CHECK (delivery_failed_reason IS NULL
         OR delivery_failed_reason IN ('absent', 'unreachable', 'address', 'refused', 'postponed'));

ALTER TABLE public.support_events DROP CONSTRAINT IF EXISTS support_events_event_check;
ALTER TABLE public.support_events ADD  CONSTRAINT support_events_event_check CHECK (event IN
  ('changed', 'deleted', 'payment_changed', 'payment_deleted', 'note', 'handover', 'handover_wrong_code', 'handover_location', 'delivery_failed', 'delivery_relaunched', 'delivery_arriving'));

-- ── Repartie, remise ou confiée à un autre : l'échec et « J'arrive » tombent ──
-- Trigger : couvre aussi les anciennes versions et les UPDATE directs.
CREATE OR REPLACE FUNCTION public._orders_reset_delivery_attempt()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.livreur_id IS DISTINCT FROM OLD.livreur_id
     OR (NEW.delivery_status IS DISTINCT FROM OLD.delivery_status AND NEW.delivery_status <> 'assigned') THEN
    NEW.delivery_failed_at := NULL;
  END IF;
  IF NEW.livreur_id IS DISTINCT FROM OLD.livreur_id OR NEW.delivery_status IS DISTINCT FROM OLD.delivery_status THEN
    NEW.delivery_arriving_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_orders_reset_delivery_attempt ON public.orders;
CREATE TRIGGER trg_orders_reset_delivery_attempt
  BEFORE UPDATE OF delivery_status, livreur_id ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public._orders_reset_delivery_attempt();

-- ── « Non livrée » ──────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.report_delivery_failed(p_order_id uuid, p_reason text, p_note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
  v_note  text := nullif(left(btrim(COALESCE(p_note, '')), 160), '');
BEGIN
  IF p_reason IS NULL OR p_reason NOT IN ('absent', 'unreachable', 'address', 'refused', 'postponed') THEN
    RAISE EXCEPTION 'Choisissez pourquoi la commande n''a pas été livrée.';
  END IF;

  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  -- Réponse perdue (réseau) ou double appui : déjà noté
  IF v_order.delivery_failed_at IS NOT NULL AND v_order.delivery_status = 'assigned' THEN
    RETURN;
  END IF;
  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status IS DISTINCT FROM 'out_for_delivery' THEN
    RAISE EXCEPTION 'Cette commande n''est pas en cours de livraison.';
  END IF;

  UPDATE orders
     SET delivery_status        = 'assigned',
         out_for_delivery_at    = NULL,
         delivery_failed_reason = p_reason,
         delivery_failed_note   = v_note,
         delivery_failed_count  = delivery_failed_count + 1,
         delivery_failed_at     = clock_timestamp(),
         updated_at             = now()
   WHERE id = p_order_id;

  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'delivery_failed',
    jsonb_strip_nulls(jsonb_build_object(
      'reason', p_reason, 'note', v_note, 'attempt', v_order.delivery_failed_count + 1,
      'livreur_id', v_order.livreur_id)));

  -- Signalée par la boutique elle-même : inutile de l'alerter
  IF auth.uid() IS NOT NULL AND public._member_role(v_order.business_id) = 'livreur'
     AND public._shop_has_alert_targets(v_order.business_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'delivery_failed', 'orderId', p_order_id));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.report_delivery_failed(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_delivery_failed(uuid, text, text) TO authenticated, service_role;

-- ── La boutique relance : « À livrer » de nouveau, le livreur est prévenu ────
CREATE OR REPLACE FUNCTION public.relaunch_order_delivery(p_order_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Cette commande est déjà livrée ou close';
  END IF;
  IF v_order.delivery_failed_at IS NULL THEN
    RETURN;  -- déjà relancée, ou le livreur est reparti
  END IF;

  UPDATE orders SET delivery_failed_at = NULL, updated_at = now() WHERE id = p_order_id;
  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'delivery_relaunched', '{}'::jsonb);

  IF EXISTS (
    SELECT 1 FROM livreurs l
      JOIN partner_push_devices d ON d.business_id = l.business_id AND d.user_id = l.user_id
     WHERE l.id = v_order.livreur_id
  ) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_relaunch', 'orderId', p_order_id));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.relaunch_order_delivery(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.relaunch_order_delivery(uuid) TO authenticated, service_role;

-- ── « J'arrive » ────────────────────────────────────────────────────────────
-- Renvoie false si aucun téléphone du client ne peut être prévenu.
CREATE OR REPLACE FUNCTION public.announce_delivery_arrival(p_order_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status IS DISTINCT FROM 'out_for_delivery' THEN
    RAISE EXCEPTION 'Cette commande n''est pas en cours de livraison.';
  END IF;
  IF v_order.delivery_arriving_at IS NOT NULL THEN
    RETURN true;  -- un seul message par départ
  END IF;
  IF NOT EXISTS (SELECT 1 FROM client_order_push_devices WHERE order_id = p_order_id)
     AND NOT EXISTS (SELECT 1 FROM public.client_app_order_push_targets(p_order_id)) THEN
    RETURN false;
  END IF;

  UPDATE orders SET delivery_arriving_at = clock_timestamp(), updated_at = now() WHERE id = p_order_id;
  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'delivery_arriving', '{}'::jsonb);
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.announce_delivery_arrival(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.announce_delivery_arrival(uuid) TO authenticated, service_role;

-- ── Client prévenu (_notify_client_order, migration 217) ────────────────────
DROP TRIGGER IF EXISTS trg_orders_client_notify_failed ON public.orders;
CREATE TRIGGER trg_orders_client_notify_failed
  AFTER UPDATE OF delivery_failed_at ON public.orders
  FOR EACH ROW
  WHEN (NEW.delivery_failed_at IS NOT NULL AND NEW.delivery_failed_at IS DISTINCT FROM OLD.delivery_failed_at)
  EXECUTE FUNCTION public._notify_client_order('delivery_failed');

DROP TRIGGER IF EXISTS trg_orders_client_notify_arriving ON public.orders;
CREATE TRIGGER trg_orders_client_notify_arriving
  AFTER UPDATE OF delivery_arriving_at ON public.orders
  FOR EACH ROW
  WHEN (NEW.delivery_arriving_at IS NOT NULL AND NEW.delivery_arriving_at IS DISTINCT FROM OLD.delivery_arriving_at)
  EXECUTE FUNCTION public._notify_client_order('arriving');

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
         o.delivery_fee_open AND o.delivery_fee_set_at IS NULL AS fee_pending,
         o.delivery_failed_at, o.delivery_failed_reason, o.delivery_arriving_at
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
    'delivery_code',    v_code,
    -- Dernière tentative sans succès, tant que la livraison n'est pas repartie (218)
    'delivery_failed_reason', CASE WHEN v_order.status IN ('pending', 'paid') AND v_order.delivery_failed_at IS NOT NULL
                                   THEN v_order.delivery_failed_reason END,
    'delivery_arriving', v_order.status IN ('pending', 'paid') AND v_order.delivery_status = 'out_for_delivery'
                         AND v_order.delivery_arriving_at IS NOT NULL
  );
END;
$$;
GRANT EXECUTE ON FUNCTION public.get_boutique_order(UUID) TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
