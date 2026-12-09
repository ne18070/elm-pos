-- complete_order_payment : refuse un montant supérieur au reste dû.
--
-- Jusqu'ici, seul le statut 'pending' et un montant positif étaient vérifiés. Un
-- écran resté ouvert (app partenaire « Encaisser le solde ») envoyait le solde qu'il
-- avait chargé : si un acompte avait été encaissé entre-temps ailleurs (web, caisse),
-- le paiement dépassait le total et gonflait l'encaissé.
--
-- Le reste dû est calculé sous le verrou de la commande (FOR UPDATE) : deux
-- encaissements simultanés ne peuvent plus dépasser le total à eux deux. Le web
-- refusait déjà ce cas côté client (OrderDetail.tsx) ; le serveur fait désormais foi.
-- Corps identique à la migration 174 pour le reste.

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

  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status NOT IN ('pending') THEN
    RAISE EXCEPTION 'Cette commande ne peut plus recevoir de paiement complémentaire (statut : %)', v_order.status;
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
