-- ============================================================================
-- Migration 261 : l'essai gratuit passe de 7 jours à 1 mois
--
-- Même règle aux trois endroits qui créent un essai (changer ensemble) :
--   * trigger on_business_created → create_trial_subscription (006) ;
--   * activate_trial_v2 (257), appelée par create_business_with_trial (256),
--     l'onboarding web et les anciennes versions de l'appli ;
--   * la valeur par défaut de subscriptions.trial_ends_at.
-- Seule la durée change : mêmes contrôles, mêmes signatures. Les essais déjà en cours
-- gardent leur échéance. Rejouable.
-- ============================================================================

ALTER TABLE public.subscriptions
  ALTER COLUMN trial_ends_at SET DEFAULT (now() + interval '1 month');

-- Formule gratuite affichée « N jours d'essai » sur la page d'accueil (créée depuis le
-- backoffice, si elle existe) : même durée
UPDATE public.plans SET duration_days = 30 WHERE price = 0 AND duration_days = 7;

CREATE OR REPLACE FUNCTION public.create_trial_subscription()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_owner_id UUID;
BEGIN
  SELECT user_id INTO v_owner_id
  FROM business_members
  WHERE business_id = NEW.id AND role = 'owner'
  LIMIT 1;

  IF v_owner_id IS NULL THEN
    SELECT owner_id INTO v_owner_id FROM businesses WHERE id = NEW.id;
  END IF;

  IF v_owner_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- Un essai seulement si ce propriétaire n'a pas encore d'abonnement
  INSERT INTO subscriptions (business_id, owner_id, status, trial_ends_at)
  VALUES (NEW.id, v_owner_id, 'trial', now() + interval '1 month')
  ON CONFLICT (owner_id) DO NOTHING;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.activate_trial_v2(p_biz_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM businesses b
        WHERE b.id = p_biz_id
          AND (
            b.owner_id = v_uid
            OR EXISTS (
              SELECT 1 FROM business_members m
               WHERE m.business_id = b.id AND m.user_id = v_uid AND m.role = 'owner'
            )
          )
     ) THEN
    RAISE EXCEPTION 'Seul le propriétaire de l’établissement peut activer son essai gratuit.'
      USING ERRCODE = '42501', HINT = 'not_owner';
  END IF;

  -- Deux appels simultanés du même compte : un seul essai
  PERFORM pg_advisory_xact_lock(hashtextextended('trial:' || v_uid::text, 0));

  -- Un abonnement existe déjà (essai en cours, payé ou expiré) : rien à faire
  IF EXISTS (SELECT 1 FROM subscriptions WHERE owner_id = v_uid OR business_id = p_biz_id) THEN
    RETURN;
  END IF;

  INSERT INTO subscriptions (business_id, owner_id, status, trial_ends_at)
  VALUES (p_biz_id, v_uid, 'trial', now() + interval '1 month')
  ON CONFLICT DO NOTHING;
END;
$$;

REVOKE ALL ON FUNCTION public.activate_trial_v2(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.activate_trial_v2(uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
