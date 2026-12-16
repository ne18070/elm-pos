-- ============================================================================
-- Migration 239 : droits « Gestion » de l'app, calculés par le serveur
--
-- L'app décidait du menu Gestion (Tableau de bord, Dépenses) d'après le rôle seul :
-- un droit accordé ou retiré à un membre (member_permission_overrides) n'y comptait
-- pas, et un compte « staff » n'entrait pas du tout dans l'espace partenaire.
-- my_gestion_access() rend, pour CHAQUE établissement du compte, les mêmes droits
-- que vérifient partner_dashboard / list_expenses / record_expense / delete_expense
-- (236) — une seule règle, _member_can + _business_has_feature :
--   dashboard      view_analytics   (manager, admin, owner)
--   view_expenses  view_depenses    (manager, admin, owner ; module expenses ou comptabilite)
--   record_expense manage_expenses  (manager, admin, owner ; module expenses)
--   delete_expense delete_expense   (admin, owner ; module expenses)
-- Un staff qui a reçu l'un de ces droits ouvre dans l'app un espace réduit à
-- « Gestion » (GestionHome). Les livreurs n'y ont jamais accès.
--
-- À appliquer APRÈS la 238. Rejouable.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.my_gestion_access()
RETURNS TABLE (
  business_id    UUID,
  dashboard      BOOLEAN,
  view_expenses  BOOLEAN,
  record_expense BOOLEAN,
  delete_expense BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH mine AS (
    SELECT b.id
      FROM businesses b
     WHERE b.owner_id = auth.uid()
    UNION
    SELECT bm.business_id
      FROM business_members bm
     WHERE bm.user_id = auth.uid() AND bm.role <> 'livreur'
  )
  SELECT
    m.id,
    public._member_can(m.id, 'view_analytics', ARRAY['manager', 'admin', 'owner']),
    public._can_view_expenses(m.id),
    public._business_has_feature(m.id, ARRAY['expenses'])
      AND public._member_can(m.id, 'manage_expenses', ARRAY['manager', 'admin', 'owner']),
    public._business_has_feature(m.id, ARRAY['expenses'])
      AND public._member_can(m.id, 'delete_expense', ARRAY['admin', 'owner'])
  FROM mine m
  WHERE auth.uid() IS NOT NULL;
$$;

REVOKE ALL ON FUNCTION public.my_gestion_access() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_gestion_access() TO authenticated, service_role;
