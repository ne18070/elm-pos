-- ============================================================================
-- Migration 258 : rôle de la boutique affichée pour modifier sa fiche et lire
-- son journal (l'app partenaire ne bascule plus le profil)
--
-- Symptôme : ouvrir la boutique B dans l'app partenaire appelait switch_business,
-- qui réécrit users.business_id ET users.role pour tout le compte. Le web et la
-- caisse de ce compte, restés sur A, perdaient alors leur Realtime (sans en-tête,
-- il suit le profil) et les contrôles qui lisent encore le rôle du profil.
--
-- Depuis 189, chaque client envoie x-business-id et get_user_business_id() /
-- get_user_role() suivent la boutique affichée quand l'appelant en est membre.
-- Deux policies lisaient encore le profil directement :
--   - businesses.business_update (151) : rôle de users.role — un compte staff de
--     A et gérant de B ne pouvait pas modifier la fiche de B sans bascule ;
--   - activity_logs_select (001) : users.business_id + users.role.
-- Elles passent par les deux fonctions : même résultat qu'avant sans en-tête
-- (elles retombent sur le profil), le rôle de la membership avec.
-- Le superadmin reste lu sur le profil (attribut du compte, pas de la boutique).
-- ============================================================================

DROP POLICY IF EXISTS "business_update" ON public.businesses;
CREATE POLICY "business_update" ON public.businesses FOR UPDATE
  USING (
    owner_id = auth.uid()
    OR (
      id = public.get_user_business_id()
      AND (
        public.get_user_role() IN ('admin', 'manager', 'owner')
        OR EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND is_superadmin = true)
      )
    )
  )
  WITH CHECK (
    owner_id = auth.uid()
    OR (
      id = public.get_user_business_id()
      AND (
        public.get_user_role() IN ('admin', 'manager', 'owner')
        OR EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND is_superadmin = true)
      )
    )
  );

DROP POLICY IF EXISTS "activity_logs_select" ON public.activity_logs;
CREATE POLICY "activity_logs_select" ON public.activity_logs
  FOR SELECT TO authenticated
  USING (
    business_id = public.get_user_business_id()
    AND public.get_user_role() IN ('owner', 'admin')
  );

NOTIFY pgrst, 'reload schema';
