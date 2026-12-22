-- ============================================================================
-- Migration 256 : un établissement créé depuis l'appli, en une fois et une seule
--
-- L'appli créait la boutique en quatre appels séparés : create_business_v2, puis
-- activate_trial_v2, puis onboarding_done = true. Réseau coupé entre les deux premiers :
-- l'établissement existait SANS essai gratuit (espace bloqué « abonnement expiré »), et
-- « Réessayer » en créait un second du même nom.
--
-- create_business_with_trial fait les trois dans UNE transaction (tout ou rien), et
-- p_request_id (gardé sur le téléphone jusqu'à la réponse) renvoie l'établissement déjà
-- créé quand la réponse s'était perdue, au lieu d'en créer un autre.
-- Sans p_request_id : création sans protection contre le renvoi (comme avant, mais atomique).
--
-- create_business_v2 et activate_trial_v2 restent inchangées (onboarding web, anciennes
-- versions de l'appli). Rejouable.
-- ============================================================================

-- Aucune policy : lu et écrit seulement par la fonction ci-dessous.
CREATE TABLE IF NOT EXISTS public.business_create_requests (
  request_id  uuid PRIMARY KEY,
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  -- Établissement supprimé : la demande disparaît, un nouvel essai le recrée
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS business_create_requests_business_idx
  ON public.business_create_requests (business_id);
ALTER TABLE public.business_create_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.business_create_requests FROM PUBLIC, anon, authenticated;
GRANT  ALL ON TABLE public.business_create_requests TO service_role;

CREATE OR REPLACE FUNCTION public.create_business_with_trial(
  p_name       text,
  p_sector     text,
  p_request_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_name text := btrim(COALESCE(p_name, ''));
  v_biz  uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Connectez-vous pour créer votre établissement.'
      USING ERRCODE = '28000', HINT = 'not_signed_in';
  END IF;
  IF v_name = '' THEN
    RAISE EXCEPTION 'Indiquez le nom de votre établissement.' USING HINT = 'name_required';
  END IF;

  IF p_request_id IS NOT NULL THEN
    -- Deux envois simultanés (double appui, renvoi automatique) : le second attend le premier
    PERFORM pg_advisory_xact_lock(hashtextextended('business_create:' || p_request_id::text, 0));
    SELECT r.business_id INTO v_biz
      FROM business_create_requests r
     WHERE r.request_id = p_request_id
       AND r.user_id = v_uid;
    IF FOUND THEN
      RETURN v_biz;
    END IF;
  END IF;

  -- Même transaction : une erreur dans l'une annule les autres
  v_biz := public.create_business_v2(v_name, p_sector);
  PERFORM public.activate_trial_v2(v_biz);
  -- UPDATE (pas une valeur à l'INSERT) : le webhook de l'email de bienvenue écoute le
  -- passage de onboarding_done à TRUE, comme pour l'onboarding web. Envoyé au COMMIT
  -- (pg_net) : rien ne part si la création est annulée.
  UPDATE public.businesses
     SET onboarding_done = true
   WHERE id = v_biz
     AND onboarding_done IS DISTINCT FROM true;

  IF p_request_id IS NOT NULL THEN
    -- Identifiant déjà pris par un AUTRE compte (téléphone passé d'un compte à l'autre
    -- après un échec) : la création réussit quand même, sans protection contre le renvoi
    INSERT INTO business_create_requests (request_id, user_id, business_id)
    VALUES (p_request_id, v_uid, v_biz)
    ON CONFLICT (request_id) DO NOTHING;
  END IF;

  RETURN v_biz;
END;
$$;

REVOKE ALL ON FUNCTION public.create_business_with_trial(text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_business_with_trial(text, text, uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
