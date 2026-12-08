-- ============================================================================
-- Migration 191 : lier l'app d'un client À DISTANCE, SANS AUCUN LIEN
--
-- Beaucoup de clients n'ouvrent plus les liens (arnaques), et un lien habitue
-- les gens à toucher des liens : un faux (domaine ressemblant) mène à une fausse
-- page de connexion ou de paiement. Rien ici ne passe donc par un lien : tout
-- se fait avec des CODES saisis dans l'app ELM Boutique.
--
-- 1. Client → boutique : PAS de nouveau mécanisme. La boutique APPELLE ELLE-MÊME
--    le numéro de l'ordre ; le client lui dicte son code (« Mon code client »,
--    QR de la migration 178, 10 min) ; elle le saisit à la main. Un arnaqueur
--    ne répond pas sur le numéro du vrai client. (L'espace partenaire le dit.)
--
-- 2. Boutique → client : CODE D'INVITATION de 8 caractères, lié à (boutique,
--    numéro), 7 jours, usage unique. Envoyé au numéro du client (WhatsApp, SMS,
--    ou dicté), sans lien : le client le saisit dans « Mon code client › J'ai
--    un code boutique ». Un faux message n'a rien à toucher. Essais limités par
--    téléphone et par IP (force brute).
--
-- Une version précédente de cette migration ajoutait un « code à partager » de
-- 24 h et des liens /lier/… : si elle a été appliquée, tout est retiré ici et
-- les fonctions de la migration 178 sont rétablies.
-- ============================================================================

-- ── Retrait de la version avec liens (sans effet si elle n'a pas été appliquée)

DROP FUNCTION IF EXISTS public.client_app_share_code(text);
DROP FUNCTION IF EXISTS public._client_app_new_code();
DROP FUNCTION IF EXISTS public.client_app_invite_info(text);
DROP FUNCTION IF EXISTS public.client_app_accept_invite(text, text);
DROP FUNCTION IF EXISTS public.partner_create_client_invite(uuid, text, text);
-- Ancienne table (jeton de lien en clé) seulement : rejouer ce fichier ne perd
-- aucun code d'invitation
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'client_app_invites'
                AND column_name = 'token') THEN
    DROP TABLE public.client_app_invites;
  END IF;
END $$;
ALTER TABLE public.client_app_devices
  DROP COLUMN IF EXISTS share_code,
  DROP COLUMN IF EXISTS share_expires_at;

-- Fonctions de la migration 178, à l'identique

CREATE OR REPLACE FUNCTION public._client_app_device_by_code(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code    text := upper(regexp_replace(coalesce(p_code, ''), '^elm-client:', '', 'i'));
  v_id      uuid;
  v_expires timestamptz;
BEGIN
  v_code := regexp_replace(v_code, '[^A-Z0-9]', '', 'g');
  -- Anti force brute des codes (résolution + liaison comptent chacune)
  IF NOT public.check_rate_limit('client_app_code:' || coalesce(auth.uid()::text, 'anon'), 60, 600) THEN
    RETURN jsonb_build_object('error', 'rate_limited',
      'message', 'Trop de tentatives. Réessayez dans quelques minutes.');
  END IF;

  SELECT id, pairing_expires_at INTO v_id, v_expires
    FROM client_app_devices WHERE pairing_code = v_code;
  IF v_id IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_code',
      'message', 'Code client inconnu. Demandez au client d''ouvrir « Mon code client ».');
  END IF;
  IF v_expires < now() THEN
    RETURN jsonb_build_object('error', 'expired_code',
      'message', 'Code expiré. Le client doit afficher un nouveau code.');
  END IF;
  RETURN jsonb_build_object('device_id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.partner_resolve_client_code(p_business_id uuid, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_res    jsonb;
  v_device client_app_devices;
  v_phone  text;
BEGIN
  PERFORM public._assert_client_app_manager(p_business_id);
  v_res := public._client_app_device_by_code(p_code);
  IF v_res ? 'error' THEN
    RETURN v_res;
  END IF;
  SELECT * INTO v_device FROM client_app_devices WHERE id = (v_res->>'device_id')::uuid;
  v_phone := public.normalize_phone(v_device.declared_phone);

  RETURN jsonb_build_object(
    'name',  v_device.display_name,
    'phone', v_device.declared_phone,
    'phone_normalized', v_phone,
    'has_push', v_device.fcm_token IS NOT NULL,
    'linked_phones', (
      SELECT coalesce(jsonb_agg(phone_normalized), '[]'::jsonb)
        FROM client_app_links WHERE device_id = v_device.id AND business_id = p_business_id
    ),
    'orders', public._client_app_order_rows(p_business_id, v_phone, NULL)
  );
END;
$$;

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

  INSERT INTO client_app_links (device_id, business_id, phone_normalized, linked_by)
  VALUES (v_device.id, p_business_id, v_phone, auth.uid())
  ON CONFLICT (device_id, business_id, phone_normalized)
    DO UPDATE SET linked_by = EXCLUDED.linked_by, last_linked_at = now()
  RETURNING id INTO v_link_id;

  UPDATE client_app_devices SET pairing_code = NULL, pairing_expires_at = NULL WHERE id = v_device.id;

  SELECT count(*) INTO v_count FROM service_orders
   WHERE business_id = p_business_id
     AND public.normalize_phone(client_phone) = v_phone
     AND status IN ('attente', 'en_cours', 'pause', 'termine');

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (p_business_id, auth.uid(), 'client_app.linked', 'client_app_link', v_link_id,
          jsonb_build_object('client_name', v_device.display_name, 'phone', v_phone,
                             'fixed_orders', v_fixed, 'source', 'elm_boutique_app',
                             'identity_checked', coalesce(p_identity_checked, false)));

  RETURN jsonb_build_object(
    'link_id', v_link_id,
    'has_push', v_device.fcm_token IS NOT NULL,
    'open_orders', v_count,
    'fixed_orders', v_fixed
  );
END;
$$;

REVOKE ALL ON FUNCTION public._client_app_device_by_code(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_app_device_by_code(text) TO service_role;
GRANT EXECUTE ON FUNCTION public.partner_resolve_client_code(uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.partner_link_client_app(uuid, text, text, uuid[], boolean) TO authenticated, service_role;

-- ── Codes d'invitation (boutique → client) ──────────────────────────────────

CREATE TABLE IF NOT EXISTS public.client_app_invites (
  -- 8 caractères sans 0/O ni 1/I/L : se dicte au téléphone et se tape sans erreur
  code             text        PRIMARY KEY,
  business_id      uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  phone            text        NOT NULL,
  phone_normalized text        NOT NULL,
  client_name      text,
  created_by       uuid        REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  expires_at       timestamptz NOT NULL DEFAULT now() + INTERVAL '7 days',
  used_at          timestamptz,
  used_by_device   uuid        REFERENCES public.client_app_devices(id) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_client_app_invites_business
  ON public.client_app_invites (business_id, created_at DESC);

-- Aucune policy d'écriture : tout passe par les RPC ci-dessous
ALTER TABLE public.client_app_invites ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "client_app_invites_select_members" ON public.client_app_invites;
CREATE POLICY "client_app_invites_select_members" ON public.client_app_invites
  FOR SELECT TO authenticated
  USING (
    business_id IN (
      SELECT id FROM public.businesses WHERE owner_id = auth.uid()
      UNION
      SELECT business_id FROM public.business_members WHERE user_id = auth.uid()
    )
  );

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_app_invites TO authenticated;
GRANT ALL ON TABLE public.client_app_invites TO service_role;

-- Code saisi par le client : majuscules, sans tiret ni espace
CREATE OR REPLACE FUNCTION public._client_app_invite_code(p_code text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
$$;

-- Anti force brute des codes d'invitation : par IP, et par téléphone quand il
-- est connu. Appelé AVANT toute exception : les échecs sont renvoyés en jsonb
-- (une exception annulerait l'incrément du compteur).
CREATE OR REPLACE FUNCTION public._client_app_invite_attempt(p_device uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ip text := public._request_client_ip();
BEGIN
  IF v_ip IS NOT NULL
     AND NOT public.check_rate_limit('client_app_invite_ip:' || v_ip, 30, 600) THEN
    RETURN false;
  END IF;
  IF p_device IS NOT NULL
     AND NOT public.check_rate_limit('client_app_invite_device:' || p_device::text, 10, 600) THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public._client_app_invite_code(text)     FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._client_app_invite_attempt(uuid)  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_app_invite_code(text)    TO service_role;
GRANT EXECUTE ON FUNCTION public._client_app_invite_attempt(uuid) TO service_role;

-- La boutique (owner/admin/manager) crée un code pour un numéro. Elle l'envoie
-- ensuite à CE numéro (WhatsApp, SMS) ou le dicte en l'appelant.
CREATE OR REPLACE FUNCTION public.partner_create_client_invite(
  p_business_id uuid,
  p_phone       text,
  p_name        text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone   text := public.normalize_phone(p_phone);
  v_alpha   text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_bytes   bytea;
  v_code    text;
  v_expires timestamptz;
BEGIN
  PERFORM public._assert_client_app_manager(p_business_id);
  IF length(coalesce(v_phone, '')) < 8 THEN
    RAISE EXCEPTION 'Numéro de téléphone invalide.';
  END IF;
  IF NOT public.check_rate_limit('client_app_invite_create:' || auth.uid()::text, 100, 3600) THEN
    RAISE EXCEPTION 'Trop d''invitations créées. Réessayez dans une heure.';
  END IF;

  LOOP
    v_bytes := extensions.gen_random_bytes(8);
    v_code := '';
    FOR i IN 0..7 LOOP
      v_code := v_code || substr(v_alpha, (get_byte(v_bytes, i) % length(v_alpha)) + 1, 1);
    END LOOP;
    BEGIN
      INSERT INTO client_app_invites (code, business_id, phone, phone_normalized, client_name, created_by)
      VALUES (v_code, p_business_id, trim(p_phone), v_phone, nullif(trim(coalesce(p_name, '')), ''), auth.uid())
      RETURNING expires_at INTO v_expires;
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      -- Collision (rarissime) : nouveau tirage
    END;
  END LOOP;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, metadata)
  VALUES (p_business_id, auth.uid(), 'client_app.invited', 'client_app_invite',
          jsonb_build_object('phone', v_phone, 'client_name', nullif(trim(coalesce(p_name, '')), '')));

  RETURN jsonb_build_object('code', v_code, 'expires_at', v_expires, 'phone', trim(p_phone));
END;
$$;

GRANT EXECUTE ON FUNCTION public.partner_create_client_invite(uuid, text, text) TO authenticated, service_role;

-- Aperçu avant d'accepter (rôle anon, sans compte) : boutique et 4 derniers
-- chiffres du numéro invité. Échecs renvoyés : {error, message}.
CREATE OR REPLACE FUNCTION public.client_app_invite_info(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_invite client_app_invites;
  v_biz    businesses;
BEGIN
  IF NOT public._client_app_invite_attempt(NULL) THEN
    RETURN jsonb_build_object('error', 'rate_limited',
      'message', 'Trop de tentatives. Réessayez dans quelques minutes.');
  END IF;
  SELECT * INTO v_invite FROM client_app_invites WHERE code = public._client_app_invite_code(p_code);
  IF v_invite.code IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_code',
      'message', 'Code inconnu. Vérifiez les 8 caractères donnés par la boutique.');
  END IF;
  IF v_invite.used_at IS NOT NULL THEN
    RETURN jsonb_build_object('error', 'used_code',
      'message', 'Ce code a déjà été utilisé. Demandez-en un nouveau à la boutique.');
  END IF;
  IF v_invite.expires_at < now() THEN
    RETURN jsonb_build_object('error', 'expired_code',
      'message', 'Ce code a expiré (valable 7 jours). Demandez-en un nouveau à la boutique.');
  END IF;
  SELECT * INTO v_biz FROM businesses WHERE id = v_invite.business_id;
  RETURN jsonb_build_object(
    'business_id',   v_biz.id,
    'business_name', v_biz.name,
    'logo_url',      v_biz.logo_url,
    'client_name',   v_invite.client_name,
    'phone_hint',    right(v_invite.phone_normalized, 4)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_app_invite_info(text) TO anon, authenticated, service_role;

-- Le client accepte : liaison (appareil, boutique, numéro de l'invitation), code
-- consommé. Le numéro de l'invitation fait foi (celui que la boutique a pour ce
-- client), comme le numéro de l'ordre au comptoir. Échecs renvoyés en jsonb.
CREATE OR REPLACE FUNCTION public.client_app_accept_invite(p_secret text, p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device  uuid := public._client_app_device_id(p_secret);
  v_invite  client_app_invites;
  v_name    text;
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
  -- Déjà accepté par CE téléphone (double toucher) : rien à refaire
  IF v_invite.used_at IS NOT NULL AND v_invite.used_by_device IS DISTINCT FROM v_device THEN
    RETURN jsonb_build_object('error', 'used_code',
      'message', 'Ce code a déjà été utilisé. Demandez-en un nouveau à la boutique.');
  END IF;
  IF v_invite.used_at IS NULL AND v_invite.expires_at < now() THEN
    RETURN jsonb_build_object('error', 'expired_code',
      'message', 'Ce code a expiré (valable 7 jours). Demandez-en un nouveau à la boutique.');
  END IF;

  INSERT INTO client_app_links (device_id, business_id, phone_normalized, linked_by)
  VALUES (v_device, v_invite.business_id, v_invite.phone_normalized, v_invite.created_by)
  ON CONFLICT (device_id, business_id, phone_normalized)
    DO UPDATE SET last_linked_at = now()
  RETURNING id INTO v_link_id;

  IF v_invite.used_at IS NULL THEN
    UPDATE client_app_invites SET used_at = now(), used_by_device = v_device
     WHERE code = v_invite.code;

    SELECT display_name INTO v_name FROM client_app_devices WHERE id = v_device;
    INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
    VALUES (v_invite.business_id, NULL, 'client_app.linked', 'client_app_link', v_link_id,
            jsonb_build_object('client_name', v_name, 'phone', v_invite.phone_normalized,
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

GRANT EXECUTE ON FUNCTION public.client_app_accept_invite(text, text) TO anon, authenticated, service_role;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
