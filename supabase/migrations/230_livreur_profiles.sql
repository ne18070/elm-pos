-- ============================================================================
-- Migration 230 : profil livreur ELM (un livreur, plusieurs boutiques) — étape A
--
-- Un livreur a UN profil ELM (livreur_profiles), lié à son compte, avec un code
-- ELM à 6 caractères (« LV-7K3Q9P ») qu'il peut donner à une boutique ou, plus tard,
-- à un client (étape C : livreur choisi par le client).
--
-- Les lignes `livreurs` restent PAR BOUTIQUE : ce sont les liens boutique ↔ livreur.
-- Tout ce qui dépend de la boutique y reste (nom donné par la boutique, actif,
-- keeps_delivery_fee 229, argent des livreurs 219 : une dette envers la boutique A
-- ne se compense jamais avec la boutique B). livreurs.profile_id pointe vers le
-- profil, tenu par trigger, seulement si le compte est VRAIMENT livreur de cette
-- boutique (business_members, rôle livreur) : une boutique qui écrirait n'importe
-- quel user_id sur une fiche ne doit ni créer de profil ni lire celui d'un autre.
--
-- Confidentialité : une boutique ne voit que les profils de ses livreurs membres,
-- un livreur ne voit que le sien. Aucune écriture directe : RPC seulement.
--
-- À appliquer APRÈS la 229. Rejouable. Rien ne change pour les anciennes versions.
-- ============================================================================

-- ── 1. Table ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.livreur_profiles (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     UUID NOT NULL UNIQUE REFERENCES public.users(id) ON DELETE CASCADE,
  code        TEXT NOT NULL UNIQUE CHECK (code ~ '^LV-[A-HJ-NP-Z2-9]{6}$'),
  name        TEXT NOT NULL,
  phone       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.livreur_profiles ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.livreurs
  ADD COLUMN IF NOT EXISTS profile_id UUID REFERENCES public.livreur_profiles(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_livreurs_profile
  ON public.livreurs (profile_id) WHERE profile_id IS NOT NULL;

-- Vrai si ce compte est livreur (membre au rôle livreur) de cette boutique
CREATE OR REPLACE FUNCTION public._is_livreur_member(p_business_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_user_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM business_members
     WHERE business_id = p_business_id AND user_id = p_user_id AND role = 'livreur'
  );
$$;
REVOKE ALL ON FUNCTION public._is_livreur_member(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Lecture : le livreur lui-même, ou un membre d'une boutique dont il est livreur
-- membre (la fiche seule ne suffit pas : son user_id est écrit par la boutique).
-- SECURITY DEFINER : bm_select ne montre les autres membres que de la boutique active.
CREATE OR REPLACE FUNCTION public._can_read_livreur_profile(p_profile_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM livreurs l
      JOIN business_members lm
        ON lm.business_id = l.business_id AND lm.user_id = l.user_id AND lm.role = 'livreur'
      JOIN business_members me
        ON me.business_id = l.business_id AND me.user_id = auth.uid() AND me.role <> 'livreur'
     WHERE l.profile_id = p_profile_id
  );
$$;
REVOKE ALL ON FUNCTION public._can_read_livreur_profile(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._can_read_livreur_profile(uuid) TO authenticated, service_role;

DROP POLICY IF EXISTS livreur_profiles_select ON public.livreur_profiles;
CREATE POLICY livreur_profiles_select ON public.livreur_profiles
  FOR SELECT USING (user_id = auth.uid() OR public._can_read_livreur_profile(id));

GRANT SELECT ON TABLE public.livreur_profiles TO authenticated;
GRANT ALL ON TABLE public.livreur_profiles TO service_role;

-- ── 2. Code ELM ─────────────────────────────────────────────────────────────
-- 32 signes sans ambiguïté (pas de I, O, 0, 1) : ~1 milliard de codes.
CREATE OR REPLACE FUNCTION public._new_livreur_code()
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  v_alphabet CONSTANT TEXT := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_code TEXT;
BEGIN
  LOOP
    v_code := 'LV-';
    FOR i IN 1..6 LOOP
      v_code := v_code || substr(v_alphabet, 1 + floor(random() * length(v_alphabet))::int, 1);
    END LOOP;
    EXIT WHEN NOT EXISTS (SELECT 1 FROM livreur_profiles WHERE code = v_code);
  END LOOP;
  RETURN v_code;
END;
$$;
REVOKE ALL ON FUNCTION public._new_livreur_code() FROM PUBLIC, anon, authenticated;

-- Profil du compte, créé au besoin. Le téléphone de la fiche ne complète le profil
-- qu'à sa création : ensuite, c'est le livreur qui le tient (update_my_livreur_profile).
CREATE OR REPLACE FUNCTION public._ensure_livreur_profile(p_user_id UUID, p_name TEXT, p_phone TEXT)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id UUID;
BEGIN
  IF p_user_id IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT id INTO v_id FROM livreur_profiles WHERE user_id = p_user_id;
  IF v_id IS NOT NULL THEN
    RETURN v_id;
  END IF;
  INSERT INTO livreur_profiles (user_id, code, name, phone)
  VALUES (p_user_id, _new_livreur_code(),
          COALESCE(NULLIF(btrim(p_name), ''), 'Livreur'),
          NULLIF(btrim(p_phone), ''))
  ON CONFLICT (user_id) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN
    SELECT id INTO v_id FROM livreur_profiles WHERE user_id = p_user_id;
  END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public._ensure_livreur_profile(uuid, text, text) FROM PUBLIC, anon, authenticated;

-- ── 3. livreurs.profile_id suit livreurs.user_id ────────────────────────────
-- - user_id posé ou changé : profil du compte s'il est livreur membre, sinon NULL ;
-- - profile_id mis à NULL seul (suppression du profil, ON DELETE SET NULL) : accepté,
--   sans recréer de profil (le compte est peut-être en cours de suppression) ;
-- - profile_id changé à la main : ramené au profil existant du compte (jamais un autre).
CREATE OR REPLACE FUNCTION public._livreurs_sync_profile()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.user_id IS NOT DISTINCT FROM OLD.user_id THEN
    IF NEW.profile_id IS NOT DISTINCT FROM OLD.profile_id OR NEW.profile_id IS NULL THEN
      RETURN NEW;
    END IF;
    NEW.profile_id := CASE
      WHEN public._is_livreur_member(NEW.business_id, NEW.user_id)
        THEN (SELECT id FROM livreur_profiles WHERE user_id = NEW.user_id)
      END;
    RETURN NEW;
  END IF;

  IF public._is_livreur_member(NEW.business_id, NEW.user_id) THEN
    NEW.profile_id := public._ensure_livreur_profile(NEW.user_id, NEW.name, NEW.phone);
  ELSE
    NEW.profile_id := NULL;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._livreurs_sync_profile() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreurs_sync_profile ON public.livreurs;
CREATE TRIGGER trg_livreurs_sync_profile
  BEFORE INSERT OR UPDATE OF user_id, profile_id ON public.livreurs
  FOR EACH ROW EXECUTE FUNCTION public._livreurs_sync_profile();

-- Le rôle livreur arrive APRÈS la fiche (fiche créée à la main puis compte invité,
-- ou rôle rendu) : on relie les fiches du compte dans cette boutique.
CREATE OR REPLACE FUNCTION public._business_members_livreur_profile()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_fiche livreurs;
BEGIN
  IF NEW.role <> 'livreur' THEN
    RETURN NEW;
  END IF;
  SELECT * INTO v_fiche FROM livreurs
   WHERE business_id = NEW.business_id AND user_id = NEW.user_id AND profile_id IS NULL
   LIMIT 1;
  IF v_fiche.id IS NOT NULL THEN
    UPDATE livreurs
       SET profile_id = public._ensure_livreur_profile(NEW.user_id, v_fiche.name, v_fiche.phone)
     WHERE id = v_fiche.id;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._business_members_livreur_profile() FROM PUBLIC, anon, authenticated;

-- Nom en « z » : passe après trg_business_members_livreur (204), qui crée la fiche
DROP TRIGGER IF EXISTS trg_business_members_zlivreur_profile ON public.business_members;
CREATE TRIGGER trg_business_members_zlivreur_profile
  AFTER INSERT OR UPDATE OF role ON public.business_members
  FOR EACH ROW EXECUTE FUNCTION public._business_members_livreur_profile();

-- ── 4. Reprise des livreurs existants ──────────────────────────────────────
-- Un profil par compte livreur membre ; nom / téléphone de sa fiche la plus récente
-- avec un téléphone.
DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT DISTINCT ON (l.user_id) l.user_id, l.name, l.phone
      FROM public.livreurs l
     WHERE public._is_livreur_member(l.business_id, l.user_id)
     ORDER BY l.user_id, (NULLIF(btrim(l.phone), '') IS NOT NULL) DESC, l.created_at DESC
  LOOP
    PERFORM public._ensure_livreur_profile(r.user_id, r.name, r.phone);
  END LOOP;
END;
$$;

UPDATE public.livreurs l
   SET profile_id = p.id
  FROM public.livreur_profiles p
 WHERE p.user_id = l.user_id
   AND public._is_livreur_member(l.business_id, l.user_id)
   AND l.profile_id IS DISTINCT FROM p.id;

-- ── 5. RPC du livreur ───────────────────────────────────────────────────────
-- Mon profil : code, nom, téléphone et les boutiques où je suis livreur actif.
-- NULL si le compte n'a pas de profil (livreur nulle part).
CREATE OR REPLACE FUNCTION public.my_livreur_profile()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_profile livreur_profiles;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM livreur_profiles WHERE user_id = v_uid;
  IF v_profile.id IS NULL THEN
    RETURN NULL;
  END IF;

  RETURN jsonb_build_object(
    'id', v_profile.id,
    'code', v_profile.code,
    'name', v_profile.name,
    'phone', v_profile.phone,
    'businesses', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name) ORDER BY b.name)
        FROM livreurs l
        JOIN businesses b ON b.id = l.business_id
       WHERE l.profile_id = v_profile.id AND l.is_active
         AND public._is_livreur_member(l.business_id, v_uid)
    ), '[]'::jsonb)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.my_livreur_profile() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_livreur_profile() TO authenticated, service_role;

-- Le livreur corrige son nom / téléphone ELM. Les fiches des boutiques gardent
-- les leurs (chaque boutique nomme ses livreurs comme elle veut).
CREATE OR REPLACE FUNCTION public.update_my_livreur_profile(p_name TEXT, p_phone TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name TEXT := NULLIF(btrim(p_name), '');
  v_phone TEXT := NULLIF(btrim(p_phone), '');
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF v_name IS NULL OR length(v_name) > 80 THEN
    RAISE EXCEPTION 'NOM_INVALIDE' USING ERRCODE = '22023';
  END IF;
  IF v_phone IS NOT NULL AND length(regexp_replace(v_phone, '\D', '', 'g')) < 7 THEN
    RAISE EXCEPTION 'NUMERO_INVALIDE' USING ERRCODE = '22023';
  END IF;
  UPDATE livreur_profiles
     SET name = v_name, phone = v_phone, updated_at = NOW()
   WHERE user_id = auth.uid();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PAS_DE_PROFIL_LIVREUR' USING ERRCODE = 'P0002';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.update_my_livreur_profile(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_my_livreur_profile(text, text) TO authenticated, service_role;
