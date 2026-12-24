-- ============================================================================
-- Migration 271 : contrats lus et signés uniquement par leur lien
--
--   * Table contracts : plus aucune lecture ni écriture directe par un visiteur. La page
--     /c/<jeton> passe par la route serveur /api/public/contracts/<jeton>, qui vérifie le
--     jeton (une règle RLS ne voit pas quel lien le visiteur possède).
--   * Fichiers (bucket contracts : signatures, PDF, pièces du client, photos des
--     véhicules) : seule l'équipe de la boutique peut lister, ajouter, remplacer ou
--     supprimer les siens. Les fichiers restent ouverts par leur adresse complète
--     (bucket public, noms impossibles à deviner), comme les photos des véhicules.
--   * Suppression : aucune règle ne l'autorisait, « Supprimer le document » laissait
--     donc le fichier en ligne.
--
-- À livrer avec le site (page /c/[token]). Rejouable.
-- ============================================================================

-- ─── 1. Table contracts ───────────────────────────────────────────────────────

DROP POLICY IF EXISTS "public_read_contract_by_token" ON public.contracts;
DROP POLICY IF EXISTS "contracts_public_read"         ON public.contracts;
DROP POLICY IF EXISTS "public_sign_contract"          ON public.contracts;

-- ─── 2. Fichiers ──────────────────────────────────────────────────────────────

-- La boutique du fichier d'après son chemin, et l'appelant en fait partie (même règle que
-- la policy business_access_contracts) :
--   vehicles/<boutique>/…   documents/<contrat>/…   lessor-signatures/<contrat>.png
--   pdfs/<jeton>.pdf        signatures/<jeton>[-<date>].png
CREATE OR REPLACE FUNCTION public._can_access_contract_file(p_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH f AS (
    SELECT split_part(p_name, '/', 1) AS folder, split_part(p_name, '/', 2) AS ref
  ), shop AS (
    SELECT b.id
    FROM f JOIN public.businesses b ON b.id::text = f.ref
    WHERE f.folder = 'vehicles'
    UNION ALL
    SELECT c.business_id
    FROM f JOIN public.contracts c ON c.id::text = split_part(f.ref, '.', 1)
    WHERE f.folder IN ('documents', 'lessor-signatures')
    UNION ALL
    SELECT c.business_id
    FROM f JOIN public.contracts c ON c.token = split_part(split_part(f.ref, '.', 1), '-', 1)
    WHERE f.folder IN ('pdfs', 'signatures')
  )
  SELECT EXISTS (
    SELECT 1 FROM shop s
    WHERE EXISTS (SELECT 1 FROM public.businesses b
                  WHERE b.id = s.id AND b.owner_id = auth.uid())
       OR EXISTS (SELECT 1 FROM public.business_members m
                  WHERE m.business_id = s.id AND m.user_id = auth.uid())
  );
$$;

REVOKE ALL     ON FUNCTION public._can_access_contract_file(text) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public._can_access_contract_file(text) TO authenticated, service_role;

DROP POLICY IF EXISTS "Allow public reads"             ON storage.objects;  -- bucket contracts seulement
DROP POLICY IF EXISTS "contracts_storage_public_read"  ON storage.objects;
DROP POLICY IF EXISTS "contracts_storage_anon_sign"    ON storage.objects;
DROP POLICY IF EXISTS "contracts_storage_anon_update"  ON storage.objects;
DROP POLICY IF EXISTS "contracts_storage_auth_insert"  ON storage.objects;
DROP POLICY IF EXISTS "contracts_storage_auth_update"  ON storage.objects;
DROP POLICY IF EXISTS "contracts_storage_team"         ON storage.objects;

CREATE POLICY "contracts_storage_team" ON storage.objects
  FOR ALL TO authenticated
  USING      (bucket_id = 'contracts' AND public._can_access_contract_file(name))
  WITH CHECK (bucket_id = 'contracts' AND public._can_access_contract_file(name));

NOTIFY pgrst, 'reload schema';
