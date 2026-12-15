-- ============================================================================
-- Migration 233 : livreur sans boutique, connecté par son numéro — étape D
--
-- 1. Un livreur crée lui-même son compte dans l'appli, SANS email : il se connecte
--    avec son numéro et un code SMS (Supabase Auth, fournisseur Phone déjà utilisé
--    par la 201). livreur_phone_sign_in crée son profil (code LV-…) au premier
--    passage et retient le numéro PROUVÉ (livreur_profiles.verified_phone).
--
-- 2. Au checkout, un client dont le livreur n'a pas encore l'appli donne son nom et
--    son numéro (order_data.livreur_phone / livreur_name) : la commande attend
--    (client_livreur_status = 'invited'), mêmes règles qu'avec un code (230/232 :
--    payée d'avance, pas de frais boutique). Dès que ce numéro se connecte comme
--    livreur, la commande lui est proposée (status 'pending' → alerte 232).
--    Le client ne sait jamais si le numéro a déjà un compte : la commande se passe
--    de la même façon (pas d'annuaire des livreurs).
--
-- Seul le numéro PROUVÉ par SMS rattache une commande : un numéro déclaré (fiche
-- d'une boutique, profil d'un livreur connecté par email) ne suffit jamais.
--
-- Risque propre au SMS (voir 201) : qui récupère la SIM (duplicata, numéro recyclé)
-- récupère le compte livreur. Il ne voit que ses livraisons (prénom, adresse) et
-- son argent par boutique, jamais un autre compte.
--
-- Profil public.users : un compte auth sans email n'en a pas (handle_new_user
-- échoue sans bloquer, cf. 201) ; livreur_phone_sign_in le crée (email vide).
--
-- À appliquer APRÈS la 232. Rejouable.
-- ============================================================================

-- ── 1. Colonnes ─────────────────────────────────────────────────────────────
ALTER TABLE public.livreur_profiles
  ADD COLUMN IF NOT EXISTS verified_phone TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS livreur_profiles_verified_phone_key
  ON public.livreur_profiles (verified_phone) WHERE verified_phone IS NOT NULL;

-- Numéro (normalisé) du livreur invité par le client, tant qu'il n'a pas de compte
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS client_livreur_phone TEXT;

ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_client_livreur_status_check;
ALTER TABLE public.orders ADD CONSTRAINT orders_client_livreur_status_check
  CHECK (client_livreur_status IN ('invited', 'pending', 'raised', 'declined', 'dismissed', 'assigned'));

CREATE INDEX IF NOT EXISTS idx_orders_client_livreur_invited
  ON public.orders (client_livreur_phone)
  WHERE client_livreur_status = 'invited';

-- ── 2. Commandes qui attendent ce numéro ────────────────────────────────────
-- 7 jours, pas encore confiées, ni annulées : proposées au livreur (→ 'pending',
-- l'alerte part du trigger 232). Renvoie le nombre de commandes rattachées.
CREATE OR REPLACE FUNCTION public._attach_invited_orders(p_profile_id UUID)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_profile livreur_profiles;
  v_count   INT;
BEGIN
  SELECT * INTO v_profile FROM livreur_profiles WHERE id = p_profile_id;
  IF v_profile.id IS NULL OR v_profile.verified_phone IS NULL THEN
    RETURN 0;
  END IF;
  UPDATE orders
     SET client_livreur_profile_id = v_profile.id,
         client_livreur_label      = public._short_person_name(v_profile.name),
         client_livreur_status     = 'pending',
         updated_at                = NOW()
   WHERE client_livreur_status = 'invited'
     AND client_livreur_phone  = v_profile.verified_phone
     AND livreur_id IS NULL
     AND status IN ('pending', 'paid')
     AND created_at > NOW() - INTERVAL '7 days';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public._attach_invited_orders(uuid) FROM PUBLIC, anon, authenticated;

-- ── 3. Connexion d'un livreur par son numéro ────────────────────────────────
-- Appelée par l'appli juste après le code SMS, à CHAQUE connexion (rattache aussi
-- les commandes arrivées depuis). Premier passage : p_name obligatoire (NOM_REQUIS).
CREATE OR REPLACE FUNCTION public.livreur_phone_sign_in(p_name TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      UUID := auth.uid();
  v_phone    TEXT := public._auth_confirmed_phone();
  v_name     TEXT := NULLIF(btrim(COALESCE(p_name, '')), '');
  v_profile  livreur_profiles;
  v_attached INT;
BEGIN
  IF v_uid IS NULL OR v_phone IS NULL THEN
    RAISE EXCEPTION 'NUMERO_NON_VERIFIE: connectez-vous avec le code reçu par SMS.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM livreur_profiles WHERE user_id = v_uid;
  IF v_profile.id IS NULL THEN
    IF v_name IS NULL THEN
      RAISE EXCEPTION 'NOM_REQUIS' USING ERRCODE = '22023', HINT = 'name_required';
    END IF;
    IF length(v_name) > 80 THEN
      v_name := left(v_name, 80);
    END IF;
    -- Pas d'email : handle_new_user n'a pas créé le profil (cf. 201)
    INSERT INTO users (id, email, full_name, role)
    SELECT au.id, COALESCE(au.email, ''), v_name, 'staff'
      FROM auth.users au WHERE au.id = v_uid
    ON CONFLICT (id) DO NOTHING;
    PERFORM public._ensure_livreur_profile(v_uid, v_name, v_phone);
    SELECT * INTO v_profile FROM livreur_profiles WHERE user_id = v_uid;
  END IF;

  -- Le numéro prouvé n'appartient qu'à un profil : la dernière preuve l'emporte
  UPDATE livreur_profiles SET verified_phone = NULL, updated_at = NOW()
   WHERE verified_phone = v_phone AND id <> v_profile.id;
  UPDATE livreur_profiles
     SET verified_phone = v_phone,
         phone          = COALESCE(phone, v_phone),
         updated_at     = NOW()
   WHERE id = v_profile.id
  RETURNING * INTO v_profile;

  v_attached := public._attach_invited_orders(v_profile.id);

  RETURN jsonb_build_object(
    'code', v_profile.code,
    'name', v_profile.name,
    'attached', v_attached
  );
END;
$$;
REVOKE ALL ON FUNCTION public.livreur_phone_sign_in(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_phone_sign_in(text) TO authenticated, service_role;

-- ── 4. create_boutique_order : livreur invité par son numéro ────────────────
-- Même corps que la 232, plus order_data.livreur_phone / livreur_name (livraison
-- seulement, sans code). Un numéro qui a déjà un compte livreur prouvé reçoit la
-- demande tout de suite, comme avec son code ; sinon la commande l'attend.
CREATE OR REPLACE FUNCTION public.create_boutique_order(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ip       text := public._request_client_ip();
  v_phone    text := regexp_replace(COALESCE(order_data->>'customer_phone', ''), '\D', '', 'g');
  v_phone2   text := btrim(COALESCE(order_data->>'customer_phone2', ''));
  v_result   jsonb;
  v_method   text := order_data->>'payment_method';
  v_location jsonb;
  v_known    numeric;
  v_code     text := upper(regexp_replace(COALESCE(order_data->>'livreur_code', ''), '[^A-Za-z0-9]', '', 'g'));
  v_profile  livreur_profiles;
  v_delivery boolean := COALESCE(order_data->>'delivery_type', 'pickup') = 'delivery';
  v_lv_raw   text := btrim(COALESCE(order_data->>'livreur_phone', ''));
  v_lv_phone text;
  v_lv_name  text := NULLIF(btrim(COALESCE(order_data->>'livreur_name', '')), '');
BEGIN
  IF v_ip IS NOT NULL
     AND NOT public.check_rate_limit('boutique_order_ip:' || v_ip, 30, 600) THEN
    RAISE EXCEPTION 'Trop de commandes en peu de temps. Réessayez dans quelques minutes.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_phone <> ''
     AND NOT public.check_rate_limit(
       'boutique_order_phone:' || COALESCE(order_data->>'business_id', '') || ':' || v_phone, 5, 600) THEN
    RAISE EXCEPTION 'Vous avez déjà passé plusieurs commandes. Réessayez dans quelques minutes ou contactez la boutique.'
      USING ERRCODE = 'check_violation';
  END IF;

  -- Livreur du client (232 / 233) : vérifié AVANT de créer la commande
  IF v_delivery AND v_code <> '' THEN
    IF v_code LIKE 'LV%' AND length(v_code) = 8 THEN
      v_code := substr(v_code, 3);
    END IF;
    SELECT * INTO v_profile FROM livreur_profiles WHERE code = 'LV-' || v_code;
    IF v_profile.id IS NULL THEN
      RAISE EXCEPTION 'CODE_LIVREUR_INCONNU: aucun livreur avec ce code. Vérifiez-le avec votre livreur.'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_delivery AND v_lv_raw <> '' THEN
    IF length(regexp_replace(v_lv_raw, '\D', '', 'g')) < 9 THEN
      RAISE EXCEPTION 'NUMERO_LIVREUR_INVALIDE: numéro de votre livreur incomplet (9 chiffres au Sénégal, ex. 77 123 45 67).'
        USING ERRCODE = 'check_violation';
    END IF;
    v_lv_phone := public.normalize_phone(v_lv_raw);
    -- Déjà livreur ELM (numéro prouvé) : comme avec son code. Jamais dit au client.
    SELECT * INTO v_profile FROM livreur_profiles WHERE verified_phone = v_lv_phone;
  END IF;
  IF v_delivery AND (v_code <> '' OR v_lv_phone IS NOT NULL)
     AND COALESCE(v_method, 'cash') = 'cash' THEN
    RAISE EXCEPTION 'PAIEMENT_AVANT_LIVREUR_CLIENT: avec votre propre livreur, payez la boutique avant la livraison (mobile money ou lien de paiement).'
      USING ERRCODE = 'check_violation';
  END IF;

  v_result := public._create_boutique_order_impl(order_data);

  IF v_method NOT IN ('cash', 'mobile_money', 'lien_paiement') THEN
    v_method := NULL;
  END IF;
  IF v_delivery THEN
    v_location := public._clean_delivery_location(order_data->'delivery_location');

    IF v_profile.id IS NOT NULL OR v_lv_phone IS NOT NULL THEN
      -- Le client règle son livreur lui-même : pas de frais de livraison boutique
      UPDATE public.orders
         SET total                     = total - COALESCE(delivery_fee, 0),
             delivery_fee              = 0,
             delivery_fee_open         = false,
             client_livreur_profile_id = v_profile.id,
             client_livreur_phone      = CASE WHEN v_profile.id IS NULL THEN v_lv_phone END,
             client_livreur_label      = CASE
               WHEN v_profile.id IS NOT NULL THEN public._short_person_name(v_profile.name)
               ELSE public._short_person_name(left(v_lv_name, 80))
             END,
             client_livreur_status     = CASE WHEN v_profile.id IS NOT NULL THEN 'pending' ELSE 'invited' END
       WHERE id = (v_result->>'id')::uuid;
    ELSE
      -- Frais non annoncés au client (217) : la boutique les fixera. Ancienne version de
      -- l'appli comprise : elle n'affiche aucun frais, même si la boutique en a réglé.
      SELECT public._boutique_delivery_fee_known(o.business_id, o.subtotal, v_location,
               COALESCE(order_data->'delivery_fee_by_distance' = 'true'::jsonb, false))
        INTO v_known FROM public.orders o WHERE o.id = (v_result->>'id')::uuid;
      UPDATE public.orders SET delivery_fee_open = true
       WHERE id = (v_result->>'id')::uuid AND delivery_fee = 0 AND v_known IS DISTINCT FROM 0;
    END IF;
  END IF;
  IF v_phone2 !~ '^[0-9+() ./-]{7,30}$'
     OR length(regexp_replace(v_phone2, '\D', '', 'g')) < 7
     OR public.normalize_phone(v_phone2) IS NOT DISTINCT FROM public.normalize_phone(v_phone) THEN
    v_phone2 := NULL;
  END IF;

  IF v_method IS NOT NULL OR v_location IS NOT NULL OR v_phone2 IS NOT NULL THEN
    UPDATE public.orders
       SET requested_payment_method = COALESCE(v_method, requested_payment_method),
           delivery_location        = COALESCE(v_location, delivery_location),
           customer_phone2          = COALESCE(v_phone2, customer_phone2)
     WHERE id = (v_result->>'id')::uuid;
  END IF;

  RETURN v_result;
END;
$$;
GRANT EXECUTE ON FUNCTION public.create_boutique_order(JSONB) TO anon, authenticated, service_role;

-- ── 5. Choix écarté par la boutique : aussi pour un livreur invité ──────────
CREATE OR REPLACE FUNCTION public.dismiss_client_livreur(p_order_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);
  IF v_order.client_livreur_status NOT IN ('invited', 'pending', 'raised', 'declined') THEN
    RETURN;
  END IF;
  UPDATE orders SET client_livreur_status = 'dismissed', updated_at = NOW() WHERE id = p_order_id;
  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'client_livreur_dismissed',
    jsonb_build_object('profile_id', v_order.client_livreur_profile_id));
END;
$$;
REVOKE ALL ON FUNCTION public.dismiss_client_livreur(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dismiss_client_livreur(uuid) TO authenticated, service_role;

-- ── 6. Téléphones d'un livreur, sans boutique ───────────────────────────────
-- partner_push_devices est PAR boutique, et un téléphone n'y suit que la dernière
-- ouverte (205) : un livreur de plusieurs boutiques (231) ne recevait les alertes
-- d'attribution que de l'une d'elles, un livreur sans boutique d'aucune. Le
-- téléphone d'un livreur est donc aussi enregistré pour son COMPTE.
CREATE TABLE IF NOT EXISTS public.livreur_push_devices (
  fcm_token  TEXT        PRIMARY KEY,
  user_id    UUID        NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  platform   TEXT        NOT NULL CHECK (platform IN ('android', 'ios')),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_livreur_push_devices_user ON public.livreur_push_devices (user_id);

-- RPC seulement (aucune policy)
ALTER TABLE public.livreur_push_devices ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.livreur_push_devices TO authenticated;
GRANT ALL ON TABLE public.livreur_push_devices TO service_role;

-- Un téléphone suit un seul compte livreur : le dernier connecté
CREATE OR REPLACE FUNCTION public.register_livreur_push_device(p_fcm_token TEXT, p_platform TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_platform NOT IN ('android', 'ios') OR length(COALESCE(p_fcm_token, '')) < 20 THEN
    RAISE EXCEPTION 'Appareil invalide';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM livreur_profiles WHERE user_id = auth.uid()) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux livreurs' USING ERRCODE = '42501';
  END IF;
  INSERT INTO livreur_push_devices (fcm_token, user_id, platform)
  VALUES (p_fcm_token, auth.uid(), p_platform)
  ON CONFLICT (fcm_token)
  DO UPDATE SET user_id = EXCLUDED.user_id, platform = EXCLUDED.platform, updated_at = NOW();
END;
$$;
REVOKE ALL ON FUNCTION public.register_livreur_push_device(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_livreur_push_device(text, text) TO authenticated, service_role;

-- Déconnexion de l'espace partenaire : le téléphone ne reçoit plus rien du compte
CREATE OR REPLACE FUNCTION public.unregister_partner_push_device(p_fcm_token text)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  DELETE FROM partner_push_devices WHERE fcm_token = p_fcm_token AND user_id = auth.uid();
  DELETE FROM livreur_push_devices WHERE fcm_token = p_fcm_token AND user_id = auth.uid();
$$;
GRANT EXECUTE ON FUNCTION public.unregister_partner_push_device(text) TO authenticated, service_role;

-- Jetons d'un compte livreur : par boutique (partner_push_devices) + par compte
CREATE OR REPLACE FUNCTION public._livreur_user_tokens(p_user_id UUID, p_business_id UUID)
RETURNS TABLE (fcm_token TEXT)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT d.fcm_token FROM partner_push_devices d
   WHERE d.user_id = p_user_id AND (p_business_id IS NULL OR d.business_id = p_business_id)
  UNION
  SELECT l.fcm_token FROM livreur_push_devices l WHERE l.user_id = p_user_id;
$$;
REVOKE ALL ON FUNCTION public._livreur_user_tokens(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Commande attribuée / relancée : membre livreur de la boutique, ou livreur invité (232)
CREATE OR REPLACE FUNCTION public.livreur_alert_recipients(p_livreur_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', coalesce((
      SELECT jsonb_agg(DISTINCT t.fcm_token)
        FROM livreurs l
        CROSS JOIN LATERAL public._livreur_user_tokens(l.user_id, CASE WHEN l.is_guest THEN NULL ELSE l.business_id END) t
       WHERE l.id = p_livreur_id
         AND l.user_id IS NOT NULL
         AND (
           l.is_guest
           OR EXISTS (SELECT 1 FROM business_members bm
                       WHERE bm.business_id = l.business_id AND bm.user_id = l.user_id AND bm.role = 'livreur')
         )
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.livreur_alert_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.livreur_alert_recipients(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public._livreur_has_device(p_livreur_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_array_length(public.livreur_alert_recipients(p_livreur_id)->'fcm_tokens') > 0;
$$;
REVOKE ALL ON FUNCTION public._livreur_has_device(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._alert_livreur_assigned()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public._livreur_has_device(NEW.livreur_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_assigned', 'orderId', NEW.id));
  END IF;
  RETURN NEW;
END;
$$;

-- Même corps que la 218, alerte gardée par _livreur_has_device
CREATE OR REPLACE FUNCTION public.relaunch_order_delivery(p_order_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Cette commande est déjà livrée ou close';
  END IF;
  IF v_order.delivery_failed_at IS NULL THEN
    RETURN;  -- déjà relancée, ou le livreur est reparti
  END IF;

  UPDATE orders SET delivery_failed_at = NULL, updated_at = now() WHERE id = p_order_id;
  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'delivery_relaunched', '{}'::jsonb);

  IF public._livreur_has_device(v_order.livreur_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_relaunch', 'orderId', p_order_id));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.relaunch_order_delivery(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.relaunch_order_delivery(uuid) TO authenticated, service_role;

-- Demande de rattachement d'une boutique (231) et choix d'un client (232)
CREATE OR REPLACE FUNCTION public.livreur_link_recipients(p_request_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', COALESCE((
      SELECT jsonb_agg(DISTINCT t.fcm_token)
        FROM livreur_link_requests r
        JOIN livreur_profiles p ON p.id = r.profile_id
        CROSS JOIN LATERAL public._livreur_user_tokens(p.user_id, NULL) t
       WHERE r.id = p_request_id AND r.status = 'pending'
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.livreur_link_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.livreur_link_recipients(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.client_livreur_recipients(p_order_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', COALESCE((
      SELECT jsonb_agg(DISTINCT t.fcm_token)
        FROM orders o
        JOIN livreur_profiles p ON p.id = o.client_livreur_profile_id
        CROSS JOIN LATERAL public._livreur_user_tokens(p.user_id, NULL) t
       WHERE o.id = p_order_id AND o.client_livreur_status = 'pending'
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.client_livreur_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.client_livreur_recipients(uuid) TO service_role;
