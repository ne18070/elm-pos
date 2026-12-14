-- ============================================================================
-- Migration 226 : points de fidélité des annulations passées
--
-- La 225 rend les points au moment de l'annulation. Ici, même mouvement pour les commandes
-- et les travaux annulés avant elle : 'adjust' daté du jour où cette migration est lancée,
-- sur le nom et le numéro du retrait. Aucune notification n'est envoyée aux clients.
--
-- Pour voir d'abord ce qui sera rendu, par boutique :
--
--   SELECT b.name, COUNT(DISTINCT lower(btrim(t.client_name))) AS clients, -SUM(t.points) AS points
--     FROM loyalty_transactions t
--     JOIN businesses b ON b.id = t.business_id
--     LEFT JOIN orders o          ON o.id  = t.order_id
--     LEFT JOIN service_orders so ON so.id = t.service_order_id
--    WHERE t.type IN ('redeem', 'adjust') AND (o.status = 'cancelled' OR so.status = 'annule')
--    GROUP BY b.id, b.name
--   HAVING SUM(t.points) < 0;
--
-- Sans ordre imposé avec la 225. Rejouable : ce qui est déjà rendu ne l'est pas deux fois.
-- ============================================================================

INSERT INTO public.loyalty_transactions (business_id, client_name, client_phone, type, points, order_id, service_order_id, note)
SELECT t.business_id, MIN(t.client_name), MAX(t.client_phone), 'adjust', -SUM(t.points), t.order_id, t.service_order_id,
       CASE WHEN t.order_id IS NOT NULL THEN 'Points rendus : commande annulée'
            ELSE 'Points rendus : travail annulé' END
  FROM public.loyalty_transactions t
  LEFT JOIN public.orders o          ON o.id  = t.order_id
  LEFT JOIN public.service_orders so ON so.id = t.service_order_id
 WHERE t.type IN ('redeem', 'adjust')
   AND (o.status = 'cancelled' OR so.status = 'annule')
 GROUP BY t.business_id, t.order_id, t.service_order_id, lower(btrim(t.client_name))
HAVING SUM(t.points) < 0;
