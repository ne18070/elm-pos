-- ============================================================================
-- 240 — Une boutique ne commande pas chez elle-même
-- ============================================================================
-- Refusé quand le client est la boutique elle-même :
--   • commande en ligne (orders.source = 'boutique', appli ou site) ;
--   • demande de travaux publique (service_orders.source = 'public') ;
--   • demande de rendez-vous (appointments : seulement créés par request_appointment).
-- Deux indices :
--   • l'appelant connecté fait partie de l'équipe (propriétaire ou membre, tout
--     rôle SAUF livreur : un livreur est aussi un client) — cas du site ouvert
--     dans le navigateur où le tableau de bord est connecté ;
--   • le numéro du client est celui de la boutique (phone ou phone2) — l'appli
--     cliente est anonyme : c'est le seul indice côté serveur. L'appli vérifie en
--     plus l'équipe du compte partenaire du téléphone (PartnerSession.isTeamMemberOf).
-- Pourquoi : demandes fictives (chiffres gonflés, avis, base clients polluée).
-- Une vente au comptoir ou un travail saisi par la boutique (caisse, source
-- 'dashboard') n'est pas concerné.
-- Triggers plutôt que dans les RPC : couvre toutes leurs versions sans recopier leur corps.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._assert_not_own_shop(p_business_id uuid, p_phone text)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role  text;
  v_phone text := public.normalize_phone(p_phone);
BEGIN
  IF auth.uid() IS NOT NULL THEN
    v_role := public._member_role(p_business_id);
    IF v_role IS NOT NULL AND v_role <> 'livreur' THEN
      RAISE EXCEPTION 'PROPRE_BOUTIQUE: Vous faites partie de l’équipe de cette boutique : vous ne pouvez pas y commander comme client. Pour une vente, utilisez la caisse.'
        USING ERRCODE = 'check_violation', HINT = 'own_shop';
    END IF;
  END IF;

  IF v_phone IS NOT NULL AND EXISTS (
       SELECT 1 FROM businesses b
        WHERE b.id = p_business_id
          AND v_phone IN (public.normalize_phone(b.phone), public.normalize_phone(b.phone2))
     ) THEN
    RAISE EXCEPTION 'PROPRE_BOUTIQUE: Ce numéro est celui de la boutique : une boutique ne peut pas commander chez elle-même. Pour une vente, utilisez la caisse.'
      USING ERRCODE = 'check_violation', HINT = 'own_shop';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_not_own_shop(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._assert_not_own_shop(uuid, text) TO service_role;

-- ── Commandes en ligne ──────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._orders_no_self_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_not_own_shop(NEW.business_id, NEW.customer_phone);
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._orders_no_self_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_no_self_order ON public.orders;
CREATE TRIGGER trg_orders_no_self_order
  BEFORE INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.source = 'boutique')
  EXECUTE FUNCTION public._orders_no_self_order();

-- ── Demandes de travaux publiques ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._service_orders_no_self_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_not_own_shop(NEW.business_id, NEW.client_phone);
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._service_orders_no_self_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_service_orders_no_self_order ON public.service_orders;
CREATE TRIGGER trg_service_orders_no_self_order
  BEFORE INSERT ON public.service_orders
  FOR EACH ROW
  WHEN (NEW.source = 'public')
  EXECUTE FUNCTION public._service_orders_no_self_order();

-- ── Demandes de rendez-vous ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._appointments_no_self_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_not_own_shop(NEW.business_id, NEW.client_phone);
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._appointments_no_self_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_appointments_no_self_order ON public.appointments;
CREATE TRIGGER trg_appointments_no_self_order
  BEFORE INSERT ON public.appointments
  FOR EACH ROW
  EXECUTE FUNCTION public._appointments_no_self_order();
