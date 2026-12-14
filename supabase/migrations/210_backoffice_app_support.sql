-- ============================================================================
-- Migration 210 : backoffice — utilisateurs de l'app, notifications, litiges
-- ============================================================================
--
-- 1. is_superadmin() renvoyait NULL (aucune ligne) pour un appelant anonyme ou
--    sans profil : « IF NOT is_superadmin() » ne levait alors AUCUNE erreur, et
--    moderate_business_review (194/195) passait. Renvoie maintenant false.
-- 2. Utilisateurs de l'app ELM Boutique : client_accounts n'a aucune policy
--    (tout passe par des RPC), le backoffice ne pouvait donc pas les voir.
--    RPC admin_* réservées au superadmin, sans secret ni jeton FCM.
-- 3. Notifications envoyées par ELM : app_broadcasts + file app_broadcast_targets,
--    envoyée par lots par /api/admin/broadcast (reprise possible, jamais deux
--    fois au même appareil). Les offres (kind = 'promo') ne partent qu'aux
--    clients qui les ont acceptées dans l'app (App Store 4.5.4).
-- 4. Suivi pour les litiges : support_events garde QUI a changé QUOI et QUAND
--    sur les commandes, ordres de travail, rendez-vous et paiements — écrit par
--    triggers, donc quel que soit le canal (web, caisse, app, API, hors ligne),
--    et non modifiable par les boutiques. Les créations et les paiements ne sont
--    pas recopiés (déjà dans leurs tables).
-- ============================================================================

-- ── 1. is_superadmin : jamais NULL ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.is_superadmin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT coalesce((SELECT u.is_superadmin FROM public.users u WHERE u.id = auth.uid()), false);
$$;

CREATE OR REPLACE FUNCTION public._assert_superadmin()
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public.is_superadmin() IS NOT TRUE THEN
    RAISE EXCEPTION 'Accès superadmin requis' USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$$;

-- ── 2. Utilisateurs de l'app ────────────────────────────────────────────────

-- Offres et nouveautés : refusées par défaut, acceptées dans l'app (Notifications)
ALTER TABLE public.client_accounts
  ADD COLUMN IF NOT EXISTS news_opt_in_at timestamptz;

-- p_enabled NULL : lecture seule. Renvoie le choix en vigueur.
CREATE OR REPLACE FUNCTION public.client_app_news(p_secret text, p_enabled boolean DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
BEGIN
  IF p_enabled IS NOT NULL THEN
    UPDATE client_accounts
       SET news_opt_in_at = CASE WHEN p_enabled THEN coalesce(news_opt_in_at, now()) END
     WHERE id = v_account;
  END IF;
  RETURN (SELECT news_opt_in_at IS NOT NULL FROM client_accounts WHERE id = v_account);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_app_stats()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_superadmin();
  RETURN jsonb_build_object(
    'clients',     (SELECT count(*) FROM client_accounts),
    'verified',    (SELECT count(*) FROM client_accounts WHERE verified_phone IS NOT NULL),
    'new_7d',      (SELECT count(*) FROM client_accounts WHERE created_at > now() - INTERVAL '7 days'),
    'active_30d',  (SELECT count(DISTINCT account_id) FROM client_app_devices
                     WHERE last_seen_at > now() - INTERVAL '30 days'),
    'reachable',   (SELECT count(DISTINCT account_id) FROM client_app_devices WHERE fcm_token IS NOT NULL),
    'partners',    (SELECT count(DISTINCT user_id) FROM partner_push_devices)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_app_clients(
  p_query  text    DEFAULT NULL,
  p_filter text    DEFAULT 'all',   -- all | verified | unverified | unreachable
  p_limit  integer DEFAULT 25,
  p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_text   text := nullif(btrim(coalesce(p_query, '')), '');
  v_like   text;
  v_digits text;
  v_result jsonb;
BEGIN
  PERFORM public._assert_superadmin();
  v_like   := '%' || replace(replace(replace(v_text, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  v_digits := nullif(regexp_replace(coalesce(v_text, ''), '\D', '', 'g'), '');

  WITH found AS (
    SELECT a.id, a.display_name, a.declared_phone, a.created_at,
           a.verified_phone IS NOT NULL AS verified,
           a.news_opt_in_at IS NOT NULL AS news,
           d.last_seen_at, coalesce(d.devices, 0) AS devices, d.platforms,
           coalesce(d.reachable, false) AS reachable,
           (SELECT count(*) FROM client_app_links l
             WHERE l.account_id = a.id AND l.unlinked_at IS NULL) AS shops
      FROM client_accounts a
      LEFT JOIN LATERAL (
        SELECT max(x.last_seen_at) AS last_seen_at, count(*) AS devices,
               array_agg(DISTINCT x.platform) FILTER (WHERE x.platform IS NOT NULL) AS platforms,
               bool_or(x.fcm_token IS NOT NULL) AS reachable
          FROM client_app_devices x WHERE x.account_id = a.id
      ) d ON true
     WHERE (v_text IS NULL
            OR a.display_name ILIKE v_like
            OR (length(v_digits) >= 3
                AND public.normalize_phone(a.declared_phone) LIKE '%' || v_digits || '%'))
       AND CASE p_filter
             WHEN 'verified'    THEN a.verified_phone IS NOT NULL
             WHEN 'unverified'  THEN a.verified_phone IS NULL
             WHEN 'unreachable' THEN NOT coalesce(d.reachable, false)
             ELSE true
           END
  ), page AS (
    SELECT * FROM found
     ORDER BY last_seen_at DESC NULLS LAST, created_at DESC, id
     LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)
    OFFSET greatest(coalesce(p_offset, 0), 0)
  )
  SELECT jsonb_build_object(
           'total', (SELECT count(*) FROM found),
           'rows',  coalesce((SELECT jsonb_agg(to_jsonb(page)
                                ORDER BY page.last_seen_at DESC NULLS LAST, page.created_at DESC, page.id)
                                FROM page), '[]'::jsonb))
    INTO v_result;
  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_app_client(p_account_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_superadmin();
  RETURN (
    SELECT jsonb_build_object(
      'id', a.id,
      'display_name', a.display_name,
      'declared_phone', a.declared_phone,
      'created_at', a.created_at,
      'phone_verified_at', a.phone_verified_at,
      'news', a.news_opt_in_at IS NOT NULL,
      'has_recovery_code', a.recovery_code_hash IS NOT NULL,
      'passkeys', (SELECT count(*) FROM client_account_passkeys p WHERE p.account_id = a.id),
      'watch_until', CASE WHEN a.sms_recovered_at > now() - INTERVAL '14 days'
                          THEN a.sms_recovered_at + INTERVAL '14 days' END,
      'sms_blocked_until', CASE WHEN a.sms_recovery_blocked_until > now() THEN a.sms_recovery_blocked_until END,
      'recovery_available_at', (SELECT r.available_at FROM client_account_recoveries r
                                 WHERE r.account_id = a.id AND r.cancelled_at IS NULL),
      'devices', coalesce((
        SELECT jsonb_agg(jsonb_build_object(
                 'id', d.id, 'platform', d.platform, 'created_at', d.created_at,
                 'last_seen_at', d.last_seen_at, 'reachable', d.fcm_token IS NOT NULL)
               ORDER BY d.last_seen_at DESC)
          FROM client_app_devices d WHERE d.account_id = a.id), '[]'::jsonb),
      'shops', coalesce((
        SELECT jsonb_agg(jsonb_build_object(
                 'business_id', l.business_id, 'name', b.name, 'phone', l.phone_normalized,
                 'created_at', l.created_at, 'unlinked_at', l.unlinked_at)
               ORDER BY l.unlinked_at DESC NULLS FIRST, l.created_at DESC)
          FROM client_app_links l JOIN businesses b ON b.id = l.business_id
         WHERE l.account_id = a.id), '[]'::jsonb))
      FROM client_accounts a WHERE a.id = p_account_id
  );
END;
$$;

-- Comptes boutique (livreurs compris) utilisant l'espace partenaire de l'app. Un
-- téléphone n'est connu qu'une fois les notifications autorisées. role NULL :
-- n'est plus dans l'équipe, ne reçoit plus rien.
CREATE OR REPLACE FUNCTION public.admin_app_partners(
  p_query  text    DEFAULT NULL,
  p_limit  integer DEFAULT 25,
  p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_text   text := nullif(btrim(coalesce(p_query, '')), '');
  v_like   text;
  v_result jsonb;
BEGIN
  PERFORM public._assert_superadmin();
  v_like := '%' || replace(replace(replace(v_text, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  WITH found AS (
    SELECT u.id AS user_id, u.full_name, u.email, b.id AS business_id, b.name AS business_name,
           b.phone AS business_phone,
           CASE WHEN b.owner_id = u.id THEN 'owner'
                ELSE (SELECT bm.role FROM business_members bm
                       WHERE bm.business_id = b.id AND bm.user_id = u.id LIMIT 1) END AS role,
           count(*) AS devices, max(d.updated_at) AS last_seen_at,
           array_agg(DISTINCT d.platform) AS platforms
      FROM partner_push_devices d
      JOIN users u      ON u.id = d.user_id
      JOIN businesses b ON b.id = d.business_id
     WHERE v_text IS NULL OR u.full_name ILIKE v_like OR u.email ILIKE v_like OR b.name ILIKE v_like
     GROUP BY u.id, b.id
  ), page AS (
    SELECT * FROM found ORDER BY last_seen_at DESC, user_id, business_id
     LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)
    OFFSET greatest(coalesce(p_offset, 0), 0)
  )
  SELECT jsonb_build_object(
           'total', (SELECT count(*) FROM found),
           'rows',  coalesce((SELECT jsonb_agg(to_jsonb(page)
                                ORDER BY page.last_seen_at DESC, page.user_id, page.business_id)
                                FROM page), '[]'::jsonb))
    INTO v_result;
  RETURN v_result;
END;
$$;

-- ── 3. Notifications envoyées par ELM ───────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.app_broadcasts (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  audience     text        NOT NULL CHECK (audience IN ('all', 'clients', 'partners', 'client', 'business')),
  -- Compte client ou établissement visé (audience 'client' / 'business')
  target_id    uuid,
  target_label text,
  kind         text        NOT NULL DEFAULT 'info' CHECK (kind IN ('info', 'promo')),
  title        text        NOT NULL CHECK (char_length(btrim(title)) BETWEEN 3 AND 65),
  body         text        NOT NULL CHECK (char_length(btrim(body)) BETWEEN 3 AND 240),
  -- Chemin ouvert au toucher ('' : ouvre simplement l'app)
  path         text        NOT NULL DEFAULT ''
               CHECK (path ~ '^(|/mon-compte|/mon-espace|/partenaire|/(boutique|services)/[A-Za-z0-9_-]{1,120})$'),
  total        integer     NOT NULL DEFAULT 0,
  sent         integer     NOT NULL DEFAULT 0,
  failed       integer     NOT NULL DEFAULT 0,
  status       text        NOT NULL DEFAULT 'sending' CHECK (status IN ('sending', 'done', 'cancelled')),
  created_by   uuid        REFERENCES public.users(id) ON DELETE SET NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  finished_at  timestamptz
);

CREATE INDEX IF NOT EXISTS idx_app_broadcasts_created ON public.app_broadcasts (created_at DESC);

-- Lecture superadmin ; écriture par les RPC ci-dessous seulement
ALTER TABLE public.app_broadcasts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "app_broadcasts_superadmin_select" ON public.app_broadcasts;
CREATE POLICY "app_broadcasts_superadmin_select" ON public.app_broadcasts
  FOR SELECT TO authenticated USING (public.is_superadmin());
REVOKE ALL    ON TABLE public.app_broadcasts FROM anon, authenticated;
GRANT  SELECT ON TABLE public.app_broadcasts TO authenticated;
GRANT  ALL    ON TABLE public.app_broadcasts TO service_role;

-- File d'envoi : une ligne par appareil, retirée quand un lot la prend en charge
CREATE TABLE IF NOT EXISTS public.app_broadcast_targets (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  broadcast_id uuid   NOT NULL REFERENCES public.app_broadcasts(id) ON DELETE CASCADE,
  channel      text   NOT NULL CHECK (channel IN ('app', 'web')),
  token        text   NOT NULL,   -- jeton FCM, ou endpoint Web Push
  p256dh       text,
  auth         text,
  UNIQUE (broadcast_id, token)
);

-- Aucune policy : jetons lus par la seule clé service
ALTER TABLE public.app_broadcast_targets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.app_broadcast_targets FROM anon, authenticated;
GRANT  ALL ON TABLE public.app_broadcast_targets TO service_role;

CREATE OR REPLACE FUNCTION public._broadcast_recipients(p_audience text, p_kind text, p_target uuid)
RETURNS TABLE (channel text, token text, p256dh text, auth text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT ON (r.token) r.channel, r.token, r.p256dh, r.auth
    FROM (
      SELECT 'app'::text AS channel, d.fcm_token AS token, NULL::text AS p256dh, NULL::text AS auth
        FROM client_app_devices d
        JOIN client_accounts a ON a.id = d.account_id
       WHERE d.fcm_token IS NOT NULL
         AND (p_audience IN ('all', 'clients') OR (p_audience = 'client' AND a.id = p_target))
         AND (p_kind = 'info' OR a.news_opt_in_at IS NOT NULL)
      UNION ALL
      -- Boutiques : membres encore en poste (mêmes règles que shop_alert_recipients)
      SELECT 'app', d.fcm_token, NULL, NULL
        FROM partner_push_devices d
       WHERE p_kind = 'info'
         AND (p_audience IN ('all', 'partners') OR (p_audience = 'business' AND d.business_id = p_target))
         AND public._is_client_app_manager(d.business_id, d.user_id)
      UNION ALL
      SELECT 'web', s.endpoint, s.p256dh, s.auth
        FROM push_subscriptions s
       WHERE p_kind = 'info'
         AND (p_audience IN ('all', 'partners') OR (p_audience = 'business' AND s.business_id = p_target))
         AND public._is_business_member(s.business_id, s.user_id)
    ) r
   ORDER BY r.token, r.channel;
$$;

CREATE OR REPLACE FUNCTION public.admin_broadcast_preview(
  p_audience text, p_kind text DEFAULT 'info', p_target uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_superadmin();
  RETURN (
    SELECT jsonb_build_object('app', count(*) FILTER (WHERE r.channel = 'app'),
                              'web', count(*) FILTER (WHERE r.channel = 'web'))
      FROM public._broadcast_recipients(p_audience, p_kind, p_target) r
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_broadcast_create(
  p_audience text,
  p_kind     text,
  p_title    text,
  p_body     text,
  p_path     text DEFAULT '',
  p_target   uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id    uuid;
  v_label text;
  v_total integer;
BEGIN
  PERFORM public._assert_superadmin();

  IF p_kind = 'promo' AND p_audience NOT IN ('clients', 'client') THEN
    RAISE EXCEPTION 'Une offre ne peut être envoyée qu''aux clients qui l''ont acceptée';
  END IF;
  IF p_audience = 'client' THEN
    SELECT display_name INTO v_label FROM client_accounts WHERE id = p_target;
  ELSIF p_audience = 'business' THEN
    SELECT name INTO v_label FROM businesses WHERE id = p_target;
  END IF;
  IF p_audience IN ('client', 'business') AND v_label IS NULL THEN
    RAISE EXCEPTION 'Destinataire introuvable';
  END IF;

  INSERT INTO app_broadcasts (audience, target_id, target_label, kind, title, body, path, created_by)
  VALUES (p_audience, CASE WHEN v_label IS NOT NULL THEN p_target END, v_label, p_kind,
          btrim(p_title), btrim(p_body), coalesce(btrim(p_path), ''), auth.uid())
  RETURNING id INTO v_id;

  INSERT INTO app_broadcast_targets (broadcast_id, channel, token, p256dh, auth)
  SELECT v_id, r.channel, r.token, r.p256dh, r.auth
    FROM public._broadcast_recipients(p_audience, p_kind, p_target) r;
  GET DIAGNOSTICS v_total = ROW_COUNT;

  IF v_total = 0 THEN
    RAISE EXCEPTION 'Aucun appareil joignable pour ce choix';
  END IF;
  UPDATE app_broadcasts SET total = v_total WHERE id = v_id;
  RETURN v_id;
END;
$$;

-- Arrêter un envoi : ce qui est parti est parti, le reste ne partira pas
CREATE OR REPLACE FUNCTION public.admin_broadcast_cancel(p_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_superadmin();
  UPDATE app_broadcasts SET status = 'cancelled', finished_at = now()
   WHERE id = p_id AND status = 'sending';
  IF FOUND THEN
    DELETE FROM app_broadcast_targets WHERE broadcast_id = p_id;
  END IF;
END;
$$;

-- Prend un lot : les lignes sont retirées AVANT l'envoi, deux appels simultanés
-- ou une reprise après coupure n'envoient jamais deux fois au même appareil.
CREATE OR REPLACE FUNCTION public.broadcast_claim(p_id uuid, p_limit integer DEFAULT 200)
RETURNS TABLE (channel text, token text, p256dh text, auth text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  DELETE FROM app_broadcast_targets t
   WHERE t.id IN (
     SELECT x.id FROM app_broadcast_targets x
       JOIN app_broadcasts b ON b.id = x.broadcast_id AND b.status = 'sending'
      WHERE x.broadcast_id = p_id
      ORDER BY x.id LIMIT least(greatest(p_limit, 1), 500)
      FOR UPDATE OF x SKIP LOCKED)
  RETURNING t.channel, t.token, t.p256dh, t.auth;
$$;

CREATE OR REPLACE FUNCTION public.broadcast_record(p_id uuid, p_sent integer, p_failed integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_remaining integer;
  v_row       app_broadcasts%ROWTYPE;
BEGIN
  SELECT count(*) INTO v_remaining FROM app_broadcast_targets WHERE broadcast_id = p_id;
  UPDATE app_broadcasts
     SET sent        = sent + p_sent,
         failed      = failed + p_failed,
         status      = CASE WHEN status = 'sending' AND v_remaining = 0 THEN 'done' ELSE status END,
         finished_at = CASE WHEN status = 'sending' AND v_remaining = 0 THEN now() ELSE finished_at END
   WHERE id = p_id
  RETURNING * INTO v_row;
  RETURN jsonb_build_object('total', v_row.total, 'sent', v_row.sent, 'failed', v_row.failed,
                            'status', v_row.status, 'remaining', v_remaining);
END;
$$;

-- ── 4. Journal de support (litiges, erreurs) ────────────────────────────────

CREATE TABLE IF NOT EXISTS public.support_events (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_id uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  entity_type text        NOT NULL CHECK (entity_type IN ('order', 'service_order', 'appointment')),
  entity_id   uuid        NOT NULL,
  event       text        NOT NULL CHECK (event IN
                ('changed', 'deleted', 'payment_changed', 'payment_deleted', 'note')),
  -- changed : { champ: { from, to } } ; deleted : { snapshot } ; note : { text }
  details     jsonb       NOT NULL DEFAULT '{}'::jsonb,
  actor_id    uuid        REFERENCES public.users(id) ON DELETE SET NULL,
  actor_name  text,
  actor_kind  text        NOT NULL CHECK (actor_kind IN ('member', 'elm', 'client', 'server')),
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX IF NOT EXISTS idx_support_events_entity   ON public.support_events (entity_type, entity_id, created_at);
CREATE INDEX IF NOT EXISTS idx_support_events_business ON public.support_events (business_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_support_events_created  ON public.support_events (created_at DESC);

-- Lecture superadmin ; écriture par les triggers et admin_support_note seulement
ALTER TABLE public.support_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "support_events_superadmin_select" ON public.support_events;
CREATE POLICY "support_events_superadmin_select" ON public.support_events
  FOR SELECT TO authenticated USING (public.is_superadmin());
REVOKE ALL    ON TABLE public.support_events FROM anon, authenticated;
GRANT  SELECT ON TABLE public.support_events TO authenticated;
GRANT  ALL    ON TABLE public.support_events TO service_role;

-- Ne lève JAMAIS d'erreur : le journal ne doit pas bloquer une vente
CREATE OR REPLACE FUNCTION public._support_log(
  p_business uuid, p_type text, p_id uuid, p_event text, p_details jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid    uuid := auth.uid();
  v_name   text;
  v_super  boolean;
  v_member boolean;
BEGIN
  -- Établissement en cours de suppression (cascade) : rien à garder
  IF NOT EXISTS (SELECT 1 FROM businesses WHERE id = p_business) THEN
    RETURN;
  END IF;
  SELECT full_name, coalesce(is_superadmin, false) INTO v_name, v_super FROM users WHERE id = v_uid;
  v_member := FOUND;
  INSERT INTO support_events (business_id, entity_type, entity_id, event, details, actor_id, actor_name, actor_kind)
  VALUES (p_business, p_type, p_id, p_event, p_details,
          CASE WHEN v_member THEN v_uid END, v_name,
          CASE WHEN v_member AND v_super THEN 'elm'
               WHEN v_member THEN 'member'
               -- Sans compte boutique : app acheteur, page de suivi, lien technicien
               WHEN v_uid IS NOT NULL OR auth.role() = 'anon' THEN 'client'
               ELSE 'server' END);
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Journal de support ignoré : %', SQLERRM;
END;
$$;

-- TG_ARGV : type d'entité, champs suivis (séparés par des virgules)
CREATE OR REPLACE FUNCTION public._support_track()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_old     jsonb := to_jsonb(OLD);
  v_new     jsonb;
  v_changes jsonb;
BEGIN
  IF TG_OP = 'DELETE' THEN
    SELECT jsonb_build_object('snapshot', jsonb_object_agg(k, v_old -> k)) INTO v_changes
      FROM unnest(string_to_array(TG_ARGV[1], ',') || ARRAY['created_at', 'order_number']) k
     WHERE v_old -> k <> 'null'::jsonb;
    PERFORM public._support_log(OLD.business_id, TG_ARGV[0], OLD.id, 'deleted', v_changes);
  ELSE
    v_new := to_jsonb(NEW);
    SELECT jsonb_object_agg(k, jsonb_build_object('from', v_old -> k, 'to', v_new -> k)) INTO v_changes
      FROM unnest(string_to_array(TG_ARGV[1], ',')) k
     WHERE v_old -> k IS DISTINCT FROM v_new -> k;
    IF v_changes IS NOT NULL THEN
      PERFORM public._support_log(NEW.business_id, TG_ARGV[0], NEW.id, 'changed', v_changes);
    END IF;
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Journal de support ignoré : %', SQLERRM;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public._support_track_payment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
BEGIN
  -- Introuvable : la commande elle-même vient d'être supprimée (tracée à part)
  SELECT business_id INTO v_business FROM orders WHERE id = OLD.order_id;
  IF v_business IS NULL THEN
    RETURN NULL;
  END IF;
  IF TG_OP = 'DELETE' THEN
    PERFORM public._support_log(v_business, 'order', OLD.order_id, 'payment_deleted',
      jsonb_build_object('amount', OLD.amount, 'method', OLD.method, 'paid_at', OLD.paid_at));
  ELSIF OLD.amount IS DISTINCT FROM NEW.amount OR OLD.method IS DISTINCT FROM NEW.method THEN
    PERFORM public._support_log(v_business, 'order', OLD.order_id, 'payment_changed',
      jsonb_build_object('amount', jsonb_build_object('from', OLD.amount, 'to', NEW.amount),
                         'method', jsonb_build_object('from', OLD.method, 'to', NEW.method)));
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Journal de support ignoré : %', SQLERRM;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_orders_support_track ON public.orders;
CREATE TRIGGER trg_orders_support_track
  AFTER DELETE OR UPDATE OF status, delivery_status, total, discount_amount, customer_name, customer_phone,
                            delivery_address, livreur_id ON public.orders
  FOR EACH ROW EXECUTE FUNCTION public._support_track('order',
    'status,delivery_status,total,discount_amount,customer_name,customer_phone,delivery_address,livreur_id');

DROP TRIGGER IF EXISTS trg_payments_support_track ON public.payments;
CREATE TRIGGER trg_payments_support_track
  AFTER DELETE OR UPDATE OF amount, method ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public._support_track_payment();

-- started_at… : posés par un trigger BEFORE avec le statut, inutile de les suivre
DROP TRIGGER IF EXISTS trg_service_orders_support_track ON public.service_orders;
CREATE TRIGGER trg_service_orders_support_track
  AFTER DELETE OR UPDATE OF status, total, paid_amount, payment_method, client_name, client_phone,
                            assigned_name, notes ON public.service_orders
  FOR EACH ROW EXECUTE FUNCTION public._support_track('service_order',
    'status,total,paid_amount,payment_method,client_name,client_phone,assigned_name,notes');

DROP TRIGGER IF EXISTS trg_appointments_support_track ON public.appointments;
CREATE TRIGGER trg_appointments_support_track
  AFTER DELETE OR UPDATE OF status, scheduled_at, shop_message ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public._support_track('appointment',
    'status,scheduled_at,shop_message');

-- Recherche par téléphone du client, toutes boutiques confondues
CREATE INDEX IF NOT EXISTS idx_orders_phone_norm
  ON public.orders (public.normalize_phone(customer_phone)) WHERE customer_phone IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_service_orders_phone_norm
  ON public.service_orders (public.normalize_phone(client_phone)) WHERE client_phone IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_appointments_phone_norm
  ON public.appointments (public.normalize_phone(client_phone));

-- Téléphone du client, référence de commande (8 caractères) ou n° d'ordre :
-- toutes boutiques. Nom du client : dans une boutique choisie seulement (pas
-- d'index par nom sur toute la plateforme). Sans texte : derniers de la boutique.
CREATE OR REPLACE FUNCTION public.admin_support_search(p_query text DEFAULT NULL, p_business uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  c_limit  CONSTANT integer := 40;
  v_text   text := btrim(coalesce(p_query, ''));
  v_hex    text := lower(regexp_replace(btrim(coalesce(p_query, '')), '^#', ''));
  v_phone  text;
  v_from   uuid;
  v_to     uuid;
  v_number integer;
  v_like   text;
  v_result jsonb;
BEGIN
  PERFORM public._assert_superadmin();

  IF v_text ~ '^[0-9 +().-]+$' AND length(regexp_replace(v_text, '\D', '', 'g')) >= 7 THEN
    v_phone := public.normalize_phone(v_text);
  END IF;
  IF v_hex ~ '^[0-9a-f]{8}$' THEN
    v_from := (v_hex || '-0000-0000-0000-000000000000')::uuid;
    v_to   := (v_hex || '-ffff-ffff-ffff-ffffffffffff')::uuid;
  ELSIF v_hex ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    v_from := v_hex::uuid;
    v_to   := v_from;
  END IF;
  v_number := substring(upper(v_text) FROM '^(?:OT)?[ #-]*([0-9]{1,7})$')::integer;
  IF p_business IS NOT NULL THEN
    v_like := '%' || replace(replace(replace(v_text, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  END IF;

  WITH hits AS (
    (SELECT 'order'::text AS t, o.id FROM orders o
      WHERE o.customer_phone IS NOT NULL AND public.normalize_phone(o.customer_phone) = v_phone
        AND (p_business IS NULL OR o.business_id = p_business)
      ORDER BY o.created_at DESC LIMIT c_limit)
    UNION
    (SELECT 'order', o.id FROM orders o
      WHERE o.id BETWEEN v_from AND v_to AND (p_business IS NULL OR o.business_id = p_business) LIMIT c_limit)
    UNION
    (SELECT 'order', o.id FROM orders o
      WHERE o.business_id = p_business AND (v_text = '' OR o.customer_name ILIKE v_like)
      ORDER BY o.created_at DESC LIMIT c_limit)
    UNION
    (SELECT 'service_order', s.id FROM service_orders s
      WHERE s.client_phone IS NOT NULL AND public.normalize_phone(s.client_phone) = v_phone
        AND (p_business IS NULL OR s.business_id = p_business)
      ORDER BY s.created_at DESC LIMIT c_limit)
    UNION
    (SELECT 'service_order', s.id FROM service_orders s
      WHERE (s.order_number = v_number OR s.id BETWEEN v_from AND v_to)
        AND (p_business IS NULL OR s.business_id = p_business)
      ORDER BY s.created_at DESC LIMIT c_limit)
    UNION
    (SELECT 'service_order', s.id FROM service_orders s
      WHERE s.business_id = p_business AND (v_text = '' OR s.client_name ILIKE v_like OR s.subject_ref ILIKE v_like)
      ORDER BY s.created_at DESC LIMIT c_limit)
    UNION
    (SELECT 'appointment', a.id FROM appointments a
      WHERE public.normalize_phone(a.client_phone) = v_phone
        AND (p_business IS NULL OR a.business_id = p_business)
      ORDER BY a.created_at DESC LIMIT c_limit)
    UNION
    (SELECT 'appointment', a.id FROM appointments a
      WHERE a.business_id = p_business AND (v_text = '' OR a.client_name ILIKE v_like)
      ORDER BY a.created_at DESC LIMIT c_limit)
  ), found AS (
    SELECT h.t AS entity_type, o.id AS entity_id, upper(left(o.id::text, 8)) AS ref, o.business_id,
           o.customer_name AS client_name, o.customer_phone AS client_phone, o.status,
           o.delivery_status, o.total, o.source, o.created_at
      FROM hits h JOIN orders o ON h.t = 'order' AND o.id = h.id
    UNION ALL
    SELECT h.t, s.id, 'OT-' || s.order_number, s.business_id, s.client_name, s.client_phone, s.status,
           NULL, s.total, s.source, s.created_at
      FROM hits h JOIN service_orders s ON h.t = 'service_order' AND s.id = h.id
    UNION ALL
    SELECT h.t, a.id, 'RDV', a.business_id, a.client_name, a.client_phone, a.status,
           NULL, NULL, NULL, a.created_at
      FROM hits h JOIN appointments a ON h.t = 'appointment' AND a.id = h.id
    UNION ALL
    -- Supprimés : retrouvés par référence, ou dans la boutique choisie
    SELECT e.entity_type, e.entity_id,
           CASE WHEN e.details #>> '{snapshot,order_number}' IS NOT NULL
                THEN 'OT-' || (e.details #>> '{snapshot,order_number}')
                ELSE upper(left(e.entity_id::text, 8)) END,
           e.business_id,
           coalesce(e.details #>> '{snapshot,customer_name}', e.details #>> '{snapshot,client_name}'),
           coalesce(e.details #>> '{snapshot,customer_phone}', e.details #>> '{snapshot,client_phone}'),
           'deleted', NULL, (e.details #>> '{snapshot,total}')::numeric, NULL, e.created_at
      FROM support_events e
     WHERE e.event = 'deleted'
       AND ((e.business_id = p_business AND v_text = '')
            OR ((p_business IS NULL OR e.business_id = p_business)
                AND (e.entity_id BETWEEN v_from AND v_to
                     OR e.details #>> '{snapshot,order_number}' = v_number::text)))
  ), top AS (
    SELECT r.*, b.name AS business_name, b.currency
      FROM found r JOIN businesses b ON b.id = r.business_id
     ORDER BY r.created_at DESC LIMIT 60
  )
  SELECT coalesce(jsonb_agg(to_jsonb(top) ORDER BY top.created_at DESC), '[]'::jsonb) INTO v_result FROM top;
  RETURN v_result;
END;
$$;

-- Dossier complet d'une commande / d'un ordre / d'un rendez-vous
CREATE OR REPLACE FUNCTION public.admin_support_case(p_type text, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_entity   jsonb;
  v_items    jsonb := '[]'::jsonb;
  v_business uuid;
  v_created  timestamptz;
  v_author   text;
  v_events   jsonb;
BEGIN
  PERFORM public._assert_superadmin();

  IF p_type = 'order' THEN
    SELECT jsonb_build_object(
             'ref', upper(left(o.id::text, 8)), 'status', o.status, 'delivery_status', o.delivery_status,
             'total', o.total, 'amount_paid', o.amount_paid,
             'client_name', o.customer_name, 'client_phone', o.customer_phone, 'source', o.source,
             'notes', o.notes, 'delivery_address', o.delivery_address, 'delivered_at', o.delivered_at,
             'requested_payment_method', o.requested_payment_method,
             'livreur', (SELECT l.name FROM livreurs l WHERE l.id = o.livreur_id)),
           o.business_id, o.created_at, (SELECT full_name FROM users WHERE id = o.cashier_id)
      INTO v_entity, v_business, v_created, v_author
      FROM orders o WHERE o.id = p_id;
    SELECT coalesce(jsonb_agg(jsonb_build_object('name', i.name, 'quantity', i.quantity, 'total', i.total)), '[]'::jsonb)
      INTO v_items FROM order_items i WHERE i.order_id = p_id;
    -- Commande en ligne : passée par le client (cashier_id = compte technique)
    IF v_entity ->> 'source' = 'boutique' THEN
      v_author := NULL;
    END IF;
  ELSIF p_type = 'service_order' THEN
    SELECT jsonb_build_object(
             'ref', 'OT-' || s.order_number, 'status', s.status, 'total', s.total, 'amount_paid', s.paid_amount,
             'client_name', s.client_name, 'client_phone', s.client_phone,
             'source', s.source, 'notes', s.notes, 'subject', concat_ws(' · ', s.subject_ref, s.subject_info),
             'assigned_name', s.assigned_name, 'started_at', s.started_at, 'finished_at', s.finished_at,
             'paid_at', s.paid_at, 'cancelled_at', s.cancelled_at,
             -- Le client a-t-il ouvert son suivi ?
             'tracking_views', (SELECT coalesce(sum(t.view_count), 0) FROM client_tracking_tokens t
                                 WHERE t.service_order_id = s.id),
             'tracking_last_viewed', (SELECT max(t.last_viewed) FROM client_tracking_tokens t
                                       WHERE t.service_order_id = s.id)),
           s.business_id, s.created_at, (SELECT full_name FROM users WHERE id = s.created_by)
      INTO v_entity, v_business, v_created, v_author
      FROM service_orders s WHERE s.id = p_id;
    SELECT coalesce(jsonb_agg(jsonb_build_object('name', i.name, 'quantity', i.quantity, 'total', i.total)), '[]'::jsonb)
      INTO v_items FROM service_order_items i WHERE i.order_id = p_id;
  ELSIF p_type = 'appointment' THEN
    SELECT jsonb_build_object(
             'ref', 'RDV', 'status', a.status, 'client_name', a.client_name, 'client_phone', a.client_phone,
             'subject', a.service_name, 'notes', a.client_note,
             'requested_date', a.requested_date, 'scheduled_at', a.scheduled_at),
           a.business_id, a.created_at, NULL
      INTO v_entity, v_business, v_created, v_author
      FROM appointments a WHERE a.id = p_id;
  ELSE
    RAISE EXCEPTION 'Type de dossier inconnu';
  END IF;

  IF v_business IS NULL THEN
    -- Supprimé : il reste ce que le journal en a gardé
    SELECT jsonb_build_object(
             'ref', coalesce('OT-' || (e.details #>> '{snapshot,order_number}'), upper(left(p_id::text, 8))),
             'status', 'deleted', 'total', e.details #> '{snapshot,total}',
             'client_name', coalesce(e.details #> '{snapshot,customer_name}', e.details #> '{snapshot,client_name}'),
             'client_phone', coalesce(e.details #> '{snapshot,customer_phone}', e.details #> '{snapshot,client_phone}')),
           e.business_id, coalesce((e.details #>> '{snapshot,created_at}')::timestamptz, e.created_at), NULL
      INTO v_entity, v_business, v_created, v_author
      FROM support_events e
     WHERE e.entity_type = p_type AND e.entity_id = p_id AND e.event = 'deleted'
     ORDER BY e.created_at DESC LIMIT 1;
    IF v_business IS NULL THEN
      RETURN NULL;
    END IF;
  END IF;

  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.at, x.rank), '[]'::jsonb) INTO v_events
    FROM (
      SELECT v_created AS at, 0 AS rank, 'created'::text AS event, v_author AS actor_name,
             (CASE WHEN v_author IS NOT NULL THEN 'member'
                   WHEN p_type = 'appointment' OR v_entity ->> 'source' IN ('boutique', 'online', 'public')
                   THEN 'client' END)::text AS actor_kind,
             '{}'::jsonb AS details
      UNION ALL
      SELECT e.created_at, 2, e.event, e.actor_name, e.actor_kind, e.details
        FROM support_events e WHERE e.entity_type = p_type AND e.entity_id = p_id
      UNION ALL
      SELECT p.paid_at, 1, 'payment', NULL, NULL,
             jsonb_build_object('amount', p.amount, 'method', p.method, 'reference', p.reference)
        FROM payments p WHERE p_type = 'order' AND p.order_id = p_id
      UNION ALL
      SELECT r.refunded_at, 1, 'refund', u.full_name, 'member',
             jsonb_build_object('amount', r.amount, 'reason', r.reason)
        FROM refunds r LEFT JOIN users u ON u.id = r.refunded_by
       WHERE p_type = 'order' AND r.order_id = p_id
      UNION ALL
      SELECT n.sent_at, 3, 'client_notified', NULL, 'server', jsonb_build_object('state', n.state)
        FROM client_order_notifications n WHERE p_type = 'order' AND n.order_id = p_id
      UNION ALL
      SELECT v.created_at, 3, 'review', v.author_name, 'client',
             jsonb_build_object('rating', v.rating, 'comment', v.comment)
        FROM business_reviews v
       WHERE v.source_id = p_id
         AND v.source = CASE p_type WHEN 'order' THEN 'boutique_order' ELSE p_type END
      UNION ALL
      -- Journal de la boutique : ce que les triggers ne savent pas (motif,
      -- remise…) et tout l'historique d'avant cette migration
      SELECT l.created_at, 4, 'log', coalesce(l.user_name, u.full_name), 'member',
             (CASE WHEN jsonb_typeof(l.metadata) = 'object' THEN l.metadata ELSE '{}'::jsonb END)
               || jsonb_build_object('action', l.action)
        FROM activity_logs l LEFT JOIN users u ON u.id = l.user_id
       WHERE l.business_id = v_business AND l.entity_id::text = p_id::text
         AND l.action NOT IN ('order.created', 'service_order.created')
         AND NOT (l.action = 'service_order.status_updated' AND EXISTS (
               SELECT 1 FROM support_events e
                WHERE e.entity_type = p_type AND e.entity_id = p_id AND e.details ? 'status'
                  AND e.created_at BETWEEN l.created_at - INTERVAL '1 minute'
                                       AND l.created_at + INTERVAL '1 minute'))
    ) x;

  RETURN jsonb_build_object(
    'entity_type', p_type, 'entity_id', p_id, 'created_at', v_created,
    'entity', v_entity, 'items', v_items, 'events', v_events,
    -- Noms des livreurs cités dans le journal (livreur_id)
    'livreurs', CASE WHEN p_type = 'order' THEN coalesce(
      (SELECT jsonb_object_agg(l.id, l.name) FROM livreurs l WHERE l.business_id = v_business), '{}'::jsonb) END,
    'business', (SELECT jsonb_build_object('id', b.id, 'name', b.name, 'phone', b.phone, 'email', b.email,
                                           'currency', b.currency,
                                           'owner_name', u.full_name, 'owner_email', u.email)
                   FROM businesses b LEFT JOIN users u ON u.id = b.owner_id WHERE b.id = v_business));
END;
$$;

-- Note interne d'ELM sur un dossier (jamais visible de la boutique ni du client)
CREATE OR REPLACE FUNCTION public.admin_support_note(p_type text, p_id uuid, p_text text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
BEGIN
  PERFORM public._assert_superadmin();
  IF char_length(btrim(coalesce(p_text, ''))) NOT BETWEEN 2 AND 2000 THEN
    RAISE EXCEPTION 'Note vide ou trop longue (2000 caractères maximum)';
  END IF;
  v_business := CASE p_type
    WHEN 'order'         THEN (SELECT business_id FROM orders         WHERE id = p_id)
    WHEN 'service_order' THEN (SELECT business_id FROM service_orders WHERE id = p_id)
    WHEN 'appointment'   THEN (SELECT business_id FROM appointments   WHERE id = p_id)
  END;
  v_business := coalesce(v_business, (SELECT business_id FROM support_events
                                       WHERE entity_type = p_type AND entity_id = p_id LIMIT 1));
  IF v_business IS NULL THEN
    RAISE EXCEPTION 'Dossier introuvable';
  END IF;
  INSERT INTO support_events (business_id, entity_type, entity_id, event, details, actor_id, actor_name, actor_kind)
  VALUES (v_business, p_type, p_id, 'note', jsonb_build_object('text', btrim(p_text)), auth.uid(),
          (SELECT full_name FROM users WHERE id = auth.uid()), 'elm');
END;
$$;

-- ── 5. Droits ───────────────────────────────────────────────────────────────
-- PostgreSQL donne EXECUTE à PUBLIC par défaut : retiré partout

REVOKE ALL ON FUNCTION public._assert_superadmin()                        FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._broadcast_recipients(text, text, uuid)     FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.broadcast_claim(uuid, integer)              FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.broadcast_record(uuid, integer, integer)    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._support_log(uuid, text, uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._support_track()                            FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._support_track_payment()                    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.broadcast_claim(uuid, integer)           TO service_role;
GRANT EXECUTE ON FUNCTION public.broadcast_record(uuid, integer, integer) TO service_role;

REVOKE ALL ON FUNCTION public.admin_app_stats()                               FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_app_clients(text, text, integer, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_app_client(uuid)                          FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_app_partners(text, integer, integer)      FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_broadcast_preview(text, text, uuid)       FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_broadcast_create(text, text, text, text, text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_broadcast_cancel(uuid)                    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_support_search(text, uuid)                FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_support_case(text, uuid)                  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_support_note(text, uuid, text)            FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.moderate_business_review(uuid, text, text)      FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.admin_app_stats()                               TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_app_clients(text, text, integer, integer) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_app_client(uuid)                          TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_app_partners(text, integer, integer)      TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_broadcast_preview(text, text, uuid)       TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_broadcast_create(text, text, text, text, text, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_broadcast_cancel(uuid)                    TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_support_search(text, uuid)                TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_support_case(text, uuid)                  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_support_note(text, uuid, text)            TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.is_superadmin()                TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_news(text, boolean) TO anon, authenticated, service_role;
