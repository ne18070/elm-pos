-- ============================================================================
-- Migration 242 : liaison boutique retirée par un changement de numéro, rétablie
--
-- Une liaison (client_app_links) est retirée (unlinked_at) dans trois cas :
--   • le client la retire lui-même (« Délier », client_app_unlink) ;
--   • il change le numéro de son compte (client_app_register) ;
--   • un autre compte prouve ce numéro (client_app_verify_phone : numéro réattribué).
-- Les trois étaient enregistrés pareil, et la liaison automatique après une
-- commande (client_app_link_after_request, 202) ne rétablit jamais une liaison
-- retirée. Le scan au comptoir et les codes d'invitation, qui la rétablissaient,
-- ont disparu de l'app et du site. Résultat : un client revenu à un ancien numéro
-- (seconde SIM, changement annulé, numéro récupéré) ne recevait plus jamais les
-- travaux de ces boutiques, sans que rien ne le dise.
--
-- client_app_links.unlinked_reason : 'client' | 'phone_changed' | 'phone_reassigned'
-- (NULL = liée, ou retirée avant cette migration sans motif connu). La liaison
-- automatique rétablit seulement 'phone_changed' / 'phone_reassigned', aux mêmes
-- conditions qu'une nouvelle (numéro vérifié = celui de la commande, < 1 h…).
-- Retirée par le client : jamais rétablie, comme avant.
--
-- Rattrapage prudent : activity_logs peut être purgé (cleanup_activity_logs,
-- 90 jours), une absence de trace ne prouve rien. Seuls les motifs qu'il atteste
-- sont repris ; les autres restent inconnus (jamais rétablis, comme aujourd'hui).
--
-- Corps repris de la 199 (client_app_unlink, client_app_register), 200
-- (_client_app_merge_accounts), 201 (client_app_verify_phone) et 220
-- (client_app_link_after_request) : seul le motif est ajouté. Privilèges
-- inchangés (CREATE OR REPLACE les garde).
-- À appliquer APRÈS la 241. Rejouable.
-- ============================================================================

ALTER TABLE public.client_app_links
  ADD COLUMN IF NOT EXISTS unlinked_reason text;
ALTER TABLE public.client_app_links DROP CONSTRAINT IF EXISTS client_app_links_unlinked_reason_check;
ALTER TABLE public.client_app_links ADD CONSTRAINT client_app_links_unlinked_reason_check
  CHECK (unlinked_reason IS NULL OR unlinked_reason IN ('client', 'phone_changed', 'phone_reassigned'));

-- ── Rattrapage : motifs attestés par activity_logs ──────────────────────────
-- Dernière trace « déliée » de chaque liaison encore retirée : avec reason
-- phone_reassigned (client_app_verify_phone), sinon retirée par le client
-- (client_app_unlink, seul autre chemin qui écrit cette trace).
-- entity_id comparé en texte : son type (uuid ou text) n'est fixé par aucune migration
-- du dépôt. Une trace plus récente perdue (retrait sans trace, client_app_register)
-- ne peut que garder la liaison non rétablie : jamais l'inverse.
UPDATE public.client_app_links l
   SET unlinked_reason = CASE
         WHEN (SELECT a.metadata->>'reason'
                 FROM public.activity_logs a
                WHERE a.entity_type = 'client_app_link'
                  AND a.entity_id::text = l.id::text
                  AND a.action = 'client_app.unlinked'
                ORDER BY a.created_at DESC
                LIMIT 1) = 'phone_reassigned' THEN 'phone_reassigned'
         ELSE 'client' END
 WHERE l.unlinked_at IS NOT NULL
   AND l.unlinked_reason IS NULL
   AND EXISTS (SELECT 1
                 FROM public.activity_logs a
                WHERE a.entity_type = 'client_app_link'
                  AND a.entity_id::text = l.id::text
                  AND a.action = 'client_app.unlinked');

-- ── Motif écrit à chaque retrait ────────────────────────────────────────────

-- Retirée par le client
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
  UPDATE client_app_links SET unlinked_at = now(), unlinked_reason = 'client'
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

-- Numéro du compte changé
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
    UPDATE client_app_links SET unlinked_at = now(), unlinked_reason = 'phone_changed'
     WHERE account_id = v_account AND unlinked_at IS NULL;
    GET DIAGNOSTICS v_removed = ROW_COUNT;
  END IF;

  RETURN jsonb_build_object('device_id', v_device, 'account_id', v_account,
                            'links_removed', v_removed);
END;
$$;

-- Numéro prouvé par un autre compte (ancien titulaire)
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
    UPDATE client_app_links l SET unlinked_at = now(), unlinked_reason = 'phone_reassigned'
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

-- Fusion de deux comptes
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
                               ELSE greatest(t.unlinked_at, f.unlinked_at) END,
         -- Déliée des deux côtés : retirée par le client (ou motif inconnu) sur l'un
         -- = jamais rétablie automatiquement (242)
         unlinked_reason = CASE
           WHEN t.unlinked_at IS NULL OR f.unlinked_at IS NULL THEN NULL
           WHEN t.unlinked_reason IN ('phone_changed', 'phone_reassigned')
            AND f.unlinked_reason IN ('phone_changed', 'phone_reassigned') THEN t.unlinked_reason
           WHEN 'client' IN (t.unlinked_reason, f.unlinked_reason) THEN 'client'
           ELSE NULL END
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

-- ── Liaison automatique : rétablit un retrait dû au numéro ───────────────────
CREATE OR REPLACE FUNCTION public.client_app_link_after_request(
  p_secret text,
  p_kind   text,
  p_token  text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device   uuid := public._client_app_device_id(p_secret);
  v_account  client_accounts;
  v_token    text := trim(coalesce(p_token, ''));
  v_uuid     boolean := v_token ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_business uuid;
  v_ref      uuid;
  v_phone    text;
  v_created  timestamptz;
  v_link     client_app_links;
  v_max_age  interval;
BEGIN
  IF p_kind NOT IN ('order', 'service', 'appointment', 'tracking') THEN
    RAISE EXCEPTION 'Type invalide';
  END IF;

  SELECT a.* INTO v_account
    FROM client_app_devices d JOIN client_accounts a ON a.id = d.account_id
   WHERE d.id = v_device;

  IF v_account.verified_phone IS NULL
     OR v_account.phone_verified_at < now() - INTERVAL '180 days' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'not_verified');
  END IF;
  IF v_account.sms_recovered_at > now() - INTERVAL '14 days' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'under_watch');
  END IF;

  -- Jeton → boutique, numéro, date de création. Cast en uuid seulement après
  -- le test du format (instructions séparées : ordre garanti)
  IF p_kind IN ('service', 'tracking') THEN
    SELECT so.id, so.business_id, so.client_phone, so.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM client_tracking_tokens t JOIN service_orders so ON so.id = t.service_order_id
     WHERE t.token = v_token
       -- Lien expiré : /track le refuse, il ne lie pas non plus
       AND t.expires_at > now();
  ELSIF NOT v_uuid THEN
    v_ref := NULL;
  ELSIF p_kind = 'order' THEN
    SELECT o.id, o.business_id, o.customer_phone, o.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM orders o
     WHERE o.id = public._order_id_by_token(v_token::uuid) AND o.source = 'boutique';
  ELSE
    SELECT ap.id, ap.business_id, ap.client_phone, ap.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM appointments ap
     WHERE ap.token = v_token::uuid;
  END IF;

  IF v_ref IS NULL THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'not_found');
  END IF;
  -- Calculé à part : dans un IF, la condition s'arrête au premier THEN
  v_max_age := CASE WHEN p_kind = 'tracking' THEN INTERVAL '30 days' ELSE INTERVAL '1 hour' END;
  IF v_created < now() - v_max_age THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'too_old');
  END IF;
  v_phone := public.normalize_phone(v_phone);
  IF v_phone IS DISTINCT FROM v_account.verified_phone THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'phone_mismatch');
  END IF;

  SELECT * INTO v_link FROM client_app_links
   WHERE account_id = v_account.id
     AND business_id = v_business
     AND phone_normalized = v_phone
   FOR UPDATE;
  -- Retirée par un changement de numéro (le client, ou un autre compte qui a
  -- prouvé ce numéro entre-temps) : rien ne venait du client, et il prouve de
  -- nouveau ce numéro → rétablie (242). Retirée par le client, ou motif inconnu
  -- (avant la 242) : jamais.
  IF v_link.id IS NOT NULL AND v_link.unlinked_at IS NOT NULL
     AND v_link.unlinked_reason IN ('phone_changed', 'phone_reassigned') THEN
    UPDATE client_app_links
       SET unlinked_at = NULL, unlinked_reason = NULL, last_linked_at = now(), device_id = v_device
     WHERE id = v_link.id
    RETURNING * INTO v_link;

    INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
    VALUES (v_business, NULL, 'client_app.linked', 'client_app_link', v_link.id,
            jsonb_build_object('client_name', v_account.display_name, 'phone', v_phone,
                               'method', 'verified_' || p_kind, 'ref_id', v_ref,
                               'reactivated', true, 'source', 'elm_boutique_app'));

    RETURN jsonb_build_object(
      'linked', true,
      'new', true,
      'link_id', v_link.id,
      'business_name', (SELECT name FROM businesses WHERE id = v_business)
    );
  END IF;
  IF v_link.id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'linked', v_link.unlinked_at IS NULL,
      'reason', CASE WHEN v_link.unlinked_at IS NULL THEN 'already_linked' ELSE 'unlinked_by_client' END,
      'link_id', v_link.id
    );
  END IF;

  INSERT INTO client_app_links (account_id, device_id, business_id, phone_normalized, linked_by)
  VALUES (v_account.id, v_device, v_business, v_phone, NULL)
  ON CONFLICT (account_id, business_id, phone_normalized) DO NOTHING
  RETURNING * INTO v_link;
  IF v_link.id IS NULL THEN
    -- Créée entre-temps (double appel) : déjà liée
    RETURN jsonb_build_object('linked', true, 'reason', 'already_linked');
  END IF;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_business, NULL, 'client_app.linked', 'client_app_link', v_link.id,
          jsonb_build_object('client_name', v_account.display_name, 'phone', v_phone,
                             'method', 'verified_' || p_kind, 'ref_id', v_ref,
                             'source', 'elm_boutique_app'));

  RETURN jsonb_build_object(
    'linked', true,
    'new', true,
    'link_id', v_link.id,
    'business_name', (SELECT name FROM businesses WHERE id = v_business)
  );
END;
$$;

NOTIFY pgrst, 'reload schema';
