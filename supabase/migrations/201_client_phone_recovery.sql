-- ============================================================================
-- Migration 201 : numéro vérifié par SMS et récupération du compte client
--
-- Le numéro du compte client (migration 199) n'était qu'une DÉCLARATION. Le
-- client peut maintenant le prouver par un code SMS (Supabase Auth, fournisseur
-- Twilio), puis s'en servir pour retrouver son compte sur un nouveau téléphone :
-- quatrième façon, à côté du code de transfert, du code de secours et de la clé
-- d'accès (migration 200).
--
-- Supabase Auth ne sert QU'À prouver le numéro : l'app ouvre une session
-- temporaire sur un client Supabase à part (la vitrine reste anonyme), appelle
-- une des RPC ci-dessous avec cette session, puis la ferme. Le compte reste le
-- compte client (le secret du téléphone). Un utilisateur auth sans e-mail n'a
-- pas de profil public.users (handle_new_user échoue sans bloquer) : ces
-- clients n'apparaissent pas comme utilisateurs du POS.
--
-- Un numéro vérifié n'appartient qu'à UN compte : la dernière vérification
-- l'emporte (elle prouve la possession actuelle du numéro). Changer de numéro
-- retire la vérification.
--
-- RISQUES PROPRES AU SMS et garde-fous :
--
-- 1. Carte SIM détournée (« SIM swap » : l'escroc obtient un duplicata de la
--    SIM de la victime et reçoit ses SMS).
--   · TOUJOURS un délai avant que la récupération aboutisse : 24 h si un
--     téléphone du compte a servi depuis 30 jours, 72 h sinon. Tous les
--     téléphones du compte sont prévenus par push
--     (/api/client-push/recovery-alert) avec « Ce n'est pas moi » ;
--   · annulée par le compte → plus de récupération par SMS pendant 7 jours ;
--   · récupération terminée → les autres téléphones sont déconnectés, ET le
--     compte passe 14 jours « sous surveillance » (sms_recovered_at) : pas de
--     changement de numéro, pas de nouveau code de secours ni de code de
--     transfert, pas d'ajout ni de suppression de clé d'accès, pas de
--     suppression ni de fusion du compte. L'escroc ne peut donc pas verrouiller
--     la victime dehors ;
--   · une méthode FORTE l'emporte : la victime qui revient avec son code de
--     secours ou sa clé d'accès déconnecte les téléphones entrés par SMS,
--     retire la vérification du numéro, bloque le SMS 30 jours et annule toute
--     récupération par SMS en attente d'un autre téléphone.
--
-- 2. Numéro réattribué par l'opérateur après une longue inactivité (le nouveau
--    titulaire reçoit les SMS de l'ancien).
--   · une vérification ne vaut que 180 jours pour récupérer le compte : l'app
--     propose de la renouveler à partir de 150 jours. Un ancien titulaire qui a
--     perdu son numéro depuis des mois n'a plus de vérification valable ;
--   · un numéro déjà vérifié sur un AUTRE compte encore utilisé (vérification
--     valable + téléphone actif depuis 90 jours) ne peut pas être vérifié à
--     nouveau : c'est le titulaire actuel, ou un SIM swap → « Par SMS »
--     (avec délai et alerte) est le seul chemin ;
--   · sinon le numéro change de compte et les liaisons boutique sur ce numéro
--     des ANCIENS TITULAIRES (comptes dont c'était le numéro déclaré ou
--     vérifié) sont déliées (trace gardée, raison phone_reassigned) : l'ancien
--     titulaire ne reçoit plus les ordres de travail du nouveau. Il est prévenu
--     par push. Un autre compte lié à ce numéro sans en être titulaire (parent
--     lié au numéro de son enfant) garde sa liaison.
-- ============================================================================

ALTER TABLE public.client_accounts
  ADD COLUMN IF NOT EXISTS verified_phone      text,
  ADD COLUMN IF NOT EXISTS phone_verified_at   timestamptz,
  -- Dernière récupération par SMS annulée par le compte : SMS bloqué 7 jours
  ADD COLUMN IF NOT EXISTS sms_recovery_blocked_until timestamptz,
  -- Récupéré par SMS : 14 jours sous surveillance (voir l'en-tête)
  ADD COLUMN IF NOT EXISTS sms_recovered_at    timestamptz;

CREATE UNIQUE INDEX IF NOT EXISTS uq_client_accounts_verified_phone
  ON public.client_accounts (verified_phone) WHERE verified_phone IS NOT NULL;

-- Nouveau numéro déclaré : la vérification valait pour l'ancien
CREATE OR REPLACE FUNCTION public._client_accounts_phone_changed()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public.normalize_phone(NEW.declared_phone) IS DISTINCT FROM NEW.verified_phone THEN
    NEW.verified_phone := NULL;
    NEW.phone_verified_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._client_accounts_phone_changed() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_client_accounts_phone_changed ON public.client_accounts;
CREATE TRIGGER trg_client_accounts_phone_changed
  BEFORE UPDATE OF declared_phone ON public.client_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public._client_accounts_phone_changed();

-- ── Surveillance après récupération par SMS (14 jours) ─────────────────────
-- Gardée par triggers plutôt que dans chaque RPC : aucun chemin (register,
-- code de secours, transfert, fusion, suppression, route clé d'accès) n'y échappe.

CREATE OR REPLACE FUNCTION public._client_account_under_watch(p_account uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT coalesce((SELECT sms_recovered_at > now() - INTERVAL '14 days'
                     FROM client_accounts WHERE id = p_account), false);
$$;

CREATE OR REPLACE FUNCTION public._client_accounts_watch_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT coalesce(OLD.sms_recovered_at > now() - INTERVAL '14 days', false) THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  IF TG_OP = 'DELETE'
     OR public.normalize_phone(NEW.declared_phone) IS DISTINCT FROM public.normalize_phone(OLD.declared_phone)
     OR NEW.recovery_code_hash IS DISTINCT FROM OLD.recovery_code_hash
     OR (NEW.transfer_code_hash IS NOT NULL AND NEW.transfer_code_hash IS DISTINCT FROM OLD.transfer_code_hash) THEN
    RAISE EXCEPTION 'Compte récupéré par SMS il y a moins de 14 jours : cette action est bloquée jusqu''au %, par sécurité.',
      to_char(OLD.sms_recovered_at + INTERVAL '14 days', 'DD/MM/YYYY')
      USING ERRCODE = 'check_violation', HINT = 'under_watch';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;

REVOKE ALL ON FUNCTION public._client_account_under_watch(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_account_under_watch(uuid) TO service_role;
REVOKE ALL ON FUNCTION public._client_accounts_watch_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_client_accounts_watch_guard ON public.client_accounts;
CREATE TRIGGER trg_client_accounts_watch_guard
  BEFORE UPDATE OR DELETE ON public.client_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public._client_accounts_watch_guard();

-- Clés d'accès : ni ajout ni suppression pendant la surveillance (la clé de la
-- victime reste son moyen de revenir). Suppression du compte entier : le
-- compte n'est déjà plus visible ici, la cascade passe.
CREATE OR REPLACE FUNCTION public._client_passkeys_watch_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := CASE WHEN TG_OP = 'DELETE' THEN OLD.account_id ELSE NEW.account_id END;
BEGIN
  IF public._client_account_under_watch(v_account) THEN
    RAISE EXCEPTION 'Compte récupéré par SMS il y a moins de 14 jours : les clés d''accès ne peuvent pas être modifiées pour l''instant, par sécurité.'
      USING ERRCODE = 'check_violation', HINT = 'under_watch';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;

REVOKE ALL ON FUNCTION public._client_passkeys_watch_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_client_passkeys_watch_guard ON public.client_account_passkeys;
CREATE TRIGGER trg_client_passkeys_watch_guard
  BEFORE INSERT OR DELETE ON public.client_account_passkeys
  FOR EACH ROW
  EXECUTE FUNCTION public._client_passkeys_watch_guard();

-- Fusion vers un compte sous surveillance (_client_app_merge_accounts) : les
-- clés de l'ancien compte du téléphone NE suivent PAS. Sinon un escroc qui
-- récupère le compte par SMS depuis un téléphone muni de sa propre clé
-- l'ajouterait au compte et y reviendrait après le retour de la victime. La
-- ligne reste sur l'ancien compte, supprimé juste après (cascade). Sans erreur :
-- la fusion, elle, doit aboutir.
CREATE OR REPLACE FUNCTION public._client_passkeys_move_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.account_id IS DISTINCT FROM OLD.account_id
     AND public._client_account_under_watch(NEW.account_id) THEN
    RETURN NULL;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._client_passkeys_move_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_client_passkeys_move_guard ON public.client_account_passkeys;
CREATE TRIGGER trg_client_passkeys_move_guard
  BEFORE UPDATE OF account_id ON public.client_account_passkeys
  FOR EACH ROW
  EXECUTE FUNCTION public._client_passkeys_move_guard();

-- ── Récupérations en attente ────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.client_account_recoveries (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id   uuid        NOT NULL REFERENCES public.client_accounts(id) ON DELETE CASCADE,
  -- Téléphone qui récupère (hachage de son secret, comme client_app_devices)
  secret_hash  text        NOT NULL,
  -- Numéro prouvé par SMS à la demande (normalisé) : revérifié à la fin du
  -- délai, la demande ne vaut que s'il est toujours le numéro vérifié du compte
  phone        text        NOT NULL,
  fcm_token    text,
  platform     text        CHECK (platform IN ('android', 'ios')),
  requested_at timestamptz NOT NULL DEFAULT now(),
  available_at timestamptz NOT NULL,
  cancelled_at timestamptz,
  -- Une récupération en cours par compte (une nouvelle remplace la précédente)
  UNIQUE (account_id)
);

ALTER TABLE public.client_account_recoveries ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_account_recoveries TO authenticated;
GRANT ALL ON TABLE public.client_account_recoveries TO service_role;

-- ── Helpers ─────────────────────────────────────────────────────────────────

-- Numéro confirmé par SMS de la session Supabase Auth de l'appelant (normalisé),
-- NULL sans session ou sans numéro confirmé
CREATE OR REPLACE FUNCTION public._auth_confirmed_phone()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.normalize_phone(u.phone)
    FROM auth.users u
   WHERE u.id = auth.uid()
     AND u.phone_confirmed_at IS NOT NULL
     AND nullif(u.phone, '') IS NOT NULL;
$$;

-- Termine une récupération : le téléphone rejoint le compte, les AUTRES
-- téléphones du compte sont déconnectés (le perdu / volé ne reçoit plus rien)
-- et prévenus une dernière fois par push : si ce n'est pas le client, il sait
-- que son compte est ouvert ailleurs et comment le reprendre.
CREATE OR REPLACE FUNCTION public._client_app_finish_recovery(
  p_secret    text,
  p_account   uuid,
  p_fcm_token text,
  p_platform  text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_result jsonb;
  v_tokens text[];
BEGIN
  -- 14 jours sous surveillance (triggers *_watch_guard), posés AVANT le
  -- rattachement : si l'ancien compte de ce téléphone est fusionné, ses clés
  -- d'accès ne suivent pas (_client_passkeys_move_guard)
  UPDATE client_accounts SET sms_recovered_at = now() WHERE id = p_account;
  v_result := public._client_app_attach_device(p_secret, p_account, p_fcm_token, p_platform);

  WITH evicted AS (
    DELETE FROM client_app_devices
     WHERE account_id = p_account AND id <> (v_result->>'device_id')::uuid
    RETURNING fcm_token
  )
  SELECT array_agg(DISTINCT fcm_token) FILTER (WHERE fcm_token IS NOT NULL) INTO v_tokens FROM evicted;
  DELETE FROM client_account_recoveries WHERE account_id = p_account;

  IF cardinality(v_tokens) > 0 THEN
    PERFORM public._client_push_post('recovery-alert',
      jsonb_build_object('kind', 'signed_out', 'reason', 'sms_recovery', 'fcmTokens', to_jsonb(v_tokens)));
  END IF;
  RETURN v_result || jsonb_build_object('signed_out_others', true, 'watch_days', 14);
END;
$$;

-- Ce téléphone vient de rejoindre le compte par une méthode FORTE (code de
-- secours, clé d'accès) : il l'emporte sur le SMS.
--   · compte récupéré par SMS il y a moins de 14 jours → les téléphones entrés
--     ainsi sont déconnectés, la vérification du numéro retirée et le SMS
--     bloqué 30 jours (la SIM est sans doute entre de mauvaises mains) ;
--   · récupération par SMS en attente d'un AUTRE téléphone → annulée, SMS
--     bloqué 7 jours ; la sienne (ce téléphone) est simplement retirée.
-- Renvoie true si des téléphones ont été déconnectés. p_was_watched : état de
-- surveillance AVANT le rattachement (_client_app_strong_attach la lève avant de
-- rattacher) ; NULL = lu maintenant.
CREATE OR REPLACE FUNCTION public._client_app_strong_join(p_account uuid, p_device uuid,
                                                          p_was_watched boolean DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_hash    text;
  v_evicted boolean := false;
  v_tokens  text[];
BEGIN
  SELECT secret_hash INTO v_hash FROM client_app_devices WHERE id = p_device;
  DELETE FROM client_account_recoveries WHERE account_id = p_account AND secret_hash = v_hash;
  UPDATE client_account_recoveries SET cancelled_at = now()
   WHERE account_id = p_account AND cancelled_at IS NULL;
  IF FOUND THEN
    UPDATE client_accounts
       SET sms_recovery_blocked_until = greatest(coalesce(sms_recovery_blocked_until, now()),
                                                 now() + INTERVAL '7 days')
     WHERE id = p_account;
  END IF;

  IF coalesce(p_was_watched, public._client_account_under_watch(p_account)) THEN
    WITH evicted AS (
      DELETE FROM client_app_devices WHERE account_id = p_account AND id <> p_device
      RETURNING fcm_token
    )
    SELECT array_agg(DISTINCT fcm_token) FILTER (WHERE fcm_token IS NOT NULL) INTO v_tokens FROM evicted;
    IF cardinality(v_tokens) > 0 THEN
      PERFORM public._client_push_post('recovery-alert',
        jsonb_build_object('kind', 'signed_out', 'reason', 'strong_join', 'fcmTokens', to_jsonb(v_tokens)));
    END IF;
    -- Sortie de surveillance d'abord (le trigger lit OLD), puis le reste
    UPDATE client_accounts SET sms_recovered_at = NULL WHERE id = p_account;
    UPDATE client_accounts
       SET verified_phone = NULL, phone_verified_at = NULL,
           transfer_code_hash = NULL, transfer_expires_at = NULL,
           sms_recovery_blocked_until = now() + INTERVAL '30 days',
           updated_at = now()
     WHERE id = p_account;
    v_evicted := true;
  END IF;
  RETURN v_evicted;
END;
$$;

-- Rattachement par une méthode FORTE (code de secours, clé d'accès) : la
-- surveillance est levée AVANT de rattacher, pour que les clés d'accès de
-- l'ancien compte de ce téléphone (s'il est fusionné) suivent le client —
-- _client_passkeys_move_guard ne les retient que vers un compte surveillé.
-- Puis _client_app_strong_join (téléphones entrés par SMS déconnectés…), avec
-- l'état de surveillance d'avant. Utilisée par client_app_join_account et
-- /api/client-app/passkey.
CREATE OR REPLACE FUNCTION public._client_app_strong_attach(
  p_secret    text,
  p_account   uuid,
  p_fcm_token text DEFAULT NULL,
  p_platform  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_watched boolean := public._client_account_under_watch(p_account);
  v_result  jsonb;
BEGIN
  IF v_watched THEN
    UPDATE client_accounts SET sms_recovered_at = NULL WHERE id = p_account;
  END IF;
  v_result := public._client_app_attach_device(p_secret, p_account, p_fcm_token, p_platform);
  RETURN v_result || jsonb_build_object('signed_out_sms_devices',
    public._client_app_strong_join(p_account, (v_result->>'device_id')::uuid, v_watched));
END;
$$;

-- POST vers une route /api/client-push/* (URL déduite de client_push_notify_url,
-- comme les autres push). Sans configuration Vault : rien, sans erreur.
CREATE OR REPLACE FUNCTION public._client_push_post(p_route text, p_body jsonb)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  SELECT decrypted_secret INTO v_url
    FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
  SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
  IF v_url IS NULL OR v_secret IS NULL THEN
    RETURN;
  END IF;
  PERFORM net.http_post(
    url     := regexp_replace(v_url, '/notify/?$', '/' || p_route),
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
    body    := p_body
  );
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Push % ignoré : %', p_route, SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public._auth_confirmed_phone()                                FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_finish_recovery(text, uuid, text, text)    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_strong_join(uuid, uuid, boolean)           FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_strong_attach(text, uuid, text, text)      FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_push_post(text, jsonb)                         FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._auth_confirmed_phone()                             TO service_role;
GRANT EXECUTE ON FUNCTION public._client_app_finish_recovery(text, uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public._client_app_strong_join(uuid, uuid, boolean)        TO service_role;
-- Appelée par /api/client-app/passkey après une connexion par clé d'accès
GRANT EXECUTE ON FUNCTION public._client_app_strong_attach(text, uuid, text, text)   TO service_role;
GRANT EXECUTE ON FUNCTION public._client_push_post(text, jsonb)                      TO service_role;

-- ── RPC : vérifier le numéro (session SMS, rôle authenticated) ─────────────

-- Le numéro confirmé par SMS doit être celui du compte de ce téléphone. Il
-- devient le numéro vérifié de ce compte. S'il l'était sur un autre compte :
-- refusé si ce compte est encore utilisé (titulaire actuel ou SIM swap), sinon
-- (numéro réattribué) il change de compte et les liaisons boutique sur ce
-- numéro des ANCIENS TITULAIRES (comptes dont c'était le numéro déclaré ou
-- vérifié) sont déliées ; les autres comptes liés à ce numéro gardent les leurs.
CREATE OR REPLACE FUNCTION public.client_app_verify_phone(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account  uuid := public._client_app_account_id(p_secret);
  v_phone    text := public._auth_confirmed_phone();
  v_declared text;
  v_other    client_accounts;
  v_link     client_app_links;
  v_notified uuid[] := '{}';
BEGIN
  IF v_phone IS NULL THEN
    RETURN jsonb_build_object('error', 'not_verified',
      'message', 'Numéro non vérifié. Saisissez le code reçu par SMS.');
  END IF;
  SELECT public.normalize_phone(declared_phone) INTO v_declared
    FROM client_accounts WHERE id = v_account;
  IF v_declared IS DISTINCT FROM v_phone THEN
    RETURN jsonb_build_object('error', 'phone_mismatch',
      'message', 'Ce n''est pas le numéro de votre compte. Modifiez d''abord votre numéro.');
  END IF;

  SELECT * INTO v_other FROM client_accounts
   WHERE verified_phone = v_phone AND id <> v_account FOR UPDATE;
  IF v_other.id IS NOT NULL THEN
    IF v_other.phone_verified_at > now() - INTERVAL '180 days'
       AND EXISTS (SELECT 1 FROM client_app_devices
                    WHERE account_id = v_other.id
                      AND last_seen_at > now() - INTERVAL '90 days') THEN
      RETURN jsonb_build_object('error', 'phone_in_use',
        'message', 'Ce numéro est déjà vérifié sur un autre compte ELM utilisé récemment. Si c''est votre compte, touchez « J''ai déjà un compte » puis « Par SMS ».');
    END IF;
    UPDATE client_accounts SET verified_phone = NULL, phone_verified_at = NULL
     WHERE id = v_other.id;
  END IF;

  UPDATE client_accounts
     SET verified_phone = v_phone, phone_verified_at = now(), updated_at = now()
   WHERE id = v_account;

  -- Numéro prouvé ici : l'ANCIEN TITULAIRE (numéro réattribué) ne reçoit plus
  -- ses ordres. Ancien titulaire = compte dont c'était le numéro (déclaré, ou
  -- vérifié avant ce transfert). Les autres comptes liés à ce numéro gardent
  -- leur liaison : un parent lié au numéro de son enfant dans un atelier,
  -- identité vérifiée par la boutique, n'est pas délié parce que l'enfant
  -- vérifie SON numéro. Liaisons gardées (unlinked_at) pour la traçabilité.
  FOR v_link IN
    UPDATE client_app_links l SET unlinked_at = now()
      FROM client_accounts a
     WHERE a.id = l.account_id
       AND l.phone_normalized = v_phone
       AND l.account_id <> v_account
       AND l.unlinked_at IS NULL
       AND (public.normalize_phone(a.declared_phone) = v_phone
            OR a.verified_phone = v_phone
            OR a.id = v_other.id)
    RETURNING l.*
  LOOP
    INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
    VALUES (v_link.business_id, NULL, 'client_app.unlinked', 'client_app_link', v_link.id,
            jsonb_build_object('client_name', (SELECT display_name FROM client_accounts WHERE id = v_link.account_id),
                               'phone', v_link.phone_normalized, 'reason', 'phone_reassigned',
                               'source', 'elm_boutique_app'));
    IF NOT v_link.account_id = ANY (v_notified) THEN
      v_notified := v_notified || v_link.account_id;
    END IF;
  END LOOP;
  IF v_other.id IS NOT NULL AND NOT v_other.id = ANY (v_notified) THEN
    v_notified := v_notified || v_other.id;
  END IF;
  IF cardinality(v_notified) > 0 THEN
    PERFORM public._client_push_post('recovery-alert',
      jsonb_build_object('kind', 'phone_reassigned', 'accountIds', to_jsonb(v_notified)));
  END IF;

  RETURN jsonb_build_object('verified', true, 'valid_days', 180,
                            'links_released', cardinality(v_notified) > 0);
END;
$$;

-- ── RPC : récupérer le compte par SMS (session SMS, rôle authenticated) ────

CREATE OR REPLACE FUNCTION public.client_app_recover_by_phone(
  p_secret    text,
  p_fcm_token text DEFAULT NULL,
  p_platform  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_hash      text := public._client_app_secret_hash(p_secret);
  v_phone     text := public._auth_confirmed_phone();
  v_account   client_accounts;
  v_available timestamptz;
  v_delay     interval;
BEGIN
  IF p_platform IS NOT NULL AND p_platform NOT IN ('android', 'ios') THEN
    RAISE EXCEPTION 'Plateforme invalide';
  END IF;
  IF v_phone IS NULL THEN
    RETURN jsonb_build_object('error', 'not_verified',
      'message', 'Numéro non vérifié. Saisissez le code reçu par SMS.');
  END IF;
  IF NOT public.check_rate_limit('client_app_sms_recovery:' || v_phone, 5, 86400) THEN
    RETURN jsonb_build_object('error', 'rate_limited',
      'message', 'Trop de tentatives aujourd''hui. Réessayez demain, ou utilisez votre code de secours.');
  END IF;

  SELECT * INTO v_account FROM client_accounts WHERE verified_phone = v_phone FOR UPDATE;
  IF v_account.id IS NULL THEN
    RETURN jsonb_build_object('error', 'no_account',
      'message', 'Aucun compte n''a vérifié ce numéro. Utilisez un code de transfert, votre code de secours ou votre clé d''accès.');
  END IF;
  IF v_account.sms_recovery_blocked_until > now() THEN
    RETURN jsonb_build_object('error', 'blocked',
      'message', 'La récupération par SMS de ce compte a été bloquée depuis un de vos téléphones. Utilisez votre code de secours ou votre clé d''accès.');
  END IF;

  -- Ce téléphone fait déjà partie du compte : rien à récupérer
  IF EXISTS (SELECT 1 FROM client_app_devices
              WHERE secret_hash = v_hash AND account_id = v_account.id) THEN
    RETURN public._client_app_attach_device(p_secret, v_account.id, p_fcm_token, p_platform);
  END IF;

  -- Vérification trop ancienne : le numéro a pu être réattribué depuis
  IF v_account.phone_verified_at < now() - INTERVAL '180 days' THEN
    RETURN jsonb_build_object('error', 'stale',
      'message', 'Ce numéro n''a pas été reconfirmé depuis plus de 6 mois : il ne suffit plus pour retrouver le compte. Utilisez votre code de secours ou votre clé d''accès.');
  END IF;

  -- Toujours un délai, pendant lequel TOUS les téléphones du compte sont
  -- prévenus (trigger → /api/client-push/recovery-alert) et peuvent annuler :
  -- 24 h si l'un d'eux a servi depuis 30 jours, 72 h sinon (compte dormant :
  -- cas typique du numéro réattribué, le titulaire ouvre l'app rarement)
  v_delay := CASE WHEN EXISTS (SELECT 1 FROM client_app_devices
                                WHERE account_id = v_account.id
                                  AND last_seen_at > now() - INTERVAL '30 days')
                  THEN INTERVAL '24 hours' ELSE INTERVAL '72 hours' END;
  INSERT INTO client_account_recoveries (account_id, secret_hash, phone, fcm_token, platform, available_at)
  VALUES (v_account.id, v_hash, v_phone, nullif(p_fcm_token, ''), p_platform, now() + v_delay)
  ON CONFLICT (account_id) DO UPDATE
    SET secret_hash  = EXCLUDED.secret_hash,
        phone        = EXCLUDED.phone,
        fcm_token    = EXCLUDED.fcm_token,
        platform     = EXCLUDED.platform,
        -- Même téléphone qui redemande : l'attente ne repart pas de zéro (sauf
        -- demande expirée, plus de 7 jours : c'est une nouvelle demande)
        requested_at = CASE WHEN client_account_recoveries.secret_hash = EXCLUDED.secret_hash
                             AND client_account_recoveries.cancelled_at IS NULL
                             AND client_account_recoveries.requested_at > now() - INTERVAL '7 days'
                            THEN client_account_recoveries.requested_at ELSE now() END,
        available_at = CASE WHEN client_account_recoveries.secret_hash = EXCLUDED.secret_hash
                             AND client_account_recoveries.cancelled_at IS NULL
                             AND client_account_recoveries.requested_at > now() - INTERVAL '7 days'
                            THEN client_account_recoveries.available_at ELSE EXCLUDED.available_at END,
        cancelled_at = NULL
  RETURNING available_at INTO v_available;

  RETURN jsonb_build_object(
    'pending', true,
    'wait_seconds', greatest(0, extract(epoch FROM v_available - now())::int)
  );
END;
$$;

-- ── RPC côté téléphone qui récupère (anon, par son secret) ──────────────────

-- État de sa récupération en attente : {pending, wait_seconds} ou
-- {cancelled} ou {none}. Demande de plus de 7 jours : expirée
-- (client_app_complete_recovery la refuserait), donc {none} — à refaire.
CREATE OR REPLACE FUNCTION public.client_app_recovery_status(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row client_account_recoveries;
BEGIN
  SELECT * INTO v_row FROM client_account_recoveries
   WHERE secret_hash = public._client_app_secret_hash(p_secret)
     AND requested_at > now() - INTERVAL '7 days'
   ORDER BY requested_at DESC
   LIMIT 1;
  IF v_row.id IS NULL THEN
    RETURN jsonb_build_object('status', 'none');
  END IF;
  IF v_row.cancelled_at IS NOT NULL THEN
    RETURN jsonb_build_object('status', 'cancelled');
  END IF;
  RETURN jsonb_build_object(
    'status', 'pending',
    'wait_seconds', greatest(0, extract(epoch FROM v_row.available_at - now())::int)
  );
END;
$$;

-- Attente écoulée, non annulée : le téléphone rejoint le compte. La preuve
-- (SMS) a été faite à la demande ; le secret désigne ce téléphone. L'état du
-- compte est revérifié : pendant le délai, le client a pu changer de numéro
-- (la vérification ne vaut plus), le numéro a pu être vérifié par un autre
-- compte, ou la récupération par SMS a pu être bloquée.
CREATE OR REPLACE FUNCTION public.client_app_complete_recovery(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row     client_account_recoveries;
  v_account client_accounts;
BEGIN
  -- Même demande que client_app_recovery_status : la plus récente de ce
  -- téléphone (il peut en avoir sur deux comptes, deux numéros vérifiés)
  SELECT * INTO v_row FROM client_account_recoveries
   WHERE secret_hash = public._client_app_secret_hash(p_secret)
   ORDER BY requested_at DESC
   LIMIT 1
   FOR UPDATE;
  IF v_row.id IS NULL THEN
    RETURN jsonb_build_object('error', 'none',
      'message', 'Aucune récupération en cours sur ce téléphone. Recommencez la récupération par SMS.');
  END IF;
  IF v_row.cancelled_at IS NOT NULL THEN
    RETURN jsonb_build_object('error', 'cancelled',
      'message', 'Récupération annulée depuis un téléphone du compte.');
  END IF;
  IF v_row.available_at > now() THEN
    RETURN jsonb_build_object('error', 'too_early',
      'wait_seconds', extract(epoch FROM v_row.available_at - now())::int,
      'message', 'Encore un peu de patience : votre compte sera disponible à la fin du délai de sécurité.');
  END IF;
  -- Demande oubliée trop longtemps : à refaire (un nouveau SMS)
  IF v_row.requested_at < now() - INTERVAL '7 days' THEN
    DELETE FROM client_account_recoveries WHERE id = v_row.id;
    RETURN jsonb_build_object('error', 'expired',
      'message', 'Demande expirée. Recommencez la récupération par SMS.');
  END IF;

  SELECT * INTO v_account FROM client_accounts WHERE id = v_row.account_id FOR UPDATE;
  IF v_account.verified_phone IS DISTINCT FROM v_row.phone
     OR v_account.phone_verified_at < now() - INTERVAL '180 days'
     OR v_account.sms_recovery_blocked_until > now() THEN
    DELETE FROM client_account_recoveries WHERE id = v_row.id;
    RETURN jsonb_build_object('error', 'invalidated',
      'message', 'Ce numéro ne permet plus de retrouver ce compte (numéro changé ou récupération par SMS bloquée). Utilisez votre code de secours ou votre clé d''accès.');
  END IF;

  RETURN public._client_app_finish_recovery(p_secret, v_row.account_id, v_row.fcm_token, v_row.platform);
END;
$$;

-- ── RPC côté téléphones du compte (anon, par leur secret) ───────────────────

-- Récupération en attente sur ce compte (carte « Un nouveau téléphone… »).
-- Demande abandonnée depuis plus de 7 jours : expirée, plus de carte.
CREATE OR REPLACE FUNCTION public.client_app_pending_recovery(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_row     client_account_recoveries;
BEGIN
  SELECT * INTO v_row FROM client_account_recoveries
   WHERE account_id = v_account AND cancelled_at IS NULL
     AND requested_at > now() - INTERVAL '7 days';
  IF v_row.id IS NULL THEN
    RETURN jsonb_build_object('pending', false);
  END IF;
  RETURN jsonb_build_object(
    'pending', true,
    'platform', v_row.platform,
    'requested_at', v_row.requested_at,
    'wait_seconds', greatest(0, extract(epoch FROM v_row.available_at - now())::int)
  );
END;
$$;

-- « Ce n'est pas moi » : récupération annulée, SMS bloqué 7 jours pour ce compte
CREATE OR REPLACE FUNCTION public.client_app_cancel_recovery(p_secret text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  UPDATE client_account_recoveries SET cancelled_at = now()
   WHERE account_id = v_account AND cancelled_at IS NULL
     AND requested_at > now() - INTERVAL '7 days';
  IF FOUND THEN
    UPDATE client_accounts SET sms_recovery_blocked_until = now() + INTERVAL '7 days'
     WHERE id = v_account;
  END IF;
END;
$$;

-- Le profil dit si le numéro est vérifié (overview de la migration 199 : le
-- profil y est construit en SQL ; lecture légère à part pour l'app)
CREATE OR REPLACE FUNCTION public.client_app_phone_status(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  RETURN (
    SELECT jsonb_build_object(
             'verified', verified_phone IS NOT NULL,
             'verified_at', phone_verified_at,
             -- Vérification utilisable pour récupérer le compte (180 jours)
             'valid', verified_phone IS NOT NULL AND phone_verified_at > now() - INTERVAL '180 days',
             -- L'app propose de la renouveler à partir de 150 jours
             'renew_due', verified_phone IS NOT NULL AND phone_verified_at < now() - INTERVAL '150 days',
             'sms_blocked_until', CASE WHEN sms_recovery_blocked_until > now()
                                       THEN sms_recovery_blocked_until END,
             'watch_seconds', CASE WHEN sms_recovered_at > now() - INTERVAL '14 days'
                                   THEN extract(epoch FROM sms_recovered_at + INTERVAL '14 days' - now())::int
                                   ELSE 0 END)
      FROM client_accounts WHERE id = v_account
  );
END;
$$;

-- Code de secours = méthode forte : il l'emporte sur une récupération par SMS
-- (_client_app_strong_join). Le code de transfert, affiché par un téléphone du
-- compte (peut-être celui entré par SMS), non. Sinon comme en migration 200.
CREATE OR REPLACE FUNCTION public.client_app_join_account(
  p_secret    text,
  p_code      text,
  p_fcm_token text DEFAULT NULL,
  p_platform  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_hash      text := public._client_app_secret_hash(p_secret);
  v_ip        text := public._request_client_ip();
  v_code_hash text;
  v_target    uuid;
  v_recovery  boolean := false;
  v_result    jsonb;
  v_hint      text;
  v_message   text;
BEGIN
  IF p_platform IS NOT NULL AND p_platform NOT IN ('android', 'ios') THEN
    RAISE EXCEPTION 'Plateforme invalide';
  END IF;
  IF (v_ip IS NOT NULL AND NOT public.check_rate_limit('client_app_join_ip:' || v_ip, 20, 600))
     OR NOT public.check_rate_limit('client_app_join_device:' || v_hash, 10, 600) THEN
    RETURN jsonb_build_object('error', 'rate_limited',
      'message', 'Trop de tentatives. Réessayez dans quelques minutes.');
  END IF;

  v_code_hash := public._client_app_code_hash(p_code);
  SELECT id INTO v_target FROM client_accounts WHERE recovery_code_hash = v_code_hash;
  v_recovery := v_target IS NOT NULL;
  IF v_target IS NULL THEN
    SELECT id INTO v_target FROM client_accounts
     WHERE transfer_code_hash = v_code_hash AND transfer_expires_at > now();
  END IF;
  IF v_target IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_code',
      'message', 'Code inconnu ou expiré. Affichez un nouveau code de transfert sur votre ancien téléphone, ou saisissez votre code de secours.');
  END IF;

  -- Ancien compte de ce téléphone sous surveillance (fusion interdite) : échec
  -- RENVOYÉ, pas levé — une exception annulerait l'incrément du compteur anti
  -- force brute ci-dessus. Le bloc n'annule que le rattachement.
  BEGIN
    IF v_recovery THEN
      -- Méthode forte : téléphones entrés par SMS déconnectés, etc.
      v_result := public._client_app_strong_attach(p_secret, v_target, p_fcm_token, p_platform);
    ELSE
      v_result := public._client_app_attach_device(p_secret, v_target, p_fcm_token, p_platform);
    END IF;
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT, v_message = MESSAGE_TEXT;
    IF v_hint IS DISTINCT FROM 'under_watch' THEN
      RAISE;
    END IF;
    RETURN jsonb_build_object('error', 'under_watch', 'message', v_message);
  END;

  IF NOT v_recovery THEN
    -- Code de transfert à usage unique (le code de secours reste valable)
    UPDATE client_accounts
       SET transfer_code_hash = NULL, transfer_expires_at = NULL
     WHERE id = v_target AND transfer_code_hash = v_code_hash;
  END IF;

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_app_join_account(text, text, text, text) TO anon, authenticated, service_role;

-- Déconnexion du dernier téléphone : un numéro vérifié permet aussi de
-- retrouver le compte, qui n'est donc supprimé que sans code de secours, sans
-- clé d'accès ET sans vérification ENCORE VALABLE (moins de 180 jours : au-delà,
-- client_app_recover_by_phone refuse, le compte serait orphelin pour toujours)
CREATE OR REPLACE FUNCTION public.client_app_sign_out(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account   uuid;
  v_remaining int;
  v_deleted   boolean := false;
BEGIN
  DELETE FROM client_app_devices
   WHERE secret_hash = public._client_app_secret_hash(p_secret)
  RETURNING account_id INTO v_account;
  IF v_account IS NULL THEN
    RETURN jsonb_build_object('remaining_devices', 0, 'account_deleted', false);
  END IF;

  SELECT count(*) INTO v_remaining FROM client_app_devices WHERE account_id = v_account;
  IF v_remaining = 0
     AND (SELECT recovery_code_hash IS NULL
                 AND NOT coalesce(verified_phone IS NOT NULL
                                  AND phone_verified_at > now() - INTERVAL '180 days', false)
            FROM client_accounts WHERE id = v_account)
     AND NOT EXISTS (SELECT 1 FROM client_account_passkeys WHERE account_id = v_account) THEN
    PERFORM public._client_app_log_account_deleted(v_account);
    DELETE FROM client_accounts WHERE id = v_account;
    v_deleted := true;
  END IF;

  RETURN jsonb_build_object('remaining_devices', v_remaining, 'account_deleted', v_deleted);
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_app_sign_out(text) TO anon, authenticated, service_role;

-- ── Alerte aux téléphones du compte (pg_net → /api/client-push/recovery-alert)

CREATE OR REPLACE FUNCTION public._notify_client_account_recovery()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Demande renouvelée par le même téléphone, déjà signalée : pas de doublon
  IF TG_OP = 'UPDATE' AND OLD.requested_at = NEW.requested_at AND OLD.cancelled_at IS NULL THEN
    RETURN NEW;
  END IF;
  PERFORM public._client_push_post('recovery-alert',
    jsonb_build_object('kind', 'account_recovery', 'recoveryId', NEW.id));
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._notify_client_account_recovery() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_client_account_recoveries_alert ON public.client_account_recoveries;
CREATE TRIGGER trg_client_account_recoveries_alert
  AFTER INSERT OR UPDATE OF requested_at, cancelled_at ON public.client_account_recoveries
  FOR EACH ROW
  WHEN (NEW.cancelled_at IS NULL)
  EXECUTE FUNCTION public._notify_client_account_recovery();

-- ── Droits ──────────────────────────────────────────────────────────────────

-- Session SMS temporaire de l'app (rôle authenticated) seulement
REVOKE ALL ON FUNCTION public.client_app_verify_phone(text)                FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.client_app_recover_by_phone(text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_app_verify_phone(text)                TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_recover_by_phone(text, text, text) TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.client_app_recovery_status(text)   TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_complete_recovery(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_pending_recovery(text)  TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_cancel_recovery(text)   TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_phone_status(text)      TO anon, authenticated, service_role;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
