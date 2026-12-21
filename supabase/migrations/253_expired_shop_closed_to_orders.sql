-- ============================================================================
-- Migration 253 : abonnement expiré = plus de NOUVELLES demandes en ligne
--
-- Une boutique dont l'abonnement a expiré n'a plus accès à son espace, mais sa page
-- publique acceptait toujours des commandes : personne ne les voyait, le client attendait.
--   * Nouvelle commande en ligne, demande de prestation publique ou demande de
--     rendez-vous : refusée (hint shop_closed), sans dire pourquoi au client.
--   * Les commandes déjà passées se terminent : le site et l'appli laissent la boutique
--     ouvrir ses commandes, et le livreur ses livraisons. Rien ne change côté serveur.
--
-- shop_takes_orders(id) : même règle que l'accès à l'espace (get_my_subscription +
-- getEffectiveStatus, services/supabase/subscriptions.ts) — à changer ensemble. Lisible
-- par tous : les pages publiques l'annoncent avant que le client remplisse son panier.
--
-- Pas de code devant le message : les versions déjà installées de l'appli l'afficheraient.
-- À appliquer APRÈS la 252. Rejouable.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.shop_takes_orders(p_business_id uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_owner uuid;
  s       subscriptions%ROWTYPE;
BEGIN
  SELECT user_id INTO v_owner FROM business_members
   WHERE business_id = p_business_id AND role = 'owner' LIMIT 1;
  IF v_owner IS NULL THEN
    SELECT owner_id INTO v_owner FROM businesses WHERE id = p_business_id;
  END IF;
  SELECT * INTO s FROM subscriptions WHERE owner_id = v_owner LIMIT 1;
  RETURN COALESCE(CASE s.status
    WHEN 'active' THEN s.expires_at    IS NULL OR s.expires_at    >= now()
    WHEN 'trial'  THEN s.trial_ends_at IS NULL OR s.trial_ends_at >= now()
  END, false);
END;
$$;
REVOKE ALL ON FUNCTION public.shop_takes_orders(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.shop_takes_orders(uuid) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public._assert_shop_takes_orders()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.shop_takes_orders(NEW.business_id) THEN
    RAISE EXCEPTION 'Cet établissement ne prend pas de demandes en ligne pour le moment. Contactez-le directement.'
      USING ERRCODE = 'check_violation', HINT = 'shop_closed';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_shop_takes_orders() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_shop_takes_orders ON public.orders;
CREATE TRIGGER trg_orders_shop_takes_orders
  BEFORE INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.source = 'boutique')
  EXECUTE FUNCTION public._assert_shop_takes_orders();

DROP TRIGGER IF EXISTS trg_service_orders_shop_takes_orders ON public.service_orders;
CREATE TRIGGER trg_service_orders_shop_takes_orders
  BEFORE INSERT ON public.service_orders
  FOR EACH ROW
  WHEN (NEW.source = 'public')
  EXECUTE FUNCTION public._assert_shop_takes_orders();

DROP TRIGGER IF EXISTS trg_appointments_shop_takes_orders ON public.appointments;
CREATE TRIGGER trg_appointments_shop_takes_orders
  BEFORE INSERT ON public.appointments
  FOR EACH ROW
  EXECUTE FUNCTION public._assert_shop_takes_orders();

NOTIFY pgrst, 'reload schema';
