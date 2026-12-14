-- ============================================================================
-- Migration 221 : comptabilité, écritures des paiements reçus après la vente
--
-- syncAccounting (services/supabase/accounting.ts) crée désormais une écriture par
-- paiement reçu un autre jour que la vente, ou après la comptabilisation de la vente :
-- source = 'order', source_id = payments.id, datée du jour du paiement.
--
-- _reset_order_journal_entry (220) ne retirait que l'écriture de la vente. Un paiement
-- requalifié en espèces (requalify_livreur_payment) gardait donc son écriture en Mobile
-- Money ou en banque. Elle retire maintenant aussi celles des paiements : la prochaine
-- synchronisation refait le tout. Pour une commande annulée, l'écriture d'annulation part
-- avec les autres : il ne reste rien à inverser, et rien n'est refait.
--
-- Rejouable : à relancer si une première version de ce fichier a déjà été appliquée.
--
-- À appliquer APRÈS la 220. Sans elle, la synchronisation fonctionne ; seule la
-- correction d'un paiement déjà comptabilisé ne suit pas.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._reset_order_journal_entry(p_business_id uuid, p_order_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  DELETE FROM journal_entries
   WHERE business_id = p_business_id
     AND ((source = 'order'
           AND (source_id = p_order_id
                OR source_id IN (SELECT id FROM payments WHERE order_id = p_order_id)))
          OR (source = 'refund' AND source_id = p_order_id
              AND EXISTS (SELECT 1 FROM orders WHERE id = p_order_id AND status = 'cancelled')));
$$;
REVOKE ALL ON FUNCTION public._reset_order_journal_entry(uuid, uuid) FROM PUBLIC, anon, authenticated;
