-- ============================================================================
-- Migration 259 : établissement actif PAR SESSION (appareil), plus par compte
--
-- Symptôme : un compte membre de plusieurs boutiques (propriétaire de A, gérant
-- de B…) ouvert sur deux postes — web sur A, caisse ou autre navigateur sur B —
-- se « volait » la boutique active. Chaque poste réalignait users.business_id /
-- users.role (switch_business) au chargement et au retour sur la fenêtre :
--   - le Realtime (sans en-tête HTTP, il suit le profil) de l'autre poste
--     n'envoyait plus rien de sa boutique ;
--   - les ~60 policies qui lisent encore users.role / users.business_id
--     (RH, compta, équipe, caisse, demandes d'abonnement…) jugeaient l'autre
--     poste avec le rôle de la boutique basculée : refus à tort, ou rôle trop
--     large (propriétaire de A → droits de propriétaire sur les RH de B).
--
-- Correctif :
--   1. session_businesses : boutique choisie par session Supabase (claim JWT
--      session_id, identique sur un appareil pendant toute la connexion, y
--      compris après rafraîchissement du jeton, et présent dans les claims que
--      le Realtime applique à la RLS).
--   2. get_user_business_id() / get_user_role() : en-tête x-business-id (189)
--      si membre, sinon boutique de la session si membre, sinon profil.
--   3. set_active_business(p_business_id) : choisit la boutique de CETTE
--      session sans toucher au profil des autres (le profil n'est réécrit que
--      s'il ne désigne aucune boutique du compte : défaut des nouvelles
--      connexions et des anciens clients).
--   4. switch_business (anciens clients) : réécrit le profil comme avant ET la
--      session de l'appelant.
--   5. Policies : users.role → get_user_role(), users.business_id →
--      get_user_business_id() partout où elles lisent le profil de l'appelant.
--      Sans en-tête ni session choisie, même résultat qu'avant (profil).
--   6. set_member_role / remove_business_member / admin_reset_user_password :
--      le droit de l'appelant vient de sa membership dans la boutique visée,
--      plus de son profil.
-- ============================================================================

-- ── 1. Boutique choisie par session ──────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.session_businesses (
  session_id  uuid PRIMARY KEY,
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS session_businesses_user_idx ON public.session_businesses (user_id);

-- Aucune policy : lu et écrit uniquement par les fonctions ci-dessous
ALTER TABLE public.session_businesses ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.session_businesses FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.session_businesses TO service_role;

-- Session de la requête (claim session_id du JWT ; null si absent ou mal formé)
CREATE OR REPLACE FUNCTION public.request_session_id()
RETURNS uuid
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
           WHEN s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           THEN s::uuid
         END
  FROM (
    SELECT nullif(current_setting('request.jwt.claims', true), '')::json ->> 'session_id' AS s
  ) c;
$$;

CREATE OR REPLACE FUNCTION public.session_business_id()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT sb.business_id
    FROM session_businesses sb
   WHERE sb.session_id = public.request_session_id()
     AND sb.user_id = auth.uid();
$$;

GRANT EXECUTE ON FUNCTION public.request_session_id()  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.session_business_id() TO authenticated, service_role;

-- ── 2. Établissement et rôle actifs : en-tête, puis session, puis profil ────
-- COALESCE s'arrête au premier non-null : une requête avec un en-tête valide
-- ne lit pas session_businesses.
CREATE OR REPLACE FUNCTION public.get_user_business_id()
RETURNS uuid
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
    (SELECT bm.business_id
       FROM business_members bm
      WHERE bm.user_id = auth.uid()
        AND bm.business_id = public.session_business_id()),
    (SELECT u.business_id FROM users u WHERE u.id = auth.uid())
  );
$$;

CREATE OR REPLACE FUNCTION public.get_user_role()
RETURNS text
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
    (SELECT bm.role
       FROM business_members bm
      WHERE bm.user_id = auth.uid()
        AND bm.business_id = public.session_business_id()),
    (SELECT u.role FROM users u WHERE u.id = auth.uid())
  );
$$;

GRANT EXECUTE ON FUNCTION public.get_user_business_id() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_user_role()        TO authenticated, service_role;

-- ── 3. Choisir la boutique de CETTE session ─────────────────────────────────
CREATE OR REPLACE FUNCTION public._remember_session_business(p_user_id uuid, p_business_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_session uuid := public.request_session_id();
BEGIN
  IF v_session IS NULL OR p_user_id IS NULL THEN
    RETURN false;
  END IF;

  INSERT INTO session_businesses (session_id, user_id, business_id)
  VALUES (v_session, p_user_id, p_business_id)
  ON CONFLICT (session_id) DO UPDATE
     SET business_id = EXCLUDED.business_id,
         updated_at  = now()
   WHERE session_businesses.user_id = p_user_id
     AND session_businesses.business_id IS DISTINCT FROM EXCLUDED.business_id;

  -- Ménage : sessions terminées de ce compte (déconnexion, jeton révoqué)
  BEGIN
    DELETE FROM session_businesses sb
     WHERE sb.user_id = p_user_id
       AND sb.session_id <> v_session
       AND NOT EXISTS (SELECT 1 FROM auth.sessions s WHERE s.id = sb.session_id);
  EXCEPTION WHEN insufficient_privilege OR undefined_table THEN
    NULL;  -- ménage facultatif : ne bloque jamais la bascule
  END;

  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public._remember_session_business(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._remember_session_business(uuid, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.set_active_business(p_business_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_role text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Session expirée' USING ERRCODE = '42501', HINT = 'not_authenticated';
  END IF;

  SELECT role INTO v_role
    FROM business_members
   WHERE user_id = v_uid AND business_id = p_business_id;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Vous n''êtes pas membre de cet établissement' USING HINT = 'not_member';
  END IF;

  IF NOT public._remember_session_business(v_uid, p_business_id) THEN
    -- Jeton sans session (cas anormal) : comportement historique
    UPDATE users SET business_id = p_business_id, role = v_role WHERE id = v_uid;
    RETURN;
  END IF;

  -- Profil qui ne désigne aucune boutique du compte (nouveau compte, membre
  -- retiré) : il sert de défaut aux nouvelles connexions et aux anciens clients
  UPDATE users u
     SET business_id = p_business_id, role = v_role
   WHERE u.id = v_uid
     AND (u.business_id IS NULL
          OR NOT EXISTS (SELECT 1 FROM business_members bm
                          WHERE bm.user_id = v_uid AND bm.business_id = u.business_id));
END;
$$;

REVOKE ALL ON FUNCTION public.set_active_business(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_active_business(uuid) TO authenticated, service_role;

-- ── 4. switch_business (anciens clients) : profil comme avant + session ──────
CREATE OR REPLACE FUNCTION public.switch_business(p_business_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text;
BEGIN
  SELECT role INTO v_role
  FROM   business_members
  WHERE  user_id = auth.uid() AND business_id = p_business_id;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Vous n''êtes pas membre de cet établissement';
  END IF;

  UPDATE users
  SET business_id = p_business_id,
      role        = v_role
  WHERE id = auth.uid();

  PERFORM public._remember_session_business(auth.uid(), p_business_id);
END;
$$;

GRANT EXECUTE ON FUNCTION public.switch_business(uuid) TO authenticated, service_role;

-- ── 5. Policies : rôle / boutique actifs au lieu du profil ───────────────────
-- Réécrit les expressions déparsées (pg_policies) : users.role et
-- users.business_id n'y apparaissent qu'à l'intérieur de sous-requêtes
-- « FROM users WHERE users.id = auth.uid() », c.-à-d. le profil de l'appelant.
-- La table users elle-même n'est pas touchée (users.role y est la colonne de
-- la ligne). Chaque policy réécrite est listée en NOTICE.
DO $$
DECLARE
  p        record;
  v_qual   text;
  v_check  text;
  v_all    text;
  v_count  int := 0;
BEGIN
  FOR p IN
    SELECT schemaname, tablename, policyname, qual, with_check
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename <> 'users'
       AND (coalesce(qual, '') || ' ' || coalesce(with_check, '')) ~ '\musers\.(role|business_id)\M'
  LOOP
    v_all := coalesce(p.qual, '') || ' ' || coalesce(p.with_check, '');
    -- Seulement le profil de l'appelant : sinon on laisse la policy telle quelle
    IF v_all !~ 'users\.id = (\( SELECT )?auth\.uid\(\)' THEN
      RAISE NOTICE 'Non modifiée (pas le profil de l''appelant) : %.%', p.tablename, p.policyname;
      CONTINUE;
    END IF;

    v_qual  := regexp_replace(regexp_replace(p.qual,
                 '\musers\.role\M', 'public.get_user_role()', 'g'),
                 '\musers\.business_id\M', 'public.get_user_business_id()', 'g');
    v_check := regexp_replace(regexp_replace(p.with_check,
                 '\musers\.role\M', 'public.get_user_role()', 'g'),
                 '\musers\.business_id\M', 'public.get_user_business_id()', 'g');

    IF p.qual IS NOT NULL AND v_qual IS DISTINCT FROM p.qual THEN
      EXECUTE format('ALTER POLICY %I ON %I.%I USING (%s)', p.policyname, p.schemaname, p.tablename, v_qual);
    END IF;
    IF p.with_check IS NOT NULL AND v_check IS DISTINCT FROM p.with_check THEN
      EXECUTE format('ALTER POLICY %I ON %I.%I WITH CHECK (%s)', p.policyname, p.schemaname, p.tablename, v_check);
    END IF;

    v_count := v_count + 1;
    RAISE NOTICE 'Réécrite : %.%', p.tablename, p.policyname;
  END LOOP;

  RAISE NOTICE '% policies réécrites', v_count;
END;
$$;

-- Seule policy qui lit le profil sous un alias (u.role) : réécrite à la main
DROP POLICY IF EXISTS "loyalty_config_write" ON public.loyalty_config;
CREATE POLICY "loyalty_config_write" ON public.loyalty_config FOR ALL
  USING (
    EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = loyalty_config.business_id AND b.owner_id = auth.uid())
    OR (
      business_id = public.get_user_business_id()
      AND (
        public.get_user_role() IN ('admin', 'manager', 'owner')
        OR EXISTS (SELECT 1 FROM public.users u WHERE u.id = auth.uid() AND u.is_superadmin = true)
      )
    )
  )
  WITH CHECK (
    EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = loyalty_config.business_id AND b.owner_id = auth.uid())
    OR (
      business_id = public.get_user_business_id()
      AND (
        public.get_user_role() IN ('admin', 'manager', 'owner')
        OR EXISTS (SELECT 1 FROM public.users u WHERE u.id = auth.uid() AND u.is_superadmin = true)
      )
    )
  );

-- ── 6. Droits d'équipe : membership de la boutique visée, pas le profil ──────
CREATE OR REPLACE FUNCTION public.set_member_role(
  p_business_id UUID,
  p_user_id     UUID,
  p_role        TEXT
)
RETURNS void SECURITY DEFINER LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  -- Seuls owner/admin de CETTE boutique peuvent modifier les rôles
  IF public._member_role(p_business_id) IS DISTINCT FROM 'owner'
     AND public._member_role(p_business_id) IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Permission refusée';
  END IF;

  -- Ne pas modifier le propriétaire
  IF EXISTS (
    SELECT 1 FROM business_members
    WHERE business_id = p_business_id AND user_id = p_user_id AND role = 'owner'
  ) THEN
    RAISE EXCEPTION 'Le rôle du propriétaire ne peut pas être modifié';
  END IF;

  UPDATE business_members
  SET role = p_role
  WHERE business_id = p_business_id AND user_id = p_user_id;

  -- Sync users.role si ce business est le business actif de l'agent
  UPDATE users
  SET role = p_role
  WHERE id = p_user_id AND business_id = p_business_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.remove_business_member(
  p_business_id UUID,
  p_user_id     UUID
)
RETURNS void SECURITY DEFINER LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public._member_role(p_business_id) IS DISTINCT FROM 'owner'
     AND public._member_role(p_business_id) IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Permission refusée';
  END IF;

  IF EXISTS (
    SELECT 1 FROM business_members
    WHERE business_id = p_business_id AND user_id = p_user_id AND role = 'owner'
  ) THEN
    RAISE EXCEPTION 'Impossible de retirer le propriétaire';
  END IF;

  DELETE FROM business_members
  WHERE business_id = p_business_id AND user_id = p_user_id;

  -- Si c'était le business actif de l'agent, le détacher
  UPDATE users
  SET business_id = NULL, role = 'staff'
  WHERE id = p_user_id AND business_id = p_business_id;

  -- Et des sessions qui l'avaient choisi
  DELETE FROM session_businesses
  WHERE user_id = p_user_id AND business_id = p_business_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_reset_user_password(
  p_user_id      uuid,
  p_new_password text
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_target_business_id uuid;
BEGIN
  -- Rate limit: 5 password resets per 10 min per caller
  IF NOT check_rate_limit('pwd_reset:' || auth.uid()::text, 5, 600) THEN
    RAISE EXCEPTION 'Trop de tentatives — réessayez dans 10 minutes';
  END IF;

  -- Password validation: min 8 chars
  IF length(p_new_password) < 8 THEN
    RAISE EXCEPTION 'Le mot de passe doit contenir au moins 8 caractères';
  END IF;

  -- La cible doit appartenir à une boutique où l'appelant est owner/admin
  -- (avant : rôle du profil + n'importe quelle boutique commune)
  SELECT bm_target.business_id INTO v_target_business_id
  FROM public.business_members bm_target
  WHERE bm_target.user_id = p_user_id
    AND public._member_role(bm_target.business_id) IN ('owner', 'admin')
  LIMIT 1;

  IF v_target_business_id IS NULL THEN
    RAISE EXCEPTION 'Accès refusé';
  END IF;

  -- Prevent resetting a superadmin's password
  IF EXISTS (SELECT 1 FROM public.users WHERE id = p_user_id AND is_superadmin = true) THEN
    RAISE EXCEPTION 'Impossible de réinitialiser le mot de passe d''un super-administrateur';
  END IF;

  -- Perform the reset via Supabase auth admin API (service role only)
  PERFORM extensions.http_post(
    'http://localhost:9999/admin/users/' || p_user_id::text,
    '{"password":"' || replace(p_new_password, '"', '\"') || '"}',
    'application/json'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.set_member_role(uuid, uuid, text)          FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_business_member(uuid, uuid)         FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_reset_user_password(uuid, text)      FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_member_role(uuid, uuid, text)       TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.remove_business_member(uuid, uuid)      TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_reset_user_password(uuid, text)   TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
