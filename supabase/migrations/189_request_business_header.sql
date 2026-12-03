-- ============================================================================
-- Migration 189 : établissement actif par appareil (en-tête x-business-id)
--
-- Symptôme : un utilisateur de plusieurs établissements (propriétaire de A,
-- gérant de B…) voit ses listes vides et ses écritures refusées sur un appareil
-- dès qu'un autre appareil bascule ailleurs. La RLS (get_user_business_id /
-- get_user_role) lisait users.business_id, un seul champ partagé par le web, la
-- caisse Electron et l'app partenaire : chacun le réécrivait (switch_business)
-- pour lui-même, et la caisse — qui ne réaligne qu'au chargement / au retour sur
-- la fenêtre — perdait l'accès à ses propres données (paiements refusés, file de
-- synchro en échec) pendant que le téléphone travaillait sur l'autre boutique.
--
-- Correctif : chaque client envoie l'établissement qu'il affiche dans l'en-tête
-- HTTP x-business-id (lu par PostgREST dans request.headers). Il n'est retenu
-- que si l'appelant en est membre (business_members) — on ne peut choisir que
-- parmi ses propres établissements, exactement comme switch_business, qui reste
-- appelable. Le rôle vient alors de cette membership. Sans en-tête valide (appel
-- ancien client, Realtime, triggers, service_role…) : users.business_id comme avant.
--
-- Toutes les policies existantes passent par ces deux fonctions : aucune n'est
-- réécrite. get_my_subscription suit aussi l'établissement de l'en-tête, et
-- renvoie l'abonnement du propriétaire de CET établissement (avant : celui de
-- l'appelant dès qu'il en possédait un, même en gérant la boutique d'un autre).
-- ============================================================================

-- ── 1. Établissement demandé par l'en-tête (null si absent ou mal formé) ──────
CREATE OR REPLACE FUNCTION public.request_business_id()
RETURNS UUID
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
           WHEN h ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           THEN h::uuid
         END
  FROM (
    SELECT nullif(current_setting('request.headers', true), '')::json ->> 'x-business-id' AS h
  ) s;
$$;

-- ── 2. Établissement actif : en-tête si membre, sinon profil ─────────────────
CREATE OR REPLACE FUNCTION public.get_user_business_id()
RETURNS UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT coalesce(
    (SELECT bm.business_id
       FROM business_members bm
      WHERE bm.user_id = auth.uid()
        AND bm.business_id = public.request_business_id()),
    (SELECT u.business_id FROM users u WHERE u.id = auth.uid())
  );
$$;

-- ── 3. Rôle : celui de la membership de l'en-tête, sinon profil ──────────────
CREATE OR REPLACE FUNCTION public.get_user_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT coalesce(
    (SELECT bm.role
       FROM business_members bm
      WHERE bm.user_id = auth.uid()
        AND bm.business_id = public.request_business_id()),
    (SELECT u.role FROM users u WHERE u.id = auth.uid())
  );
$$;

-- ── 4. Abonnement : celui du propriétaire de l'établissement actif ───────────
CREATE OR REPLACE FUNCTION public.get_my_subscription()
RETURNS SETOF subscriptions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_biz_id   uuid;
  v_owner_id uuid;
BEGIN
  -- 1. Établissement actif (en-tête de l'appareil, sinon profil)
  v_biz_id := public.get_user_business_id();

  -- 2. Son propriétaire, via business_members puis businesses.owner_id
  IF v_biz_id IS NOT NULL THEN
    SELECT user_id INTO v_owner_id
    FROM business_members
    WHERE business_id = v_biz_id AND role = 'owner'
    LIMIT 1;

    IF v_owner_id IS NULL THEN
      SELECT owner_id INTO v_owner_id FROM businesses WHERE id = v_biz_id;
    END IF;
  END IF;

  -- 3. Pas d'établissement (compte tout juste créé) : son propre abonnement
  IF v_owner_id IS NULL THEN
    v_owner_id := auth.uid();
  END IF;

  RETURN QUERY SELECT * FROM subscriptions WHERE owner_id = v_owner_id LIMIT 1;
END;
$$;

GRANT EXECUTE ON FUNCTION public.request_business_id()  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_user_business_id() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_user_role()        TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_subscription()  TO authenticated, service_role;
