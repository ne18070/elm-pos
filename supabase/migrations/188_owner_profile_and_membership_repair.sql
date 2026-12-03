-- ============================================================================
-- Migration 188 : propriétaires sans profil ou rétrogradés en « staff »
--
-- Symptômes (web : « Accès expiré » / « Vous n'avez pas les droits nécessaires »,
-- app : la boutique n'apparaît pas dans l'espace partenaire) :
--
-- 1. Profil public.users absent. handle_new_user avale ses erreurs (EXCEPTION
--    WHEN OTHERS → RETURN NEW) : le compte auth existe, pas la ligne users.
--    create_business_v2 faisait alors un UPDATE sur 0 ligne — établissement et
--    membership créés, mais users.business_id / role jamais posés : la RLS basée
--    sur get_user_business_id() refuse tout (création de produits…).
--    → create_business_v2 crée le profil s'il manque (INSERT … ON CONFLICT).
--
-- 2. Propriétaire passé « staff » dans business_members. assign_user_to_business
--    (ajout d'un membre d'équipe par email) faisait ON CONFLICT DO UPDATE SET role :
--    saisir l'email du propriétaire rétrogradait sa membership, alors que
--    users.role restait 'owner'. L'app ne liste que les établissements gérables
--    (owner/admin/manager) : la boutique disparaissait.
--    → assign_user_to_business refuse de toucher au propriétaire.
--
-- 3. Réparation des comptes déjà touchés.
-- ============================================================================

-- ── 1. create_business_v2 : profil créé s'il manque (corps identique à 187) ──
CREATE OR REPLACE FUNCTION public.create_business_v2(p_name TEXT, p_sector TEXT)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_biz_id  UUID;
  v_org_id  UUID;
  v_type    TEXT;
  v_features TEXT[];
BEGIN
  -- Mapping secteur → type Supabase + features sidebar
  CASE p_sector
    WHEN 'restaurant' THEN
      v_type     := 'restaurant';
      v_features := ARRAY['restaurant', 'retail', 'stock', 'expenses'];
    WHEN 'hotel' THEN
      v_type     := 'hotel';
      v_features := ARRAY['hotel', 'retail', 'expenses'];
    WHEN 'location' THEN
      v_type     := 'service';
      v_features := ARRAY['contrats', 'voitures', 'expenses'];
    WHEN 'services' THEN
      v_type     := 'service';
      v_features := ARRAY['service', 'expenses'];
    WHEN 'juridique' THEN
      v_type     := 'juridique';
      v_features := ARRAY['dossiers', 'honoraires', 'expenses'];
    WHEN 'rh' THEN
      v_type     := 'rh';
      v_features := ARRAY['staff'];
    WHEN 'education' THEN
      v_type     := 'education';
      v_features := ARRAY['eleves', 'classes', 'scolarite', 'notes', 'expenses'];
    ELSE -- boutique / retail / autre
      v_type     := 'retail';
      v_features := ARRAY['retail', 'stock', 'expenses'];
  END CASE;

  -- 1. Organisation : créer si inexistante, sinon réutiliser
  --    (un owner = une org, contrainte UNIQUE owner_id)
  INSERT INTO public.organizations (legal_name, owner_id, currency)
  VALUES (p_name, auth.uid(), 'XOF')
  ON CONFLICT (owner_id) DO UPDATE SET legal_name = EXCLUDED.legal_name
  RETURNING id INTO v_org_id;

  -- 2. Business lié à l'org
  INSERT INTO public.businesses (
    name, type, industry_sector, features, types, currency,
    owner_id, organization_id
  )
  VALUES (p_name, v_type, p_sector, v_features, ARRAY[v_type], 'XOF', auth.uid(), v_org_id)
  RETURNING id INTO v_biz_id;

  -- 3. Profil utilisateur → pointer sur ce business ; créé s'il manque
  --    (handle_new_user peut avoir échoué silencieusement)
  INSERT INTO public.users (id, email, full_name, role, business_id)
  SELECT au.id,
         COALESCE(au.email, ''),
         COALESCE(NULLIF(au.raw_user_meta_data->>'full_name', ''), split_part(COALESCE(au.email, ''), '@', 1)),
         'owner',
         v_biz_id
  FROM auth.users au
  WHERE au.id = auth.uid()
  ON CONFLICT (id) DO UPDATE SET business_id = v_biz_id, role = 'owner';

  -- 4. Membership requis pour get_my_businesses() et les RLS business_members
  --    (le trigger trg_sync_business_members l'a déjà posée ; on garantit 'owner')
  INSERT INTO public.business_members (business_id, user_id, role)
  VALUES (v_biz_id, auth.uid(), 'owner')
  ON CONFLICT (business_id, user_id) DO UPDATE SET role = 'owner';

  RETURN v_biz_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_business_v2(TEXT, TEXT) TO authenticated, service_role;

-- ── 2. assign_user_to_business : le propriétaire n'est jamais rétrogradé ─────
CREATE OR REPLACE FUNCTION public.assign_user_to_business(
  p_email       TEXT,
  p_full_name   TEXT,
  p_role        TEXT,
  p_business_id UUID
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID;
BEGIN
  -- Vérifier que l'appelant est admin/owner du business cible
  -- (via business_members OU via users.business_id pour rétro-compatibilité)
  IF NOT EXISTS (
    SELECT 1 FROM public.business_members
    WHERE user_id = auth.uid()
      AND business_id = p_business_id
      AND role IN ('admin', 'owner')
  ) AND NOT EXISTS (
    SELECT 1 FROM public.users
    WHERE id = auth.uid()
      AND business_id = p_business_id
      AND role IN ('admin', 'owner')
  ) THEN
    RAISE EXCEPTION 'Permission refusée pour ce business';
  END IF;

  -- Récupérer l'UUID depuis auth.users
  SELECT id INTO v_user_id
  FROM auth.users
  WHERE email = p_email
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Utilisateur introuvable dans auth.users';
  END IF;

  -- Le propriétaire est déjà membre, avec tous les droits : ne rien changer
  IF EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id AND owner_id = v_user_id)
     OR EXISTS (
       SELECT 1 FROM public.business_members
       WHERE business_id = p_business_id AND user_id = v_user_id AND role = 'owner'
     ) THEN
    RAISE EXCEPTION 'Cet email est celui du propriétaire de l''établissement';
  END IF;

  -- Insérer le profil si nouveau, sinon laisser business_id/role existants intacts
  -- (un user existant garde son business actif et son rôle principal)
  INSERT INTO public.users (id, email, full_name, role, business_id)
  VALUES (v_user_id, p_email, NULLIF(p_full_name, ''), p_role, p_business_id)
  ON CONFLICT (id) DO UPDATE SET
    full_name   = COALESCE(NULLIF(p_full_name, ''), public.users.full_name),
    role        = COALESCE(public.users.role, p_role),
    business_id = COALESCE(public.users.business_id, p_business_id);

  -- Ajouter dans business_members avec le rôle spécifique à ce business
  INSERT INTO public.business_members (business_id, user_id, role)
  VALUES (p_business_id, v_user_id, p_role)
  ON CONFLICT (business_id, user_id)
    DO UPDATE SET role = p_role;
END;
$$;

GRANT EXECUTE ON FUNCTION public.assign_user_to_business(TEXT, TEXT, TEXT, UUID) TO authenticated, service_role;

-- ── 3. Réparation des comptes déjà touchés ───────────────────────────────────

-- 3a. Propriétaire rétrogradé : sa membership redevient 'owner'
UPDATE public.business_members bm
SET role = 'owner'
FROM public.businesses b
WHERE b.id = bm.business_id
  AND b.owner_id = bm.user_id
  AND bm.role <> 'owner';

-- 3b. Propriétaire sans profil : profil créé sur son (premier) établissement
INSERT INTO public.users (id, email, full_name, role, business_id)
SELECT DISTINCT ON (au.id)
       au.id,
       COALESCE(au.email, ''),
       COALESCE(NULLIF(au.raw_user_meta_data->>'full_name', ''), split_part(COALESCE(au.email, ''), '@', 1)),
       'owner',
       b.id
FROM auth.users au
JOIN public.businesses b ON b.owner_id = au.id
WHERE NOT EXISTS (SELECT 1 FROM public.users u WHERE u.id = au.id)
ORDER BY au.id, b.created_at
ON CONFLICT (id) DO NOTHING;

-- 3c. Profil sans établissement actif alors que le compte en possède un
UPDATE public.users u
SET business_id = b.id, role = 'owner'
FROM (
  SELECT DISTINCT ON (owner_id) owner_id, id
  FROM public.businesses
  WHERE owner_id IS NOT NULL
  ORDER BY owner_id, created_at
) b
WHERE b.owner_id = u.id
  AND u.business_id IS NULL;
