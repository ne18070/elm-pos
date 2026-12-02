-- ============================================================================
-- Migration 187 : inscription d'un établissement de services (atelier, garage,
-- salon, réparation…) depuis l'app ELM Boutique
--
-- L'inscription « Créer ma boutique » de l'espace partenaire propose désormais
-- « Boutique » ou « Services ». create_business_v2 (169) n'avait pas de secteur
-- services : tout tombait dans le ELSE (type 'retail', caisse + stock), sans le
-- module Prestations / Ateliers — donc sans onglet Atelier, catalogue de
-- prestations ni rendez-vous dans l'app.
--
-- Secteur 'services' → type 'service', modules ['service', 'expenses'] : même
-- configuration qu'un atelier sur le web (getBusinessKind → 'service', page
-- d'accueil /services, annuaire « Services »). La location garde son secteur
-- 'location' (contrats + flotte).
--
-- Corps identique à 169, plus la branche 'services'.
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

  -- 3. Profil utilisateur → pointer sur ce business
  UPDATE public.users
  SET business_id = v_biz_id, role = 'owner'
  WHERE id = auth.uid();

  -- 4. Membership requis pour get_my_businesses() et les RLS business_members
  INSERT INTO public.business_members (business_id, user_id, role)
  VALUES (v_biz_id, auth.uid(), 'owner')
  ON CONFLICT (business_id, user_id) DO NOTHING;

  RETURN v_biz_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_business_v2(TEXT, TEXT) TO authenticated, service_role;
