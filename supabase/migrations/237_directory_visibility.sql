-- ============================================================================
-- Migration 237 : boutiques récentes et favorites encore visibles ?
--
-- Les visites récentes et les favoris de l'app sont gardés sur le téléphone
-- (LocalStore) : une boutique retirée de l'annuaire y restait affichée.
-- directory_visibility(ids) dit, pour chaque id, s'il est encore dans l'annuaire —
-- MÊMES conditions que list_directory_businesses (214), à changer ensemble :
--   directory_listed, pas suspendue (directory_suspensions), organisation non
--   bloquée (organization_blocks), au moins un produit ou une prestation actif.
-- Un id absent du résultat = établissement supprimé : l'app l'oublie.
-- L'app masque les autres (sans les oublier : la boutique peut revenir).
--
-- Ne renvoie rien de plus que l'annuaire public (pas de nom, pas de motif).
-- À appliquer APRÈS la 236. Rejouable.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.directory_visibility(p_ids UUID[])
RETURNS TABLE (
  id           UUID,
  listed       BOOLEAN,   -- dans l'annuaire (hors offre)
  has_products BOOLEAN,
  has_services BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    b.id,
    b.directory_listed
      AND NOT EXISTS (SELECT 1 FROM directory_suspensions ds WHERE ds.business_id = b.id)
      AND NOT EXISTS (SELECT 1 FROM organization_blocks ob WHERE ob.organization_id = b.organization_id),
    EXISTS (SELECT 1 FROM products p WHERE p.business_id = b.id AND p.is_active),
    EXISTS (SELECT 1 FROM service_catalog s WHERE s.business_id = b.id AND s.is_active)
  FROM businesses b
  -- 200 au plus : l'app en garde 20 récents + 100 favoris
  WHERE b.id = ANY (p_ids[1:200]);
$$;

REVOKE ALL ON FUNCTION public.directory_visibility(UUID[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.directory_visibility(UUID[]) TO anon, authenticated, service_role;
