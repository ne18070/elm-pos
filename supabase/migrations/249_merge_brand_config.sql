-- businesses.brand_config : enregistrer seulement les options modifiées.
--
-- Les écrans réécrivaient brand_config ENTIER à partir de la copie gardée dans le
-- navigateur depuis la connexion ({ ...business.brand_config, option: valeur }) :
-- une option changée entre-temps sur un autre poste (délai des travaux en retard
-- dans Prestations, échéances dans Paramètres…) était remise à son ancienne valeur.
--
-- merge_brand_config(établissement, options) : brand_config = brand_config || options,
-- dans la base. Seules les clés envoyées changent ; une clé à null est gardée à null
-- (comme avant, ex. echeance_rules désactivées). Renvoie le brand_config complet,
-- à jour, pour le store du navigateur.
--
-- SECURITY INVOKER : la politique RLS d'UPDATE de businesses s'applique, comme pour
-- updateBusiness qu'elle remplace pour cette colonne.

CREATE OR REPLACE FUNCTION public.merge_brand_config(
  p_business_id uuid,
  p_patch       jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_config jsonb;
BEGIN
  IF p_patch IS NULL OR jsonb_typeof(p_patch) <> 'object' THEN
    RAISE EXCEPTION 'Options invalides.';
  END IF;

  UPDATE businesses
     SET brand_config = coalesce(brand_config, '{}'::jsonb) || p_patch
   WHERE id = p_business_id
  RETURNING brand_config INTO v_config;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Aucune ligne mise à jour — vérifiez vos droits sur cet établissement';
  END IF;

  RETURN v_config;
END;
$$;

REVOKE ALL ON FUNCTION public.merge_brand_config(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.merge_brand_config(uuid, jsonb) TO authenticated, service_role;
