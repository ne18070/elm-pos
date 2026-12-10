-- ============================================================================
-- Migration 199 : compte client ELM global (plusieurs téléphones, liaisons
-- conservées)
--
-- Jusqu'ici le « compte client » de l'app ELM Boutique ÉTAIT le téléphone
-- (client_app_devices, migration 178) : changer de téléphone, réinstaller ou
-- effacer les données de l'app faisait tout perdre (liaisons à rescanner dans
-- chaque boutique, « Mon espace » vide).
--
--   client_accounts       l'identité du client : nom, numéro déclaré, code de
--                         secours et code de transfert (stockés hachés)
--   client_app_devices    un téléphone (secret de l'app) RATTACHÉ à un compte ;
--                         garde son jeton FCM et son code client du comptoir
--   client_app_links      liaisons du COMPTE (plus du téléphone). Délier ne
--                         supprime plus : unlinked_at est rempli, et une
--                         nouvelle liaison au même (boutique, numéro) réactive
--                         la même ligne. device_id = téléphone qui a été scanné
--                         ou a accepté l'invitation (notification « App liée »)
--   client_app_muted_orders  ordres retirés de « Mes suivis », par compte
--   client_account_items  ce que « Mon espace » gardait seulement sur le
--                         téléphone (commandes passées dans l'app, suivis
--                         ouverts par lien, rendez-vous) : retrouvé sur un
--                         nouveau téléphone
--
-- RÉCUPÉRER LE COMPTE SUR UN AUTRE TÉLÉPHONE (client_app_join_account) :
--   · code de TRANSFERT (8 caractères, 10 min, usage unique), affiché par un
--     téléphone déjà connecté — le cas courant du changement de téléphone ;
--   · code de SECOURS (16 caractères, permanent jusqu'à régénération), noté par
--     le client — l'ancien téléphone est perdu ou cassé.
-- Volontairement PAS par code d'invitation ni par scan au comptoir : une
-- boutique peut créer une invitation pour n'importe quel numéro et le saisir
-- elle-même. Lier SA boutique ne lui apprend rien qu'elle ne sache déjà ; mais
-- fusionner le compte lui donnerait les achats, suivis et points du client dans
-- TOUTES les autres boutiques. Invitation et scan lient une boutique, jamais plus.
--
-- La boutique garde ses données : délier ne touche ni ses fiches, ni ses
-- commandes, ni ses ordres de travail, ni sa fidélité (rattachés au numéro), et
-- la liaison reste visible (unlinked_at) avec une trace dans activity_logs.
-- Supprimer le compte efface l'identité, les téléphones et les liaisons du
-- client (données personnelles) ; chaque boutique liée en garde une trace dans
-- activity_logs.
--
-- Comptes existants : chaque téléphone devient un compte (même identifiant),
-- ses liaisons, ordres retirés et invitations acceptées y sont rattachés.
-- Rien ne change pour les versions de l'app déjà installées : les RPC gardent
-- leur signature (p_secret identifie le téléphone, donc le compte).
-- ============================================================================

-- ── 1. Comptes ──────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.client_accounts (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  display_name        text        NOT NULL,
  declared_phone      text        NOT NULL,
  -- sha256 du code de secours (16 caractères aléatoires, jamais stocké en clair)
  recovery_code_hash  text        UNIQUE,
  recovery_created_at timestamptz,
  -- sha256 du code de transfert (8 caractères, 10 min, usage unique)
  transfer_code_hash  text        UNIQUE,
  transfer_expires_at timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);

-- Aucune policy : tout passe par les RPC ci-dessous
ALTER TABLE public.client_accounts ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_accounts TO authenticated;
GRANT ALL ON TABLE public.client_accounts TO service_role;

-- ── 2. Téléphones rattachés à un compte ─────────────────────────────────────

ALTER TABLE public.client_app_devices
  ADD COLUMN IF NOT EXISTS account_id uuid REFERENCES public.client_accounts(id) ON DELETE CASCADE;
-- Le profil passe sur le compte : un téléphone ajouté par code de transfert
-- n'en a pas
ALTER TABLE public.client_app_devices ALTER COLUMN display_name   DROP NOT NULL;
ALTER TABLE public.client_app_devices ALTER COLUMN declared_phone DROP NOT NULL;

-- Reprise : un compte par téléphone existant, de même identifiant
INSERT INTO public.client_accounts (id, display_name, declared_phone, created_at)
SELECT d.id, d.display_name, d.declared_phone, d.created_at
  FROM public.client_app_devices d
 WHERE d.account_id IS NULL
   AND d.display_name IS NOT NULL
   AND d.declared_phone IS NOT NULL
ON CONFLICT (id) DO NOTHING;

UPDATE public.client_app_devices
   SET account_id = id
 WHERE account_id IS NULL
   AND EXISTS (SELECT 1 FROM public.client_accounts a WHERE a.id = client_app_devices.id);

-- Téléphone sans profil (ne devrait pas exister) : inutilisable, retiré
DELETE FROM public.client_app_devices WHERE account_id IS NULL;

ALTER TABLE public.client_app_devices ALTER COLUMN account_id SET NOT NULL;

-- Plus de copie du profil sur le téléphone : une seule source (le compte),
-- effacée avec lui
UPDATE public.client_app_devices
   SET display_name = NULL, declared_phone = NULL
 WHERE display_name IS NOT NULL OR declared_phone IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_client_app_devices_account
  ON public.client_app_devices (account_id);

-- ── 3. Liaisons du compte, déliées sans être supprimées ─────────────────────

ALTER TABLE public.client_app_links
  ADD COLUMN IF NOT EXISTS account_id uuid REFERENCES public.client_accounts(id) ON DELETE CASCADE;
ALTER TABLE public.client_app_links
  ADD COLUMN IF NOT EXISTS unlinked_at timestamptz;

UPDATE public.client_app_links l
   SET account_id = d.account_id
  FROM public.client_app_devices d
 WHERE d.id = l.device_id AND l.account_id IS NULL;

ALTER TABLE public.client_app_links ALTER COLUMN account_id SET NOT NULL;

-- Le téléphone d'une liaison peut se déconnecter : la liaison reste au compte
ALTER TABLE public.client_app_links DROP CONSTRAINT IF EXISTS client_app_links_device_id_fkey;
ALTER TABLE public.client_app_links ALTER COLUMN device_id DROP NOT NULL;
ALTER TABLE public.client_app_links
  ADD CONSTRAINT client_app_links_device_id_fkey
  FOREIGN KEY (device_id) REFERENCES public.client_app_devices(id) ON DELETE SET NULL;

ALTER TABLE public.client_app_links
  DROP CONSTRAINT IF EXISTS client_app_links_device_id_business_id_phone_normalized_key;
ALTER TABLE public.client_app_links
  DROP CONSTRAINT IF EXISTS client_app_links_account_business_phone_key;
ALTER TABLE public.client_app_links
  ADD CONSTRAINT client_app_links_account_business_phone_key
  UNIQUE (account_id, business_id, phone_normalized);

CREATE INDEX IF NOT EXISTS idx_client_app_links_account_active
  ON public.client_app_links (account_id) WHERE unlinked_at IS NULL;

-- ── 4. Ordres retirés de « Mes suivis » : par compte ────────────────────────

ALTER TABLE public.client_app_muted_orders
  ADD COLUMN IF NOT EXISTS account_id uuid REFERENCES public.client_accounts(id) ON DELETE CASCADE;

UPDATE public.client_app_muted_orders m
   SET account_id = d.account_id
  FROM public.client_app_devices d
 WHERE d.id = m.device_id AND m.account_id IS NULL;

DELETE FROM public.client_app_muted_orders WHERE account_id IS NULL;
ALTER TABLE public.client_app_muted_orders ALTER COLUMN account_id SET NOT NULL;

ALTER TABLE public.client_app_muted_orders DROP CONSTRAINT IF EXISTS client_app_muted_orders_pkey;
-- Reprise : deux téléphones d'un même compte ne peuvent pas encore exister,
-- aucun doublon (compte, ordre)
ALTER TABLE public.client_app_muted_orders ADD PRIMARY KEY (account_id, service_order_id);

ALTER TABLE public.client_app_muted_orders DROP CONSTRAINT IF EXISTS client_app_muted_orders_device_id_fkey;
ALTER TABLE public.client_app_muted_orders ALTER COLUMN device_id DROP NOT NULL;
ALTER TABLE public.client_app_muted_orders
  ADD CONSTRAINT client_app_muted_orders_device_id_fkey
  FOREIGN KEY (device_id) REFERENCES public.client_app_devices(id) ON DELETE SET NULL;

-- ── 5. Invitations : acceptées par un compte ────────────────────────────────

ALTER TABLE public.client_app_invites
  ADD COLUMN IF NOT EXISTS used_by_account uuid REFERENCES public.client_accounts(id) ON DELETE SET NULL;

UPDATE public.client_app_invites i
   SET used_by_account = d.account_id
  FROM public.client_app_devices d
 WHERE d.id = i.used_by_device AND i.used_by_account IS NULL;

-- ── 6. « Mon espace » sur le serveur ────────────────────────────────────────
-- Jetons que le téléphone gardait seuls (LocalStore) : commande passée dans
-- l'app (orders.payment_token), suivi ouvert par lien (client_tracking_tokens),
-- rendez-vous (appointments.token). meta : affichage hors ligne fourni par
-- l'app (nom de la boutique, libellé…), jamais lu par le serveur.
CREATE TABLE IF NOT EXISTS public.client_account_items (
  account_id uuid        NOT NULL REFERENCES public.client_accounts(id) ON DELETE CASCADE,
  kind       text        NOT NULL CHECK (kind IN ('order', 'tracking', 'appointment')),
  token      text        NOT NULL,
  meta       jsonb       NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (account_id, kind, token)
);

ALTER TABLE public.client_account_items ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_account_items TO authenticated;
GRANT ALL ON TABLE public.client_account_items TO service_role;

-- ── 7. Helpers internes ─────────────────────────────────────────────────────

-- Compte du téléphone (exception no_data_found si le téléphone est inconnu,
-- comme _client_app_device_id : l'app recrée alors le compte)
CREATE OR REPLACE FUNCTION public._client_app_account_id(p_secret text)
RETURNS uuid
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT account_id FROM client_app_devices WHERE id = public._client_app_device_id(p_secret);
$$;

-- Code aléatoire sans 0/O ni 1/I/L : se dicte et se tape sans ambiguïté
CREATE OR REPLACE FUNCTION public._client_app_random_code(p_length int)
RETURNS text
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  v_alpha text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_bytes bytea := extensions.gen_random_bytes(p_length);
  v_code  text := '';
BEGIN
  FOR i IN 0..p_length - 1 LOOP
    v_code := v_code || substr(v_alpha, (get_byte(v_bytes, i) % length(v_alpha)) + 1, 1);
  END LOOP;
  RETURN v_code;
END;
$$;

-- Hachage d'un code saisi (majuscules, sans tiret ni espace)
CREATE OR REPLACE FUNCTION public._client_app_code_hash(p_code text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT encode(extensions.digest(public._client_app_invite_code(p_code), 'sha256'), 'hex');
$$;

-- Fusionne un compte dans un autre (téléphone qui rejoint un compte alors qu'il
-- en avait déjà un, en général vide). Liaisons en double : une seule ligne, la
-- plus ancienne date de liaison (couverture la plus large), active si l'une
-- des deux l'était.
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

  UPDATE client_app_invites SET used_by_account = p_into WHERE used_by_account = p_from;
  UPDATE client_app_devices SET account_id = p_into WHERE account_id = p_from;

  DELETE FROM client_accounts WHERE id = p_from;
END;
$$;

REVOKE ALL ON FUNCTION public._client_app_account_id(text)              FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_random_code(int)              FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_code_hash(text)               FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_merge_accounts(uuid, uuid)    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_app_account_id(text)           TO service_role;
GRANT EXECUTE ON FUNCTION public._client_app_random_code(int)           TO service_role;
GRANT EXECUTE ON FUNCTION public._client_app_code_hash(text)            TO service_role;
GRANT EXECUTE ON FUNCTION public._client_app_merge_accounts(uuid, uuid) TO service_role;

-- ── 8. RPC côté client (app, rôle anon) : compte et téléphones ─────────────

-- Crée le compte (premier usage de ce téléphone) ou met à jour son profil.
-- p_fcm_token NULL = inchangé. Nouveau numéro : les liaisons vérifiées pour
-- l'ancien sont déliées (pas supprimées) ; chaque boutique devra revérifier.
-- p_create = false : l'app croit avoir déjà un compte (mise à jour du profil ou
-- du jeton). Téléphone inconnu → no_data_found (hint signed_out) au lieu d'un
-- nouveau compte vide : il a été déconnecté (récupération du compte sur un autre
-- téléphone, compte supprimé ailleurs) et l'app doit le dire au client. Les
-- versions de l'app qui n'envoient pas p_create gardent l'ancien comportement.
DROP FUNCTION IF EXISTS public.client_app_register(text, text, text, text, text);

CREATE OR REPLACE FUNCTION public.client_app_register(
  p_secret    text,
  p_name      text,
  p_phone     text,
  p_fcm_token text    DEFAULT NULL,
  p_platform  text    DEFAULT NULL,
  p_create    boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_hash      text := public._client_app_secret_hash(p_secret);
  v_ip        text := public._request_client_ip();
  v_name      text := trim(coalesce(p_name, ''));
  v_device    uuid;
  v_account   uuid;
  v_old_phone text;
  v_removed   int := 0;
BEGIN
  -- Deux appels simultanés du même téléphone ne créent pas deux comptes
  PERFORM pg_advisory_xact_lock(hashtext('client_app_device:' || v_hash));

  SELECT id, account_id INTO v_device, v_account
    FROM client_app_devices WHERE secret_hash = v_hash;

  IF v_device IS NULL AND NOT coalesce(p_create, true) THEN
    RAISE EXCEPTION 'Ce téléphone n''est plus connecté à votre compte client.'
      USING ERRCODE = 'no_data_found', HINT = 'signed_out';
  END IF;

  -- Seules les créations de compte comptent : les mises à jour (jeton FCM au
  -- lancement…) passeraient sinon la limite derrière l'IP partagée d'un opérateur
  IF v_device IS NULL AND v_ip IS NOT NULL
     AND NOT public.check_rate_limit('client_app_register_ip:' || v_ip, 30, 600) THEN
    RAISE EXCEPTION 'Trop de tentatives. Réessayez dans quelques minutes.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF length(v_name) NOT BETWEEN 2 AND 80 THEN
    RAISE EXCEPTION 'Indiquez votre nom (2 caractères minimum).';
  END IF;
  IF length(coalesce(public.normalize_phone(p_phone), '')) < 8 THEN
    RAISE EXCEPTION 'Numéro de téléphone invalide.';
  END IF;
  IF p_platform IS NOT NULL AND p_platform NOT IN ('android', 'ios') THEN
    RAISE EXCEPTION 'Plateforme invalide';
  END IF;

  IF v_device IS NULL THEN
    INSERT INTO client_accounts (display_name, declared_phone)
    VALUES (v_name, trim(p_phone))
    RETURNING id INTO v_account;

    INSERT INTO client_app_devices (secret_hash, account_id, fcm_token, platform)
    VALUES (v_hash, v_account, nullif(p_fcm_token, ''), p_platform)
    RETURNING id INTO v_device;
  ELSE
    SELECT declared_phone INTO v_old_phone
      FROM client_accounts WHERE id = v_account FOR UPDATE;

    UPDATE client_accounts
       SET display_name = v_name, declared_phone = trim(p_phone), updated_at = now()
     WHERE id = v_account;

    UPDATE client_app_devices
       SET fcm_token    = coalesce(nullif(p_fcm_token, ''), fcm_token),
           platform     = coalesce(p_platform, platform),
           last_seen_at = now()
     WHERE id = v_device;
  END IF;

  -- Même jeton FCM sur un autre téléphone enregistré : en pratique ce téléphone,
  -- réinstallé ou dont les données ont été effacées (secret perdu). L'ancien
  -- enregistrement perd le jeton, sinon ce téléphone recevrait encore ses push
  -- sans moyen de les couper. Rien n'est supprimé : l'appel est anonyme.
  IF nullif(p_fcm_token, '') IS NOT NULL THEN
    UPDATE client_app_devices SET fcm_token = NULL
     WHERE fcm_token = p_fcm_token AND id <> v_device;
  END IF;

  IF v_old_phone IS NOT NULL
     AND public.normalize_phone(v_old_phone) IS DISTINCT FROM public.normalize_phone(p_phone) THEN
    UPDATE client_app_links SET unlinked_at = now()
     WHERE account_id = v_account AND unlinked_at IS NULL;
    GET DIAGNOSTICS v_removed = ROW_COUNT;
  END IF;

  RETURN jsonb_build_object('device_id', v_device, 'account_id', v_account,
                            'links_removed', v_removed);
END;
$$;

-- Nouveau code de secours (remplace le précédent), affiché UNE fois : seul
-- son hachage est gardé. Le client le note pour retrouver son compte si ce
-- téléphone est perdu.
CREATE OR REPLACE FUNCTION public.client_app_recovery_code(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_code    text;
BEGIN
  LOOP
    v_code := public._client_app_random_code(16);
    BEGIN
      UPDATE client_accounts
         SET recovery_code_hash = public._client_app_code_hash(v_code),
             recovery_created_at = now(), updated_at = now()
       WHERE id = v_account;
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      -- Collision (rarissime) : nouveau tirage
    END;
  END LOOP;

  RETURN jsonb_build_object(
    'code', v_code,
    'display', substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-'
               || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4)
  );
END;
$$;

-- Code de transfert vers un nouveau téléphone : 10 minutes, usage unique,
-- remplace le précédent.
CREATE OR REPLACE FUNCTION public.client_app_transfer_code(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_code    text;
BEGIN
  LOOP
    v_code := public._client_app_random_code(8);
    BEGIN
      UPDATE client_accounts
         SET transfer_code_hash = public._client_app_code_hash(v_code),
             transfer_expires_at = now() + INTERVAL '10 minutes'
       WHERE id = v_account;
      EXIT;
    EXCEPTION WHEN unique_violation THEN
    END;
  END LOOP;

  -- Durée restante plutôt qu'une date : l'horloge du téléphone peut être décalée
  RETURN jsonb_build_object(
    'code', v_code,
    'display', substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4),
    'ttl_seconds', 600
  );
END;
$$;

-- Ce téléphone rejoint un compte existant, avec un code de transfert ou de
-- secours. Le téléphone peut être neuf (pas encore enregistré) ou avoir déjà
-- son propre compte : s'il en était le seul téléphone, ce compte est fusionné
-- (liaisons, suivis, « Mon espace »), sinon le téléphone est seulement déplacé.
-- Échecs RENVOYÉS ({error, message}), pas levés : une exception annulerait
-- l'incrément du compteur anti force brute.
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
  v_target    client_accounts;
  v_device    uuid;
  v_old       uuid;
  v_merged    boolean := false;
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
  SELECT * INTO v_target FROM client_accounts
   WHERE recovery_code_hash = v_code_hash
      OR (transfer_code_hash = v_code_hash AND transfer_expires_at > now())
   LIMIT 1
   FOR UPDATE;
  IF v_target.id IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_code',
      'message', 'Code inconnu ou expiré. Affichez un nouveau code de transfert sur votre ancien téléphone, ou saisissez votre code de secours.');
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

  -- Code de transfert à usage unique (le code de secours reste valable)
  UPDATE client_accounts
     SET transfer_code_hash = NULL, transfer_expires_at = NULL
   WHERE id = v_target.id AND transfer_code_hash = v_code_hash;

  RETURN jsonb_build_object(
    'account_id', v_target.id,
    'device_id',  v_device,
    'merged',     v_merged,
    'profile',    jsonb_build_object('name', v_target.display_name, 'phone', v_target.declared_phone)
  );
END;
$$;

-- Déconnecte CE téléphone : il quitte le compte (jeton FCM, code client), le
-- compte et ses liaisons restent pour les autres téléphones et le code de
-- secours. Dernier téléphone d'un compte SANS code de secours : plus personne
-- ne pourrait le retrouver, il est supprimé (account_deleted). L'app prévient
-- avant d'appeler.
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
     AND (SELECT recovery_code_hash IS NULL FROM client_accounts WHERE id = v_account) THEN
    PERFORM public._client_app_log_account_deleted(v_account);
    DELETE FROM client_accounts WHERE id = v_account;
    v_deleted := true;
  END IF;

  RETURN jsonb_build_object('remaining_devices', v_remaining, 'account_deleted', v_deleted);
END;
$$;

-- Trace dans chaque boutique encore liée : le client a supprimé son compte
-- (la boutique ne voit plus la liaison, mais sait ce qu'elle est devenue)
CREATE OR REPLACE FUNCTION public._client_app_log_account_deleted(p_account uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  SELECT l.business_id, NULL, 'client_app.account_deleted', 'client_app_link', l.id,
         jsonb_build_object('phone', l.phone_normalized, 'source', 'elm_boutique_app')
    FROM client_app_links l
   WHERE l.account_id = p_account AND l.unlinked_at IS NULL;
$$;

REVOKE ALL ON FUNCTION public._client_app_log_account_deleted(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_app_log_account_deleted(uuid) TO service_role;

-- Suppression du compte client (exigence App Store 5.1.1(v)) : identité, tous
-- les téléphones, liaisons, ordres retirés, « Mon espace » (cascade). Les
-- boutiques gardent leurs propres données et une trace dans activity_logs.
CREATE OR REPLACE FUNCTION public.client_app_delete(p_secret text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid;
BEGIN
  SELECT account_id INTO v_account
    FROM client_app_devices WHERE secret_hash = public._client_app_secret_hash(p_secret);
  IF v_account IS NULL THEN
    RETURN;
  END IF;
  PERFORM public._client_app_log_account_deleted(v_account);
  DELETE FROM client_accounts WHERE id = v_account;
END;
$$;

-- ── 9. RPC côté client : liaisons, suivis ───────────────────────────────────

-- Profil, boutiques liées (actives) et ordres de travail du compte. Chaque
-- ordre reçoit un jeton de suivi (créé au besoin) : l'app réutilise l'écran
-- /track. known_tokens : tous les jetons de l'ordre, pour que l'app reconnaisse
-- un ordre qu'elle suit déjà sous un autre jeton.
CREATE OR REPLACE FUNCTION public.client_app_overview(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account   uuid := public._client_app_account_id(p_secret);
  v_profile   jsonb;
  v_links     jsonb;
  v_ids       uuid[];
  v_truncated boolean;
  v_orders    jsonb;
BEGIN
  SELECT jsonb_build_object(
           'name', a.display_name,
           'phone', a.declared_phone,
           'has_recovery_code', a.recovery_code_hash IS NOT NULL,
           'devices', (SELECT count(*) FROM client_app_devices d WHERE d.account_id = a.id)
         )
    INTO v_profile FROM client_accounts a WHERE a.id = v_account;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', l.id, 'business_id', b.id, 'business_name', b.name,
           'logo_url', b.logo_url, 'phone', l.phone_normalized, 'created_at', l.created_at
         ) ORDER BY l.created_at DESC), '[]'::jsonb)
    INTO v_links
    FROM client_app_links l JOIN businesses b ON b.id = l.business_id
   WHERE l.account_id = v_account AND l.unlinked_at IS NULL;

  -- 50 ordres des boutiques liées : les ouverts d'abord (jamais évincés par
  -- l'historique), puis les plus récents. truncated : il y en avait davantage,
  -- l'app ne doit alors pas retirer de « Mes suivis » ceux qui manquent.
  SELECT coalesce(array_agg(o.id ORDER BY o.created_at DESC) FILTER (WHERE o.rn <= 50), '{}'),
         count(*) > 50
    INTO v_ids, v_truncated
    FROM (
      SELECT d.id, d.created_at,
             row_number() OVER (ORDER BY d.is_open DESC, d.created_at DESC) AS rn
        FROM (
        SELECT DISTINCT ON (so.id) so.id, so.created_at,
               so.status IN ('attente', 'en_cours', 'pause', 'termine') AS is_open
          FROM client_app_links l
          JOIN service_orders so
            ON so.business_id = l.business_id
           AND public.normalize_phone(so.client_phone) = l.phone_normalized
         WHERE l.account_id = v_account
           AND l.unlinked_at IS NULL
           AND NOT EXISTS (SELECT 1 FROM client_app_muted_orders m
                            WHERE m.account_id = v_account AND m.service_order_id = so.id)
           AND public._client_app_link_covers(so.status, so.created_at,
                                              greatest(so.paid_at, so.finished_at, so.cancelled_at), l.created_at)
         ORDER BY so.id
      ) d
      ORDER BY rn
      LIMIT 51
    ) o;

  -- Jeton de suivi des ordres qui n'en ont pas de valide, en une insertion.
  -- Mêmes verrous que _ensure_tracking_token, pris dans un ordre stable.
  PERFORM pg_advisory_xact_lock(hashtext('tracking_token:' || ids.id::text))
     FROM unnest(v_ids) AS ids(id)
    ORDER BY ids.id;
  INSERT INTO client_tracking_tokens (service_order_id, client_phone, expires_at, auto_created)
  SELECT so.id, so.client_phone, now() + INTERVAL '90 days', true
    FROM service_orders so
   WHERE so.id = ANY (v_ids)
     AND NOT EXISTS (SELECT 1 FROM client_tracking_tokens t
                      WHERE t.service_order_id = so.id AND t.expires_at > now());

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', so.id, 'order_number', so.order_number, 'status', so.status,
           'subject', coalesce(so.subject_info, so.subject_ref),
           'business_name', b.name, 'created_at', so.created_at,
           'tracking_token', tok.token,
           'known_tokens', coalesce(known.tokens, '[]'::jsonb)
         ) ORDER BY ids.ord), '[]'::jsonb)
    INTO v_orders
    FROM unnest(v_ids) WITH ORDINALITY AS ids(id, ord)
    JOIN service_orders so ON so.id = ids.id
    JOIN businesses b ON b.id = so.business_id
    CROSS JOIN LATERAL (
      SELECT t.token FROM client_tracking_tokens t
       WHERE t.service_order_id = so.id AND t.expires_at > now()
       ORDER BY t.created_at DESC LIMIT 1
    ) tok
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(t.token) AS tokens FROM client_tracking_tokens t
       WHERE t.service_order_id = so.id
    ) known ON true;

  RETURN jsonb_build_object('profile', v_profile, 'links', v_links, 'orders', v_orders,
                            'truncated', v_truncated);
END;
$$;

-- Identifiants des boutiques liées (actives) : sondé pendant que le code est
-- affiché. code_used : le code de CE téléphone a servi et n'est plus valable.
CREATE OR REPLACE FUNCTION public.client_app_link_ids(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device  uuid := public._client_app_device_id(p_secret);
  v_account uuid := (SELECT account_id FROM client_app_devices WHERE id = v_device);
BEGIN
  RETURN jsonb_build_object(
    'ids', (
      SELECT coalesce(jsonb_agg(l.id ORDER BY l.created_at DESC), '[]'::jsonb)
        FROM client_app_links l
       WHERE l.account_id = v_account AND l.unlinked_at IS NULL
    ),
    'code_used', (SELECT pairing_code IS NULL FROM client_app_devices WHERE id = v_device)
  );
END;
$$;

-- Le client délie une boutique : plus d'ordres ni de push de sa part. La
-- liaison n'est PAS supprimée (unlinked_at) : la boutique garde la trace, et
-- une nouvelle vérification (scan, invitation) la réactive. Les jetons de
-- suivi de la boutique sont renvoyés ; l'app retire ceux ajoutés par la synchro.
CREATE OR REPLACE FUNCTION public.client_app_unlink(p_secret text, p_link_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_link    client_app_links;
  v_tokens  text[];
BEGIN
  UPDATE client_app_links SET unlinked_at = now()
   WHERE id = p_link_id AND account_id = v_account AND unlinked_at IS NULL
  RETURNING * INTO v_link;
  IF v_link.id IS NULL THEN
    RETURN jsonb_build_object('tracking_tokens', '[]'::jsonb);
  END IF;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_link.business_id, NULL, 'client_app.unlinked', 'client_app_link', v_link.id,
          jsonb_build_object('client_name', (SELECT display_name FROM client_accounts WHERE id = v_account),
                             'phone', v_link.phone_normalized, 'source', 'elm_boutique_app'));

  SELECT coalesce(array_agg(t.token), '{}') INTO v_tokens
    FROM service_orders so
    JOIN client_tracking_tokens t ON t.service_order_id = so.id
   WHERE so.business_id = v_link.business_id
     AND public.normalize_phone(so.client_phone) = v_link.phone_normalized;

  RETURN jsonb_build_object('tracking_tokens', to_jsonb(v_tokens));
END;
$$;

-- Le client retire un ordre de « Mes suivis » : plus synchronisé ni notifié
-- sur AUCUN téléphone du compte.
CREATE OR REPLACE FUNCTION public.client_app_forget_order(p_secret text, p_tracking_token text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device  uuid := public._client_app_device_id(p_secret);
  v_account uuid := (SELECT account_id FROM client_app_devices WHERE id = v_device);
  v_order   uuid;
BEGIN
  SELECT service_order_id INTO v_order FROM client_tracking_tokens WHERE token = p_tracking_token;
  IF v_order IS NULL THEN
    RETURN;
  END IF;
  INSERT INTO client_app_muted_orders (account_id, device_id, service_order_id)
  VALUES (v_account, v_device, v_order)
  ON CONFLICT DO NOTHING;

  DELETE FROM client_push_devices pd
   USING client_tracking_tokens t, client_app_devices d
   WHERE t.service_order_id = v_order
     AND pd.tracking_token = t.token
     AND d.account_id = v_account
     AND d.fcm_token IS NOT NULL
     AND pd.fcm_token = d.fcm_token;
END;
$$;

-- ── 10. « Mon espace » sur le serveur ───────────────────────────────────────

-- Garde un élément de « Mon espace » (ou met à jour son meta). Le jeton doit
-- exister : on ne stocke pas n'importe quoi au nom d'un compte.
CREATE OR REPLACE FUNCTION public.client_app_save_item(
  p_secret text,
  p_kind   text,
  p_token  text,
  p_meta   jsonb DEFAULT '{}'::jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_token   text := trim(coalesce(p_token, ''));
  v_meta    jsonb := coalesce(p_meta, '{}'::jsonb);
  v_uuid    boolean := v_token ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_exists  boolean;
BEGIN
  IF jsonb_typeof(v_meta) <> 'object' OR pg_column_size(v_meta) > 4000 THEN
    RAISE EXCEPTION 'Données d''affichage invalides';
  END IF;
  -- Cast en uuid seulement après le test du format (AND n'est pas forcément
  -- évalué de gauche à droite en SQL). CASE calculé à part : dans un IF,
  -- PL/pgSQL couperait la condition au premier THEN (celui du CASE).
  v_exists := CASE
    WHEN p_kind = 'tracking' THEN EXISTS (
      SELECT 1 FROM client_tracking_tokens WHERE token = v_token)
    WHEN NOT v_uuid THEN false
    WHEN p_kind = 'order' THEN EXISTS (
      SELECT 1 FROM orders WHERE payment_token = v_token::uuid AND source = 'boutique')
    WHEN p_kind = 'appointment' THEN EXISTS (
      SELECT 1 FROM appointments WHERE token = v_token::uuid)
    ELSE false
  END;
  IF NOT v_exists THEN
    RAISE EXCEPTION 'Élément introuvable';
  END IF;

  INSERT INTO client_account_items (account_id, kind, token, meta)
  VALUES (v_account, p_kind, v_token, v_meta)
  ON CONFLICT (account_id, kind, token) DO UPDATE SET meta = EXCLUDED.meta;

  -- Au plus 300 éléments par compte : les plus anciens partent
  DELETE FROM client_account_items i
   WHERE i.account_id = v_account
     AND (i.kind, i.token) IN (
       SELECT kind, token FROM client_account_items
        WHERE account_id = v_account
        ORDER BY created_at DESC
       OFFSET 300
     );
END;
$$;

CREATE OR REPLACE FUNCTION public.client_app_remove_item(p_secret text, p_kind text, p_token text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  -- Résolu une fois (dans le WHERE, la fonction serait appelée par ligne)
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  DELETE FROM client_account_items
   WHERE account_id = v_account
     AND kind = p_kind AND token = trim(coalesce(p_token, ''));
END;
$$;

CREATE OR REPLACE FUNCTION public.client_app_items(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  RETURN jsonb_build_object('items', (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'kind', kind, 'token', token, 'meta', meta, 'created_at', created_at
           ) ORDER BY created_at DESC), '[]'::jsonb)
      FROM client_account_items WHERE account_id = v_account
  ));
END;
$$;

-- ── 11. Achats et fidélité : liaisons actives du compte ─────────────────────

CREATE OR REPLACE FUNCTION public.client_app_purchases(p_secret text, p_limit integer DEFAULT 50)
RETURNS jsonb
LANGUAGE plpgsql
-- Pas STABLE : _client_app_device_id met à jour last_seen_at
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_limit   integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_rows    jsonb;
  v_more    boolean;
BEGIN
  WITH covered AS (
    SELECT DISTINCT ON (o.id)
           o.id, o.business_id, o.created_at, o.status, o.total, o.source,
           o.delivery_type, o.delivery_status, o.payment_token
      FROM client_app_links l
      JOIN orders o
        ON o.business_id = l.business_id
       AND public.normalize_phone(o.customer_phone) = l.phone_normalized
     WHERE l.account_id = v_account
       AND l.unlinked_at IS NULL
       AND public._client_app_link_covers_order(o.status, o.source, o.delivery_status,
                                                o.created_at, o.delivered_at, l.created_at)
     ORDER BY o.id
  ),
  ranked AS (
    SELECT c.*, row_number() OVER (ORDER BY c.created_at DESC) AS rn
      FROM covered c
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id',              r.id,
           'business_id',     r.business_id,
           'business_name',   b.name,
           'logo_url',        b.logo_url,
           'currency',        b.currency,
           'created_at',      r.created_at,
           'status',          r.status,
           'total',           r.total,
           'source',          r.source,
           'delivery_type',   r.delivery_type,
           'delivery_status', r.delivery_status,
           'tracking_token',  CASE WHEN r.source = 'boutique' THEN r.payment_token END,
           'items',           coalesce(items.list, '[]'::jsonb),
           'item_count',      coalesce(items.n, 0)
         ) ORDER BY r.created_at DESC) FILTER (WHERE r.rn <= v_limit), '[]'::jsonb),
         count(*) > v_limit
    INTO v_rows, v_more
    FROM ranked r
    JOIN businesses b ON b.id = r.business_id
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
               'name', oi.name, 'quantity', oi.quantity, 'total', oi.total,
               'product_id', oi.product_id, 'variant_id', oi.variant_id
             ) ORDER BY oi.name) FILTER (WHERE oi.rn <= 20) AS list,
             sum(oi.quantity) AS n
        FROM (
          SELECT x.*, row_number() OVER (ORDER BY x.name) AS rn
            FROM order_items x
           WHERE x.order_id = r.id
        ) oi
    ) items ON true
   WHERE r.rn <= v_limit + 1;

  RETURN jsonb_build_object('orders', v_rows, 'truncated', v_more);
END;
$$;

CREATE OR REPLACE FUNCTION public.client_app_loyalty(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
-- Pas STABLE : _client_app_device_id met à jour last_seen_at
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_cards   jsonb;
BEGIN
  WITH links AS (
    SELECT DISTINCT l.business_id, l.phone_normalized
      FROM client_app_links l
     WHERE l.account_id = v_account AND l.unlinked_at IS NULL
  ),
  -- La caisse tient le solde PAR NOM (create_order, migration 168). Le numéro lié
  -- sert de preuve : il désigne le(s) nom(s) sous lesquels ce client cumule.
  names AS (
    SELECT DISTINCT t.business_id, lower(btrim(t.client_name)) AS client_key
      FROM links k
      JOIN loyalty_transactions t
        ON t.business_id = k.business_id
       AND public.normalize_phone(t.client_phone) = k.phone_normalized
     WHERE nullif(btrim(t.client_name), '') IS NOT NULL
  ),
  tx AS (
    SELECT t.*, n.client_key
      FROM names n
      JOIN loyalty_transactions t
        ON t.business_id = n.business_id
       AND lower(btrim(t.client_name)) = n.client_key
  ),
  per_name AS (
    SELECT business_id, client_key,
           coalesce(sum(CASE
             WHEN type = 'earn' AND (expires_at IS NULL OR expires_at >= current_date) THEN points
             WHEN type <> 'earn' THEN points
             ELSE 0 END), 0)                                         AS balance,
           coalesce(sum(CASE WHEN type = 'earn' THEN points ELSE 0 END), 0) AS earned,
           min(expires_at) FILTER (WHERE type = 'earn' AND expires_at >= current_date) AS next_expiry
      FROM tx
     GROUP BY business_id, client_key
  ),
  balances AS (
    SELECT DISTINCT ON (business_id) business_id, balance, earned, next_expiry
      FROM per_name
     ORDER BY business_id, balance DESC, earned DESC
  ),
  own_tx AS (
    SELECT DISTINCT t.id, t.business_id, t.type, t.points, t.order_amount, t.created_at
      FROM links k
      JOIN loyalty_transactions t
        ON t.business_id = k.business_id
       AND public.normalize_phone(t.client_phone) = k.phone_normalized
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'business_id',   b.id,
           'business_name', b.name,
           'logo_url',      b.logo_url,
           'currency',      b.currency,
           'balance',       greatest(coalesce(bal.balance, 0), 0),
           'total_earned',  coalesce(bal.earned, 0),
           'next_expiry',   bal.next_expiry,
           'earn_per',      c.earn_per,
           'point_value',   c.point_value,
           'min_redeem',    c.min_redeem,
           'recent',        coalesce(recent.list, '[]'::jsonb)
         ) ORDER BY coalesce(bal.balance, 0) DESC, b.name), '[]'::jsonb)
    INTO v_cards
    FROM (SELECT DISTINCT business_id FROM links) k
    JOIN businesses b ON b.id = k.business_id
    JOIN loyalty_config c ON c.business_id = k.business_id AND c.is_active
    LEFT JOIN balances bal ON bal.business_id = k.business_id
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
               'type', x.type, 'points', x.points, 'amount', x.order_amount,
               'created_at', x.created_at
             ) ORDER BY x.created_at DESC) AS list
        FROM (
          SELECT * FROM own_tx WHERE own_tx.business_id = k.business_id
           ORDER BY created_at DESC LIMIT 5
        ) x
    ) recent ON true;

  RETURN jsonb_build_object('cards', v_cards);
END;
$$;

-- ── 12. Invitation acceptée : liaison du COMPTE (jamais une fusion) ────────

CREATE OR REPLACE FUNCTION public.client_app_accept_invite(p_secret text, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device  uuid := public._client_app_device_id(p_secret);
  v_account uuid := (SELECT account_id FROM client_app_devices WHERE id = v_device);
  v_invite  client_app_invites;
  v_link_id uuid;
  v_count   int;
BEGIN
  IF NOT public._client_app_invite_attempt(v_device) THEN
    RETURN jsonb_build_object('error', 'rate_limited',
      'message', 'Trop de tentatives. Réessayez dans quelques minutes.');
  END IF;

  SELECT * INTO v_invite FROM client_app_invites
   WHERE code = public._client_app_invite_code(p_code)
   FOR UPDATE;
  IF v_invite.code IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_code',
      'message', 'Code inconnu. Vérifiez les 8 caractères donnés par la boutique.');
  END IF;
  -- Déjà accepté par CE compte (double toucher, autre téléphone) : rien à refaire
  IF v_invite.used_at IS NOT NULL AND v_invite.used_by_account IS DISTINCT FROM v_account THEN
    RETURN jsonb_build_object('error', 'used_code',
      'message', 'Ce code a déjà été utilisé. Demandez-en un nouveau à la boutique.');
  END IF;
  IF v_invite.used_at IS NULL AND v_invite.expires_at < now() THEN
    RETURN jsonb_build_object('error', 'expired_code',
      'message', 'Ce code a expiré (valable 7 jours). Demandez-en un nouveau à la boutique.');
  END IF;

  INSERT INTO client_app_links (account_id, device_id, business_id, phone_normalized, linked_by)
  VALUES (v_account, v_device, v_invite.business_id, v_invite.phone_normalized, v_invite.created_by)
  ON CONFLICT (account_id, business_id, phone_normalized)
    DO UPDATE SET last_linked_at = now(), unlinked_at = NULL, device_id = EXCLUDED.device_id
  RETURNING id INTO v_link_id;

  IF v_invite.used_at IS NULL THEN
    UPDATE client_app_invites
       SET used_at = now(), used_by_device = v_device, used_by_account = v_account
     WHERE code = v_invite.code;

    INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
    VALUES (v_invite.business_id, NULL, 'client_app.linked', 'client_app_link', v_link_id,
            jsonb_build_object('client_name', (SELECT display_name FROM client_accounts WHERE id = v_account),
                               'phone', v_invite.phone_normalized,
                               'method', 'invite_code', 'source', 'elm_boutique_app'));
  END IF;

  SELECT count(*) INTO v_count FROM service_orders
   WHERE business_id = v_invite.business_id
     AND public.normalize_phone(client_phone) = v_invite.phone_normalized
     AND status IN ('attente', 'en_cours', 'pause', 'termine');

  RETURN jsonb_build_object(
    'link_id', v_link_id,
    'business_id', v_invite.business_id,
    'business_name', (SELECT name FROM businesses WHERE id = v_invite.business_id),
    'open_orders', v_count
  );
END;
$$;

-- ── 13. RPC côté boutique (espace partenaire) ───────────────────────────────

-- Code scanné → client déclaré (compte du téléphone) + ordres ouverts avec son
-- numéro déclaré. Code refusé : {error, message}.
CREATE OR REPLACE FUNCTION public.partner_resolve_client_code(p_business_id uuid, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_res     jsonb;
  v_account client_accounts;
  v_phone   text;
BEGIN
  PERFORM public._assert_client_app_manager(p_business_id);
  v_res := public._client_app_device_by_code(p_code);
  IF v_res ? 'error' THEN
    RETURN v_res;
  END IF;
  SELECT a.* INTO v_account
    FROM client_app_devices d JOIN client_accounts a ON a.id = d.account_id
   WHERE d.id = (v_res->>'device_id')::uuid;
  v_phone := public.normalize_phone(v_account.declared_phone);

  RETURN jsonb_build_object(
    'name',  v_account.display_name,
    'phone', v_account.declared_phone,
    'phone_normalized', v_phone,
    'has_push', EXISTS (SELECT 1 FROM client_app_devices
                         WHERE account_id = v_account.id AND fcm_token IS NOT NULL),
    'linked_phones', (
      SELECT coalesce(jsonb_agg(phone_normalized), '[]'::jsonb)
        FROM client_app_links
       WHERE account_id = v_account.id AND business_id = p_business_id AND unlinked_at IS NULL
    ),
    'orders', public._client_app_order_rows(p_business_id, v_phone, NULL)
  );
END;
$$;

-- Lie le COMPTE du téléphone scanné à (boutique, p_phone) ; réactive une
-- liaison déliée. p_fix_order_ids : ordres dont le numéro est corrigé en
-- p_phone avant la liaison. Le code est à usage unique. La liaison exige
-- TOUJOURS p_identity_checked (numéro déclaré non vérifié, pas d'OTP).
CREATE OR REPLACE FUNCTION public.partner_link_client_app(
  p_business_id      uuid,
  p_code             text,
  p_phone            text,
  p_fix_order_ids    uuid[]  DEFAULT '{}',
  p_identity_checked boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_res     jsonb;
  v_device  client_app_devices;
  v_name    text;
  v_phone   text := public.normalize_phone(p_phone);
  v_link_id uuid;
  v_fixable int := 0;
  v_fixed   int := 0;
  v_count   int;
BEGIN
  PERFORM public._assert_client_app_manager(p_business_id);

  -- Vérifié AVANT le code : une exception levée après sa vérification
  -- annulerait l'incrément du compteur anti force brute
  IF length(coalesce(v_phone, '')) < 8 THEN
    RAISE EXCEPTION 'Numéro de téléphone invalide.';
  END IF;

  v_res := public._client_app_device_by_code(p_code);
  IF v_res ? 'error' THEN
    RETURN v_res;
  END IF;
  SELECT * INTO v_device FROM client_app_devices WHERE id = (v_res->>'device_id')::uuid;
  SELECT display_name INTO v_name FROM client_accounts WHERE id = v_device.account_id;

  -- Avant toute écriture (correction d'ordre comprise)
  IF NOT coalesce(p_identity_checked, false) THEN
    RETURN jsonb_build_object('error', 'identity_required',
      'message', 'Confirmez avoir vérifié l''identité du client avant de lier son app.');
  END IF;

  IF coalesce(array_length(p_fix_order_ids, 1), 0) > 0 THEN
    SELECT count(*) INTO v_fixable FROM service_orders
     WHERE business_id = p_business_id
       AND id = ANY (p_fix_order_ids)
       AND status IN ('attente', 'en_cours', 'pause', 'termine');
  END IF;

  IF v_fixable > 0 THEN
    UPDATE service_orders
       SET client_phone = trim(p_phone)
     WHERE business_id = p_business_id
       AND id = ANY (p_fix_order_ids)
       AND status IN ('attente', 'en_cours', 'pause', 'termine');
    GET DIAGNOSTICS v_fixed = ROW_COUNT;
  END IF;

  INSERT INTO client_app_links (account_id, device_id, business_id, phone_normalized, linked_by)
  VALUES (v_device.account_id, v_device.id, p_business_id, v_phone, auth.uid())
  ON CONFLICT (account_id, business_id, phone_normalized)
    DO UPDATE SET linked_by = EXCLUDED.linked_by, last_linked_at = now(),
                  unlinked_at = NULL, device_id = EXCLUDED.device_id
  RETURNING id INTO v_link_id;

  UPDATE client_app_devices SET pairing_code = NULL, pairing_expires_at = NULL WHERE id = v_device.id;

  SELECT count(*) INTO v_count FROM service_orders
   WHERE business_id = p_business_id
     AND public.normalize_phone(client_phone) = v_phone
     AND status IN ('attente', 'en_cours', 'pause', 'termine');

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (p_business_id, auth.uid(), 'client_app.linked', 'client_app_link', v_link_id,
          jsonb_build_object('client_name', v_name, 'phone', v_phone,
                             'fixed_orders', v_fixed, 'source', 'elm_boutique_app',
                             'identity_checked', coalesce(p_identity_checked, false)));

  RETURN jsonb_build_object(
    'link_id', v_link_id,
    'has_push', EXISTS (SELECT 1 FROM client_app_devices
                         WHERE account_id = v_device.account_id AND fcm_token IS NOT NULL),
    'open_orders', v_count,
    'fixed_orders', v_fixed
  );
END;
$$;

-- ── 14. Notifications : tous les téléphones du compte, liaisons actives ────

CREATE OR REPLACE FUNCTION public.client_app_push_targets(p_service_order_id uuid)
RETURNS TABLE (device_id uuid, fcm_token text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT d.id, d.fcm_token
    FROM service_orders so
    JOIN client_app_links l
      ON l.business_id = so.business_id
     AND l.phone_normalized = public.normalize_phone(so.client_phone)
     AND l.unlinked_at IS NULL
    JOIN client_app_devices d ON d.account_id = l.account_id
   WHERE so.id = p_service_order_id
     AND d.fcm_token IS NOT NULL
     AND public._client_app_link_covers(so.status, so.created_at,
                                        greatest(so.paid_at, so.finished_at, so.cancelled_at), l.created_at)
     AND NOT EXISTS (SELECT 1 FROM client_app_muted_orders m
                      WHERE m.account_id = l.account_id AND m.service_order_id = so.id);
$$;

CREATE OR REPLACE FUNCTION public.client_app_order_push_targets(p_order_id uuid)
RETURNS TABLE (device_id uuid, fcm_token text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT d.id, d.fcm_token
    FROM orders o
    JOIN client_app_links l
      ON l.business_id = o.business_id
     AND l.phone_normalized = public.normalize_phone(o.customer_phone)
     AND l.unlinked_at IS NULL
    JOIN client_app_devices d ON d.account_id = l.account_id
   WHERE o.id = p_order_id
     AND d.fcm_token IS NOT NULL
     AND public._client_app_link_covers_order(o.status, o.source, o.delivery_status,
                                              o.created_at, o.delivered_at, l.created_at);
$$;

REVOKE ALL ON FUNCTION public.client_app_push_targets(uuid)       FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.client_app_order_push_targets(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.client_app_push_targets(uuid)       TO service_role;
GRANT EXECUTE ON FUNCTION public.client_app_order_push_targets(uuid) TO service_role;

-- Triggers : rien à envoyer si la seule liaison est déliée
CREATE OR REPLACE FUNCTION public._notify_client_app_new_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM client_app_links l
     WHERE l.business_id = NEW.business_id
       AND l.phone_normalized = public.normalize_phone(NEW.client_phone)
       AND l.unlinked_at IS NULL
  ) THEN
    RETURN NEW;
  END IF;

  BEGIN
    SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
    SELECT decrypted_secret INTO v_secret
      FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
    IF v_url IS NULL OR v_secret IS NULL THEN
      RETURN NEW;
    END IF;
    PERFORM net.http_post(
      url     := v_url,
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
      body    := jsonb_build_object('serviceOrderId', NEW.id, 'event', 'created')
    );
  EXCEPTION WHEN OTHERS THEN
    -- Une notification ne doit jamais empêcher la création d'un ordre
    RAISE WARNING 'Notification « Ordre enregistré » ignorée : %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public._notify_client_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  -- Personne à prévenir : on n'appelle pas le serveur
  IF NOT EXISTS (SELECT 1 FROM client_order_push_devices WHERE order_id = NEW.id)
     AND NOT (
       NEW.customer_phone IS NOT NULL AND EXISTS (
         SELECT 1 FROM client_app_links l
          WHERE l.business_id = NEW.business_id
            AND l.phone_normalized = public.normalize_phone(NEW.customer_phone)
            AND l.unlinked_at IS NULL
       )
     ) THEN
    RETURN NEW;
  END IF;

  BEGIN
    SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
    SELECT decrypted_secret INTO v_secret
      FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
    IF v_url IS NULL OR v_secret IS NULL THEN
      RETURN NEW;
    END IF;
    PERFORM net.http_post(
      url     := regexp_replace(v_url, '/notify/?$', '/order-notify'),
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
      body    := jsonb_build_object('orderId', NEW.id)
    );
  EXCEPTION WHEN OTHERS THEN
    -- Une notification ne doit jamais empêcher un encaissement ou une remise
    RAISE WARNING 'Notification de commande ignorée : %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._notify_client_app_new_order() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._notify_client_order()         FROM PUBLIC, anon, authenticated;

-- ── 15. Déconnexion : ce téléphone ne reçoit plus rien ─────────────────────
-- Abonnements par jeton (suivis ouverts par lien, commandes passées dans
-- l'app, rendez-vous) de ce jeton FCM. Connaître le jeton FCM = être ce
-- téléphone (comme unregister_push_device). Une reconnexion les réabonne.
CREATE OR REPLACE FUNCTION public.client_push_forget_device(p_fcm_token text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF length(coalesce(p_fcm_token, '')) < 20 THEN
    RETURN;
  END IF;
  DELETE FROM client_push_devices       WHERE fcm_token = p_fcm_token;
  DELETE FROM client_order_push_devices WHERE fcm_token = p_fcm_token;
  DELETE FROM appointment_push_devices  WHERE fcm_token = p_fcm_token;
END;
$$;

-- ── 16. Droits des RPC ──────────────────────────────────────────────────────

GRANT EXECUTE ON FUNCTION public.client_push_forget_device(text)                        TO anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.client_app_register(text, text, text, text, text, boolean) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_recovery_code(text)                         TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_transfer_code(text)                         TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_join_account(text, text, text, text)        TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_sign_out(text)                              TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_delete(text)                                TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_overview(text)                              TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_link_ids(text)                              TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_unlink(text, uuid)                          TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_forget_order(text, text)                    TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_save_item(text, text, text, jsonb)          TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_remove_item(text, text, text)               TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_items(text)                                 TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_purchases(text, integer)                    TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_loyalty(text)                               TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_accept_invite(text, text)                   TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.partner_resolve_client_code(uuid, text)                TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.partner_link_client_app(uuid, text, text, uuid[], boolean) TO authenticated, service_role;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
