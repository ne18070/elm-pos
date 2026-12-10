-- ============================================================================
-- Migration 200 : clé d'accès (passkey) du compte client, en option
--
-- Troisième façon de retrouver son compte client (migration 199), à côté du
-- code de transfert et du code de secours : une clé d'accès enregistrée dans le
-- gestionnaire de mots de passe Google ou le trousseau iCloud, qui suit le
-- client sur son nouveau téléphone. Rien à noter.
--
-- Pas Supabase Auth : ses passkeys exigent un utilisateur confirmé par e-mail ou
-- téléphone (OTP), et la vitrine de l'app doit rester anonyme. Les clés sont
-- rattachées au compte client et vérifiées par les routes
-- /api/client-app/passkey/* (@simplewebauthn/server, clé service) : relying
-- party www.elm-app.click (/.well-known/assetlinks.json et
-- apple-app-site-association déclarent l'app).
--
--   client_account_passkeys    clés publiques des comptes (jamais de secret)
--   client_passkey_challenges  défis WebAuthn à usage unique (5 min)
--
-- Aucune policy : tables lues et écrites seulement par les routes (clé
-- service) et les RPC ci-dessous.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.client_account_passkeys (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id    uuid        NOT NULL REFERENCES public.client_accounts(id) ON DELETE CASCADE,
  -- Identifiant de la clé (base64url), envoyé par le téléphone à la connexion
  credential_id text        NOT NULL UNIQUE,
  -- Clé publique COSE (base64url)
  public_key    text        NOT NULL,
  counter       bigint      NOT NULL DEFAULT 0,
  transports    text[]      NOT NULL DEFAULT '{}',
  aaguid        text,
  -- Synchronisée par le gestionnaire (Google, iCloud) : retrouvable sur un autre téléphone
  backed_up     boolean     NOT NULL DEFAULT false,
  -- « Clé du Galaxy A15 » : choisi par l'app, pour s'y retrouver dans la liste
  name          text        NOT NULL DEFAULT 'Clé d''accès' CHECK (char_length(name) <= 80),
  created_at    timestamptz NOT NULL DEFAULT now(),
  last_used_at  timestamptz
);

CREATE INDEX IF NOT EXISTS idx_client_account_passkeys_account
  ON public.client_account_passkeys (account_id);

ALTER TABLE public.client_account_passkeys ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_account_passkeys TO authenticated;
GRANT ALL ON TABLE public.client_account_passkeys TO service_role;

CREATE TABLE IF NOT EXISTS public.client_passkey_challenges (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  kind       text        NOT NULL CHECK (kind IN ('register', 'authenticate')),
  -- Enregistrement : le compte qui ajoute la clé. Connexion : NULL (le compte
  -- est désigné par la clé choisie sur le téléphone)
  account_id uuid        REFERENCES public.client_accounts(id) ON DELETE CASCADE,
  challenge  text        NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT now() + INTERVAL '5 minutes',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_client_passkey_challenges_expires
  ON public.client_passkey_challenges (expires_at);

ALTER TABLE public.client_passkey_challenges ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_passkey_challenges TO authenticated;
GRANT ALL ON TABLE public.client_passkey_challenges TO service_role;

-- ── Fusion de comptes : les clés d'accès suivent ────────────────────────────
-- Comme en migration 199, plus les clés d'accès de p_from : sans cela, la
-- suppression de p_from les effaçait en cascade et la clé restée dans le
-- gestionnaire du téléphone ne menait plus à rien. Celui qui fusionne contrôle
-- les deux comptes (téléphone de p_from + code ou clé de p_into).
CREATE OR REPLACE FUNCTION public._client_app_merge_accounts(p_from uuid, p_into uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_from IS NULL OR p_into IS NULL OR p_from = p_into THEN
    RETURN;
  END IF;

  UPDATE client_app_links t
     SET created_at     = least(t.created_at, f.created_at),
         last_linked_at = greatest(t.last_linked_at, f.last_linked_at),
         unlinked_at    = CASE WHEN t.unlinked_at IS NULL OR f.unlinked_at IS NULL THEN NULL
                               ELSE greatest(t.unlinked_at, f.unlinked_at) END
    FROM client_app_links f
   WHERE f.account_id = p_from
     AND t.account_id = p_into
     AND t.business_id = f.business_id
     AND t.phone_normalized = f.phone_normalized;

  DELETE FROM client_app_links f
   WHERE f.account_id = p_from
     AND EXISTS (SELECT 1 FROM client_app_links t
                  WHERE t.account_id = p_into
                    AND t.business_id = f.business_id
                    AND t.phone_normalized = f.phone_normalized);

  UPDATE client_app_links SET account_id = p_into WHERE account_id = p_from;

  INSERT INTO client_app_muted_orders (account_id, device_id, service_order_id, created_at)
  SELECT p_into, device_id, service_order_id, created_at
    FROM client_app_muted_orders WHERE account_id = p_from
  ON CONFLICT DO NOTHING;

  INSERT INTO client_account_items (account_id, kind, token, meta, created_at)
  SELECT p_into, kind, token, meta, created_at
    FROM client_account_items WHERE account_id = p_from
  ON CONFLICT DO NOTHING;

  -- credential_id est unique : aucune collision possible entre les deux comptes
  UPDATE client_account_passkeys SET account_id = p_into WHERE account_id = p_from;

  UPDATE client_app_invites SET used_by_account = p_into WHERE used_by_account = p_from;
  UPDATE client_app_devices SET account_id = p_into WHERE account_id = p_from;

  DELETE FROM client_accounts WHERE id = p_from;
END;
$$;

REVOKE ALL ON FUNCTION public._client_app_merge_accounts(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_app_merge_accounts(uuid, uuid) TO service_role;

-- ── Rattacher ce téléphone à un compte (code ou clé d'accès) ────────────────
-- Extrait de client_app_join_account (migration 199) pour servir aussi à la
-- connexion par clé d'accès. Téléphone neuf : créé sur le compte. Téléphone
-- seul sur son ancien compte : ce compte est fusionné. Sinon : déplacé.
CREATE OR REPLACE FUNCTION public._client_app_attach_device(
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
  v_hash   text := public._client_app_secret_hash(p_secret);
  v_target client_accounts;
  v_device uuid;
  v_old    uuid;
  v_merged boolean := false;
BEGIN
  IF p_platform IS NOT NULL AND p_platform NOT IN ('android', 'ios') THEN
    RAISE EXCEPTION 'Plateforme invalide';
  END IF;
  SELECT * INTO v_target FROM client_accounts WHERE id = p_account FOR UPDATE;
  IF v_target.id IS NULL THEN
    RAISE EXCEPTION 'Compte client introuvable' USING ERRCODE = 'no_data_found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('client_app_device:' || v_hash));
  SELECT id, account_id INTO v_device, v_old FROM client_app_devices WHERE secret_hash = v_hash;

  IF v_device IS NULL THEN
    INSERT INTO client_app_devices (secret_hash, account_id, fcm_token, platform)
    VALUES (v_hash, v_target.id, nullif(p_fcm_token, ''), p_platform)
    RETURNING id INTO v_device;
  ELSIF v_old IS DISTINCT FROM v_target.id THEN
    IF EXISTS (SELECT 1 FROM client_app_devices WHERE account_id = v_old AND id <> v_device) THEN
      UPDATE client_app_devices SET account_id = v_target.id WHERE id = v_device;
    ELSE
      PERFORM public._client_app_merge_accounts(v_old, v_target.id);
      v_merged := true;
    END IF;
  END IF;

  UPDATE client_app_devices
     SET fcm_token    = coalesce(nullif(p_fcm_token, ''), fcm_token),
         platform     = coalesce(p_platform, platform),
         last_seen_at = now()
   WHERE id = v_device;
  IF nullif(p_fcm_token, '') IS NOT NULL THEN
    UPDATE client_app_devices SET fcm_token = NULL
     WHERE fcm_token = p_fcm_token AND id <> v_device;
  END IF;

  RETURN jsonb_build_object(
    'account_id', v_target.id,
    'device_id',  v_device,
    'merged',     v_merged,
    'profile',    jsonb_build_object('name', v_target.display_name, 'phone', v_target.declared_phone)
  );
END;
$$;

REVOKE ALL ON FUNCTION public._client_app_attach_device(text, uuid, text, text) FROM PUBLIC, anon, authenticated;
-- Appelée par /api/client-app/passkey (clé service) après vérification de la clé
GRANT EXECUTE ON FUNCTION public._client_app_attach_device(text, uuid, text, text) TO service_role;

-- Même comportement qu'en migration 199, rattachement factorisé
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
  v_result    jsonb;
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
  SELECT id INTO v_target FROM client_accounts
   WHERE recovery_code_hash = v_code_hash
      OR (transfer_code_hash = v_code_hash AND transfer_expires_at > now())
   LIMIT 1;
  IF v_target IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_code',
      'message', 'Code inconnu ou expiré. Affichez un nouveau code de transfert sur votre ancien téléphone, ou saisissez votre code de secours.');
  END IF;

  v_result := public._client_app_attach_device(p_secret, v_target, p_fcm_token, p_platform);

  -- Code de transfert à usage unique (le code de secours reste valable)
  UPDATE client_accounts
     SET transfer_code_hash = NULL, transfer_expires_at = NULL
   WHERE id = v_target AND transfer_code_hash = v_code_hash;

  RETURN v_result;
END;
$$;

-- ── RPC côté client : ses clés d'accès ──────────────────────────────────────

CREATE OR REPLACE FUNCTION public.client_app_passkeys(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  RETURN jsonb_build_object('passkeys', (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'id', id, 'name', name, 'backed_up', backed_up,
             'created_at', created_at, 'last_used_at', last_used_at
           ) ORDER BY created_at DESC), '[]'::jsonb)
      FROM client_account_passkeys WHERE account_id = v_account
  ));
END;
$$;

CREATE OR REPLACE FUNCTION public.client_app_delete_passkey(p_secret text, p_passkey_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  DELETE FROM client_account_passkeys WHERE id = p_passkey_id AND account_id = v_account;
END;
$$;

-- Déconnexion du dernier téléphone : le compte n'est supprimé que si plus rien
-- ne permet de le retrouver (ni code de secours, ni clé d'accès)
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
     AND (SELECT recovery_code_hash IS NULL FROM client_accounts WHERE id = v_account)
     AND NOT EXISTS (SELECT 1 FROM client_account_passkeys WHERE account_id = v_account) THEN
    PERFORM public._client_app_log_account_deleted(v_account);
    DELETE FROM client_accounts WHERE id = v_account;
    v_deleted := true;
  END IF;

  RETURN jsonb_build_object('remaining_devices', v_remaining, 'account_deleted', v_deleted);
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_app_join_account(text, text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_passkeys(text)                      TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_delete_passkey(text, uuid)          TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_sign_out(text)                      TO anon, authenticated, service_role;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
