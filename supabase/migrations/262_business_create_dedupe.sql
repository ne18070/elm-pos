-- ============================================================================
-- Migration 262 : jamais deux établissements pour une seule inscription
--
-- Dans l'appli, deux écrans créaient l'établissement en même temps juste après
-- l'inscription : l'écran d'inscription, et l'espace partenaire qui s'affiche dès que
-- la session existe, ne trouve encore aucun établissement et lance sa création
-- automatique. Résultat : deux établissements du même nom (slugs « x » et « x-2 »).
-- La version 1.3.0 installée appelle create_business_v2 sans identifiant de requête
-- (migration 256 absente de cette version) : seul le serveur peut la protéger.
--
-- create_business_v2 renvoie désormais l'établissement que CE compte possède déjà sous
-- le même nom (casse et espaces ignorés) s'il a été créé il y a moins de 5 minutes,
-- au lieu d'en créer un second. Les deux appels simultanés sont mis en file par un
-- verrou par compte. create_business_with_trial (256) en profite, puisqu'elle l'appelle.
-- Corps identique à 188 pour le reste. Rejouable.
-- ============================================================================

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
  -- Deux créations simultanées du même compte : la seconde attend la première, puis
  -- la voit (nouvelle lecture après le verrou, en READ COMMITTED)
  IF auth.uid() IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('business_create_owner:' || auth.uid()::text, 0));

    SELECT b.id INTO v_biz_id
      FROM public.businesses b
     WHERE b.owner_id = auth.uid()
       AND lower(btrim(b.name)) = lower(btrim(COALESCE(p_name, '')))
       AND b.created_at > now() - interval '5 minutes'
     ORDER BY b.created_at
     LIMIT 1;
    IF FOUND THEN
      RETURN v_biz_id;
    END IF;
  END IF;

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

REVOKE ALL ON FUNCTION public.create_business_v2(TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_business_v2(TEXT, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
