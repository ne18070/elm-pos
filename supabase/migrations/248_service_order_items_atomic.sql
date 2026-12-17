-- Travaux (service_orders) : modifier les lignes d'un travail en une seule transaction.
--
-- Avant, le navigateur (updateServiceOrder) supprimait les lignes puis les réinsérait
-- sans lire les erreurs, puis réécrivait le total :
--   • insertion refusée (réseau, droits) : le travail gardait son nouveau total SANS
--     lignes, et l'écran disait « enregistré » ;
--   • travail payé modifié par le propriétaire : paid_amount = nouveau total, sans
--     aucune ligne de paiement — de l'argent jamais reçu (total en hausse) ou jamais
--     rendu (en baisse), et une comptabilité (migration 224, bâtie sur les paiements)
--     qui ne tombait plus juste ;
--   • total ramené sous les acomptes déjà reçus : reste à payer négatif ;
--   • lignes modifiées sur un autre poste entre-temps : écrasées sans le savoir.
--
-- update_service_order_items(travail, lignes, total affiché) :
--   • remplace les lignes et le total dans la même transaction, ligne du travail
--     verrouillée (un paiement ne s'intercale pas) ;
--   • refuse si le total a changé depuis l'affichage (hint 'service_order_changed') ;
--   • travail payé ou annulé : lignes modifiables (libellés, répartition) mais pas le
--     MONTANT (hint 'service_order_closed') — un encaissement ou un remboursement ne
--     s'invente pas en changeant le total ;
--   • refuse un total inférieur aux acomptes déjà reçus (hint 'below_paid') ;
--   • ne touche JAMAIS paid_amount (il ne suit que les paiements).
--
-- SECURITY INVOKER : les politiques RLS de service_orders / service_order_items
-- s'appliquent comme pour les écritures directes qu'elle remplace.

CREATE OR REPLACE FUNCTION public.update_service_order_items(
  p_order_id   uuid,
  p_items      jsonb,
  p_seen_total numeric
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_order service_orders;
  v_item  jsonb;
  v_total numeric := 0;
  v_name  text;
  v_price numeric;
  v_qty   integer;
BEGIN
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' THEN
    RAISE EXCEPTION 'Lignes invalides.';
  END IF;

  SELECT * INTO v_order FROM service_orders WHERE id = p_order_id FOR UPDATE;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Travail introuvable.';
  END IF;

  IF p_seen_total IS NOT NULL AND v_order.total IS DISTINCT FROM p_seen_total THEN
    RAISE EXCEPTION 'Ce travail vient d''être modifié sur un autre poste. Vérifiez-le puis recommencez.'
      USING HINT = 'service_order_changed';
  END IF;

  -- Contrôle des lignes et nouveau total, avant toute écriture
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_name  := btrim(coalesce(v_item->>'name', ''));
    v_price := (v_item->>'price')::numeric;
    v_qty   := (v_item->>'quantity')::integer;
    IF v_name = '' OR v_price IS NULL OR v_price < 0 OR v_qty IS NULL OR v_qty < 1 THEN
      RAISE EXCEPTION 'Ligne invalide : nom, prix (0 ou plus) et quantité (1 ou plus) sont requis.';
    END IF;
    v_total := v_total + v_price * v_qty;
  END LOOP;

  IF v_order.status IN ('paye', 'annule') AND v_total IS DISTINCT FROM v_order.total THEN
    RAISE EXCEPTION 'Ce travail est déjà % : son montant ne peut plus changer.',
                    CASE v_order.status WHEN 'paye' THEN 'payé' ELSE 'annulé' END
      USING HINT = 'service_order_closed';
  END IF;

  IF v_total < coalesce(v_order.paid_amount, 0) THEN
    RAISE EXCEPTION 'Le total ne peut pas être inférieur aux acomptes déjà reçus (%).', v_order.paid_amount
      USING HINT = 'below_paid';
  END IF;

  DELETE FROM service_order_items WHERE order_id = p_order_id;

  INSERT INTO service_order_items (order_id, service_id, name, price, quantity, total)
  SELECT p_order_id,
         nullif(i->>'service_id', '')::uuid,
         btrim(i->>'name'),
         (i->>'price')::numeric,
         (i->>'quantity')::integer,
         (i->>'price')::numeric * (i->>'quantity')::integer
    FROM jsonb_array_elements(p_items) AS i;

  UPDATE service_orders SET total = v_total WHERE id = p_order_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Modification refusée : vérifiez vos droits sur cet établissement.';
  END IF;

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.update_service_order_items(uuid, jsonb, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_service_order_items(uuid, jsonb, numeric) TO authenticated, service_role;
