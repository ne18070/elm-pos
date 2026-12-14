-- ============================================================================
-- Migration 228 : annuler une commande telle que l'écran l'a montrée + « Prêt » à emporter
--
-- 1. cancel_order(p_order_id, p_seen_paid) : p_seen_paid = total déjà payé affiché à l'écran.
--    Si un versement a été encaissé entre-temps, l'annulation est refusée : la caisse le
--    compterait comme rendu au client sans que personne n'ait dit de le rendre. Même règle que
--    les travaux d'atelier (227). Sans p_seen_paid (anciennes versions) : annule comme avant.
--
-- 2. « À emporter & Livraison » : orders.ready_at + mark_order_ready. La page écrivait « ready »
--    et « completed » dans orders.status, que la base refuse. Le statut reste celui du paiement ;
--    la remise au client passe par delivery_status (confirm_order_delivery), comme partout.
--
-- À appliquer AVANT de déployer le web et l'app (ils envoient p_seen_paid). Rejouable.
-- ============================================================================

-- ── 1. Annulation ───────────────────────────────────────────────────────────

-- Paramètre ajouté : l'ancienne signature doit partir, sinon l'appel à un seul paramètre
-- devient ambigu
DROP FUNCTION IF EXISTS public.cancel_order(uuid);

-- Corps 174 + p_seen_paid
CREATE OR REPLACE FUNCTION public.cancel_order(p_order_id UUID, p_seen_paid NUMERIC DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public AS $$
DECLARE
  v_order orders%ROWTYPE;
  v_item  order_items%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;

  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status NOT IN ('paid', 'pending') THEN
    RAISE EXCEPTION 'Impossible d''annuler une commande avec le statut : %', v_order.status;
  END IF;

  IF ABS(COALESCE(v_order.amount_paid, 0) - p_seen_paid) > 0.01 THEN
    RAISE EXCEPTION 'Les paiements de cette commande viennent de changer. Vérifiez-la puis recommencez.'
      USING ERRCODE = 'check_violation', HINT = 'order_changed';
  END IF;

  PERFORM set_config('app.stock_reason', 'annulation', true);
  PERFORM set_config('app.stock_source_id', p_order_id::text, true);

  FOR v_item IN
    SELECT * FROM order_items WHERE order_id = p_order_id
  LOOP
    -- Demande WhatsApp jamais soldée : son stock n'a jamais été décrémenté.
    CONTINUE WHEN v_order.source = 'whatsapp' AND v_order.status = 'pending' AND v_item.stock_qty IS NULL;

    UPDATE products
    SET stock      = COALESCE(stock, 0) + COALESCE(v_item.stock_qty, v_item.quantity),
        updated_at = NOW()
    WHERE id = v_item.product_id
      AND track_stock = true;
  END LOOP;

  PERFORM _release_order_coupons(v_order.coupon_id, v_order.coupon_ids);

  UPDATE orders
  SET status     = 'cancelled',
      updated_at = NOW()
  WHERE id = p_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.cancel_order(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_order(uuid, numeric) TO authenticated, service_role;

-- ── 2. À emporter & livraison : commande prête ──────────────────────────────

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS ready_at timestamptz;

COMMENT ON COLUMN public.orders.ready_at IS
  'Commande à emporter / en livraison prête à être remise (mark_order_ready). NULL : en préparation.';

CREATE OR REPLACE FUNCTION public.mark_order_ready(p_order_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
BEGIN
  SELECT business_id INTO v_business FROM orders WHERE id = p_order_id;
  IF v_business IS NULL THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_access(v_business);

  UPDATE orders
     SET ready_at   = COALESCE(ready_at, now()),
         updated_at = now()
   WHERE id = p_order_id
     AND status IN ('paid', 'pending')
     AND delivery_status <> 'delivered';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cette commande est annulée ou déjà remise au client.';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.mark_order_ready(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_order_ready(uuid) TO authenticated, service_role;
