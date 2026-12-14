-- ============================================================================
-- Migration 227 : un travail payé ou annulé est clos + carte de fidélité de la page de suivi
--
-- 1. Le statut d'un travail payé ou annulé ne change plus. Aucun écran ne le propose, mais un
--    écran resté ouvert ou l'API le permettaient encore :
--      - annulé puis rouvert : les points rendus étaient repris alors que le client avait pu les
--        dépenser ailleurs, son solde devenait négatif ;
--      - payé puis annulé : le client gardait les points gagnés sur ce travail.
--    Le message est déjà rédigé pour l'utilisateur ; le code l'identifie par son HINT.
--
-- 2. get_public_loyalty : les points rendus à une annulation (225, 226) ne sont plus comptés
--    comme échangés. La carte affichait « Cumulé 500, Échangé 400 » pour un solde de 500.
--
-- Sans ordre imposé avec le déploiement du web. Rejouable.
-- ============================================================================

-- ── 1. Travail clos ─────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public._service_orders_closed_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Ce travail est déjà % : son statut ne peut plus changer.',
                  CASE OLD.status WHEN 'paye' THEN 'payé' ELSE 'annulé' END
    USING ERRCODE = 'check_violation', HINT = 'service_order_closed';
END;
$$;
REVOKE ALL ON FUNCTION public._service_orders_closed_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_service_orders_closed_guard ON public.service_orders;
CREATE TRIGGER trg_service_orders_closed_guard
  BEFORE UPDATE OF status ON public.service_orders
  FOR EACH ROW
  WHEN (OLD.status IN ('paye', 'annule') AND NEW.status IS DISTINCT FROM OLD.status)
  EXECUTE FUNCTION public._service_orders_closed_guard();

-- ── 2. Carte de fidélité publique (corps 085, « Échangé » corrigé) ──────────

CREATE OR REPLACE FUNCTION public.get_public_loyalty(p_token TEXT)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business_id UUID;
  v_client_name TEXT;
  v_cfg         RECORD;
  v_balance     INTEGER := 0;
  v_earned      INTEGER := 0;
  v_redeemed    INTEGER := 0;
BEGIN
  -- Résoudre le token → business_id + client_name
  SELECT so.business_id, so.client_name
  INTO   v_business_id, v_client_name
  FROM   client_tracking_tokens t
  JOIN   service_orders so ON so.id = t.service_order_id
  WHERE  t.token = p_token
    AND  t.expires_at > NOW()
    AND  so.client_name IS NOT NULL
  LIMIT  1;

  IF v_business_id IS NULL OR v_client_name IS NULL THEN
    RETURN json_build_object('success', false);
  END IF;

  -- Config fidélité (doit exister et être active)
  SELECT * INTO v_cfg
  FROM   loyalty_config
  WHERE  business_id = v_business_id AND is_active = true;

  IF NOT FOUND THEN
    RETURN json_build_object('success', false);
  END IF;

  -- Calcul du solde (earn non expirés + redeem + adjust)
  SELECT
    COALESCE(SUM(CASE
      WHEN type = 'earn' AND (expires_at IS NULL OR expires_at >= CURRENT_DATE) THEN points
      WHEN type != 'earn' THEN points
      ELSE 0
    END), 0),
    COALESCE(SUM(CASE WHEN type = 'earn' THEN points ELSE 0 END), 0),
    -- Échangé = retraits moins points rendus ('adjust' : uniquement les annulations, 225)
    GREATEST(COALESCE(-SUM(points) FILTER (WHERE type IN ('redeem', 'adjust')), 0), 0)
  INTO v_balance, v_earned, v_redeemed
  FROM loyalty_transactions
  WHERE business_id = v_business_id
    AND LOWER(TRIM(client_name)) = LOWER(TRIM(v_client_name));

  RETURN json_build_object(
    'success',      true,
    'client_name',  v_client_name,
    'balance',      v_balance,
    'total_earned', v_earned,
    'total_redeemed', v_redeemed,
    'config', json_build_object(
      'earn_per',    v_cfg.earn_per,
      'point_value', v_cfg.point_value,
      'min_redeem',  v_cfg.min_redeem
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_public_loyalty(TEXT) TO anon, authenticated, service_role;
