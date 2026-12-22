-- ============================================================================
-- Migration 257 : l'essai gratuit ne s'active que pour SON établissement, une fois
--
-- activate_trial_v2 (038) ne vérifiait pas l'appelant : SECURITY DEFINER et EXECUTE
-- accordé à PUBLIC (anon compris). N'importe qui pouvait donc :
--   * remettre 7 jours d'essai sur l'abonnement d'un établissement quelconque dont le
--     statut ENREGISTRÉ était 'expired' ou 'none' (les identifiants d'établissement sont
--     publics : liens boutique, annuaire), y compris le sien, autant de fois que voulu ;
--   * insérer une ligne d'abonnement sans owner_id pour un établissement qui n'en avait
--     pas (lignes orphelines, jamais lues par get_my_subscription qui lit par owner_id).
--
-- Désormais :
--   * seul le PROPRIÉTAIRE de l'établissement peut l'appeler (hint `not_owner`) ;
--   * l'essai n'est créé que si ce propriétaire n'a encore AUCUN abonnement (un abonnement
--     par compte, contrainte subscriptions_owner_id_key) : un abonnement existant, même
--     expiré, n'est jamais remis en essai. Même règle que le trigger on_business_created
--     (create_trial_subscription, 006), qui crée déjà l'essai à la création.
--   * la ligne créée porte owner_id.
--
-- Même signature et même retour (void) : l'onboarding web, create_business_with_trial
-- (256) et les anciennes versions de l'appli, qui l'appellent juste après
-- create_business_v2 en tant que propriétaire, ne changent pas. Rejouable.
-- Prolonger ou réactiver un abonnement : activate_subscription (backoffice) ou un paiement.
-- ============================================================================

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
  VALUES (p_biz_id, v_uid, 'trial', now() + interval '7 days')
  ON CONFLICT DO NOTHING;
END;
$$;

-- EXECUTE est accordé à PUBLIC par défaut : anon ne l'appelle plus
REVOKE ALL ON FUNCTION public.activate_trial_v2(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.activate_trial_v2(uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
