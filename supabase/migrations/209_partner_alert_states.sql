-- ============================================================
-- Migration 209 : état des alertes de l'espace partenaire, toutes boutiques du compte
-- ============================================================
--
-- L'appli retire de la barre de notifications les alertes déjà traitées
-- (`shop-order-<id>`, `livreur-order-<id>`, `shop-rdv-<id>` — PartnerAlertCleanup).
-- Elle relisait les commandes / rendez-vous par la RLS, qui ne renvoie que la
-- boutique affichée : sur un compte à plusieurs boutiques, une alerte introuvable
-- pouvait être celle d'une autre boutique, donc gardée… et une commande retirée
-- au livreur (réattribuée) ne se retrouvait jamais, même sa boutique ouverte :
-- l'alerte et le nombre sur l'icône restaient pour toujours.
--
-- partner_alert_states lit l'état de ces commandes / rendez-vous dans TOUTES les
-- boutiques dont l'appelant est membre, sans dépendre de la boutique active :
--   - équipe (propriétaire, admin, gérant, caissier…) : les commandes et rendez-vous
--     de sa boutique ;
--   - livreur : seulement les commandes qui lui sont attribuées (is_my_livreur),
--     jamais de rendez-vous.
-- Une ligne absente veut donc dire « plus rien à faire pour ce compte » :
-- supprimée, accès retiré, ou commande confiée à un autre livreur.
--
-- Dépend de : 185 (appointments), 204 (_member_role, is_my_livreur).

CREATE OR REPLACE FUNCTION public.partner_alert_states(
  p_order_ids       uuid[] DEFAULT '{}',
  p_appointment_ids uuid[] DEFAULT '{}'
)
RETURNS TABLE (
  kind            text,   -- 'order' | 'appointment'
  id              uuid,
  status          text,
  delivery_type   text,
  delivery_status text,
  livreur_id      uuid
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN;
  END IF;
  -- Une barre de notifications n'en garde pas tant : au-delà, ce n'est pas l'appli
  IF COALESCE(cardinality(p_order_ids), 0) > 200 OR COALESCE(cardinality(p_appointment_ids), 0) > 200 THEN
    RAISE EXCEPTION 'TROP_D_ALERTES: 200 identifiants au plus par liste'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  RETURN QUERY
  SELECT 'order'::text, o.id, o.status::text, o.delivery_type::text, o.delivery_status::text, o.livreur_id
    FROM orders o
    CROSS JOIN LATERAL (SELECT public._member_role(o.business_id) AS role) m
   WHERE o.id = ANY(COALESCE(p_order_ids, '{}'))
     AND m.role IS NOT NULL
     AND (m.role <> 'livreur' OR public.is_my_livreur(o.livreur_id));

  RETURN QUERY
  SELECT 'appointment'::text, a.id, a.status::text, NULL::text, NULL::text, NULL::uuid
    FROM appointments a
    CROSS JOIN LATERAL (SELECT public._member_role(a.business_id) AS role) m
   WHERE a.id = ANY(COALESCE(p_appointment_ids, '{}'))
     AND m.role IS NOT NULL
     AND m.role <> 'livreur';
END;
$$;

REVOKE ALL ON FUNCTION public.partner_alert_states(uuid[], uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.partner_alert_states(uuid[], uuid[]) TO authenticated, service_role;
