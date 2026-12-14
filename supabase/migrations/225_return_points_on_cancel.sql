-- ============================================================================
-- Migration 225 : les points de fidélité utilisés sont rendus à l'annulation
--
-- Commande ou travail d'atelier payé (en partie) avec des points puis annulé : les points
-- restaient perdus pour le client. Ils reviennent maintenant sur son solde, quel que soit
-- l'endroit d'où l'on annule (caisse, web, app, API).
--
-- Mouvement 'adjust' lié à la commande, en face du retrait 'redeem' : l'historique garde les
-- deux. Un travail rouvert reprend les points, car son paiement en points compte de nouveau.
--
-- Ne concerne ni les remboursements (rendus en argent), ni les annulations passées (226).
-- Sans ordre imposé avec le déploiement du web. Rejouable.
-- ============================================================================

-- TG_ARGV[0] : statut « annulé » de la table
CREATE OR REPLACE FUNCTION public._return_points_on_cancel()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order     uuid    := CASE WHEN TG_TABLE_NAME = 'orders' THEN NEW.id END;
  v_service   uuid    := CASE WHEN TG_TABLE_NAME = 'service_orders' THEN NEW.id END;
  v_cancelled boolean := NEW.status = TG_ARGV[0];
BEGIN
  INSERT INTO loyalty_transactions (business_id, client_name, client_phone, type, points, order_id, service_order_id, note)
  SELECT NEW.business_id, MIN(client_name), MAX(client_phone), 'adjust',
         -- Annulé : retraits et retours s'équilibrent. Rouvert : les retours sont repris.
         -SUM(points) FILTER (WHERE v_cancelled OR type = 'adjust'),
         v_order, v_service,
         CASE WHEN NOT v_cancelled      THEN 'Points repris : annulation levée'
              WHEN v_order IS NOT NULL  THEN 'Points rendus : commande annulée'
              ELSE 'Points rendus : travail annulé' END
    FROM loyalty_transactions
   WHERE (order_id = v_order OR service_order_id = v_service)
     AND type IN ('redeem', 'adjust')
   GROUP BY lower(btrim(client_name))
  HAVING SUM(points) FILTER (WHERE v_cancelled OR type = 'adjust') <> 0;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._return_points_on_cancel() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_return_points ON public.orders;
CREATE TRIGGER trg_orders_return_points
  AFTER UPDATE OF status ON public.orders
  FOR EACH ROW
  WHEN (NEW.status IS DISTINCT FROM OLD.status AND 'cancelled' IN (NEW.status, OLD.status))
  EXECUTE FUNCTION public._return_points_on_cancel('cancelled');

DROP TRIGGER IF EXISTS trg_service_orders_return_points ON public.service_orders;
CREATE TRIGGER trg_service_orders_return_points
  AFTER UPDATE OF status ON public.service_orders
  FOR EACH ROW
  WHEN (NEW.status IS DISTINCT FROM OLD.status AND 'annule' IN (NEW.status, OLD.status))
  EXECUTE FUNCTION public._return_points_on_cancel('annule');

-- Recherche des mouvements d'une commande à chaque annulation
CREATE INDEX IF NOT EXISTS loyalty_tx_order         ON public.loyalty_transactions (order_id)         WHERE order_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS loyalty_tx_service_order ON public.loyalty_transactions (service_order_id) WHERE service_order_id IS NOT NULL;
