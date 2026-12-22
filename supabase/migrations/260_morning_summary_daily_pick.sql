-- ============================================================================
-- Migration 260 : résumé du matin des boutiques + « À la une »
--
-- But : une raison d'ouvrir l'espace partenaire chaque jour, utile et sans bruit.
--
-- 1. « À la une » : chaque jour, l'app propose UN produit OU UNE prestation à partager
--    en Statut WhatsApp (visuel 1080×1920 déjà dessiné par l'app : photo du produit,
--    logo pour une prestation). Même nom pour tous les types d'établissement.
--    Règle dans _daily_pick_candidates SEULEMENT (l'app lit daily_pick) :
--      produit en ligne, avec photo, disponible (stock non suivi, stock > 0 ou une
--      option en stock), ou prestation en ligne ; d'abord les nouveautés (< 7 j)
--      jamais partagées, puis les jamais partagées, puis celles partagées il y a plus
--      de 14 jours, puis les autres (le plus ancien partage d'abord). Ordre mélangé
--      chaque jour (md5 id + jour), jour = jour local (businesses.timezone).
--      Avant tout : un élément proposé par le résumé des 3 jours PRÉCÉDENTS passe après
--      les autres (shop_morning_summaries.pick_id). Les versions 1.3.0 de l'app partagent
--      depuis la fiche publique, sans record_offer_share : sans cette règle, la même
--      nouveauté reviendrait 7 matins de suite. Le jour même ne compte pas : la carte de
--      l'app montre l'élément annoncé par la notification.
--    offer_shares garde chaque partage fait depuis l'app (record_offer_share : carte
--    « À la une » ou bouton « Partager » d'un produit / d'une prestation) : la rotation
--    en tient compte pour toute l'équipe, et c'est la mesure d'usage de la fonction.
--
-- 2. Résumé du matin : send_morning_summaries() (pg_cron, toutes les 15 min) envoie
--    entre 8 h et 10 h, heure de la boutique, UN push par boutique et par jour
--    (shop_morning_summaries) aux téléphones de l'espace partenaire
--    (partner_push_devices, owner / admin / manager, comme shop_alert_recipients) :
--    ventes d'hier (même règle que partner_dashboard), commandes à traiter (même
--    règle que l'onglet Commandes), rendez-vous à confirmer, avis sans réponse,
--    problèmes clients ouverts, et l'élément « À la une ». Le texte est écrit par
--    /api/client-push/shop-alert (kind 'morning_summary'), qui relit tout par
--    morning_summary_payload.
--    - Les montants ne vont qu'aux comptes qui ont view_analytics
--      (_user_can, même règle que _member_can pour un AUTRE utilisateur) ; les autres
--      reçoivent le résumé sans chiffres de vente.
--    - Désactivable par compte et par boutique (set_morning_summary).
--    - Rien si la boutique est fermée (shop_takes_orders, 253) ou n'a rien à dire.
--    Web Push du dashboard : non (webUrl null), l'app seulement.
--
-- 3. Boutiques SANS VENTE depuis 14 jours (ou jamais) : le résumé devient un
--    « coup de pouce », UNE action concrète choisie par _morning_tip, dans l'ordre :
--      first_offer  aucun produit ni prestation en ligne
--      add_phone    pas de téléphone dans « Ma boutique » (les clients ne peuvent pas joindre)
--      add_photo    des produits en ligne, aucun avec photo
--      puis en alternance : invite_clients (mardi, vendredi) / share_pick (« À la une »
--      en statut) / share_shop (lien de la boutique en statut, rien à mettre à la une).
--    Le texte et l'écran ouvert sont dans renderer/lib/morning-summary.ts.
--    Fréquence (pour ne pas lasser) :
--      boutique créée il y a moins de 14 jours, ou qui partage encore : chaque jour ;
--      endormie (ni vente ni partage depuis 14 jours) : lundi et jeudi ;
--      endormie ET aucun téléphone de l'équipe vu depuis 30 jours : le lundi seulement.
--
-- À appliquer APRÈS la 259. Rejouable.
-- ============================================================================

-- ── Tables ──────────────────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.offer_shares (
  id          bigserial   PRIMARY KEY,
  business_id uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  -- product : products.id ; service : service_catalog.id (pas de clé étrangère : deux tables)
  kind        text        NOT NULL CHECK (kind IN ('product', 'service')),
  item_id     uuid        NOT NULL,
  user_id     uuid        REFERENCES public.users(id) ON DELETE SET NULL,
  -- true : partagé depuis la carte « À la une »
  daily       boolean     NOT NULL DEFAULT false,
  shared_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_offer_shares_business
  ON public.offer_shares (business_id, shared_at DESC);
CREATE INDEX IF NOT EXISTS idx_offer_shares_item
  ON public.offer_shares (item_id, shared_at DESC);
-- Fonctions seulement
ALTER TABLE public.offer_shares ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.offer_shares FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.offer_shares TO service_role;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;

CREATE TABLE IF NOT EXISTS public.shop_morning_summaries (
  business_id uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  day         date        NOT NULL,
  sent_at     timestamptz NOT NULL DEFAULT now(),
  -- Élément « À la une » annoncé ce jour-là (rotation, voir l'en-tête)
  pick_id     uuid,
  PRIMARY KEY (business_id, day)
);
ALTER TABLE public.shop_morning_summaries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.shop_morning_summaries FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.shop_morning_summaries TO service_role;

-- Comptes qui ne veulent pas du résumé pour cette boutique
CREATE TABLE IF NOT EXISTS public.morning_summary_optouts (
  user_id     uuid        NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  business_id uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, business_id)
);
ALTER TABLE public.morning_summary_optouts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.morning_summary_optouts FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.morning_summary_optouts TO service_role;

-- ── Aides ───────────────────────────────────────────────────────────────────

-- Fuseau d'un établissement ; vide ou inconnu : Dakar (comme _shop_local_time, 252)
CREATE OR REPLACE FUNCTION public._shop_timezone(p_timezone text)
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_tz text := coalesce(nullif(btrim(p_timezone), ''), 'Africa/Dakar');
BEGIN
  PERFORM now() AT TIME ZONE v_tz;
  RETURN v_tz;
EXCEPTION WHEN invalid_parameter_value THEN
  RETURN 'Africa/Dakar';
END;
$$;
REVOKE ALL ON FUNCTION public._shop_timezone(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._shop_timezone(text) TO service_role;

-- _member_can (236) pour un utilisateur DONNÉ (pas l'appelant) : droit personnalisé,
-- sinon rôle. Le propriétaire (businesses.owner_id) compte comme 'owner'.
CREATE OR REPLACE FUNCTION public._user_can(
  p_business_id   uuid,
  p_user_id       uuid,
  p_permission    text,
  p_default_roles text[]
) RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH r AS (
    SELECT coalesce(
      (SELECT bm.role FROM business_members bm
        WHERE bm.business_id = p_business_id AND bm.user_id = p_user_id LIMIT 1),
      (SELECT 'owner' FROM businesses b WHERE b.id = p_business_id AND b.owner_id = p_user_id)
    ) AS role
  )
  SELECT CASE
    WHEN p_user_id IS NULL OR (SELECT role FROM r) IS NULL THEN false
    ELSE coalesce(
      (SELECT o.granted FROM member_permission_overrides o
        WHERE o.business_id = p_business_id AND o.user_id = p_user_id AND o.permission = p_permission),
      (SELECT role FROM r) = ANY (p_default_roles)
    )
  END;
$$;
REVOKE ALL ON FUNCTION public._user_can(uuid, uuid, text, text[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._user_can(uuid, uuid, text, text[]) TO service_role;

-- ── 1. « À la une » ─────────────────────────────────────────────────────────

-- Candidats du jour p_day, dans l'ordre. LA règle de « À la une ».
CREATE OR REPLACE FUNCTION public._daily_pick_candidates(
  p_business_id uuid,
  p_day         date,
  p_limit       integer DEFAULT 5
) RETURNS TABLE (kind text, item_id uuid, item_name text, reason text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH eligible AS (
    SELECT 'product'::text AS k, p.id, p.name, p.created_at
      FROM products p
     WHERE p.business_id = p_business_id
       AND p.is_active
       AND nullif(btrim(p.image_url), '') IS NOT NULL
       AND (
         NOT p.track_stock
         OR coalesce(p.stock, 0) > 0
         OR EXISTS (
           SELECT 1
             FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p.variants) = 'array' THEN p.variants ELSE '[]'::jsonb END) v
            WHERE (v->>'stock') ~ '^[0-9]+(\.[0-9]+)?$' AND (v->>'stock')::numeric > 0
         )
       )
    UNION ALL
    SELECT 'service'::text, sc.id, sc.name, coalesce(sc.created_at, '-infinity'::timestamptz)
      FROM service_catalog sc
     WHERE sc.business_id = p_business_id AND sc.is_active
  ), ranked AS (
    SELECT e.*,
           (SELECT max(s.shared_at) FROM offer_shares s WHERE s.item_id = e.id) AS last_shared,
           EXISTS (
             SELECT 1 FROM shop_morning_summaries m
              WHERE m.business_id = p_business_id AND m.pick_id = e.id
                AND m.day < p_day AND m.day >= p_day - 3
           ) AS proposed_recently
      FROM eligible e
  ), tiered AS (
    SELECT r.*,
           CASE
             WHEN r.last_shared IS NULL AND r.created_at >= (p_day - 7)::timestamptz THEN 0
             WHEN r.last_shared IS NULL THEN 1
             WHEN r.last_shared < (p_day - 14)::timestamptz THEN 2
             ELSE 3
           END AS tier
      FROM ranked r
  )
  SELECT t.k, t.id, t.name,
         CASE t.tier WHEN 0 THEN 'new' WHEN 1 THEN 'never_shared' ELSE 'rotation' END
    FROM tiered t
   ORDER BY t.proposed_recently,
            t.tier,
            CASE WHEN t.tier = 0 THEN t.created_at END DESC NULLS LAST,
            CASE WHEN t.tier = 3 THEN t.last_shared END ASC NULLS LAST,
            md5(t.id::text || p_day::text)
   LIMIT greatest(coalesce(p_limit, 5), 1);
$$;
REVOKE ALL ON FUNCTION public._daily_pick_candidates(uuid, date, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._daily_pick_candidates(uuid, date, integer) TO service_role;

-- Pour l'app : { day, shared_today: {kind, id} | null, candidates: [{kind, id, reason}] }.
-- shared_today : l'élément « À la une » déjà partagé aujourd'hui (la carte reste sur lui).
CREATE OR REPLACE FUNCTION public.daily_pick(p_business_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tz     text;
  v_day    date;
  v_shared jsonb;
BEGIN
  IF NOT public._is_client_app_manager(p_business_id, auth.uid()) THEN
    RAISE EXCEPTION 'Réservé aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege', HINT = 'not_manager';
  END IF;
  SELECT public._shop_timezone(b.timezone) INTO v_tz FROM businesses b WHERE b.id = p_business_id;
  v_day := (now() AT TIME ZONE v_tz)::date;

  SELECT jsonb_build_object('kind', s.kind, 'id', s.item_id) INTO v_shared
    FROM offer_shares s
   WHERE s.business_id = p_business_id AND s.daily
     AND (s.shared_at AT TIME ZONE v_tz)::date = v_day
   ORDER BY s.shared_at DESC
   LIMIT 1;

  RETURN jsonb_build_object(
    'day', v_day,
    'shared_today', v_shared,
    'candidates', coalesce((
      SELECT jsonb_agg(jsonb_build_object('kind', c.kind, 'id', c.item_id, 'reason', c.reason))
        FROM public._daily_pick_candidates(p_business_id, v_day, 5) c
    ), '[]'::jsonb)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.daily_pick(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.daily_pick(uuid) TO authenticated, service_role;

-- Partage fait depuis l'app (owner / admin / manager). Deux partages du même élément
-- à moins d'une minute : un seul (double toucher, partage relancé).
CREATE OR REPLACE FUNCTION public.record_offer_share(
  p_business_id uuid,
  p_kind        text,
  p_item_id     uuid,
  p_daily       boolean DEFAULT false
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public._is_client_app_manager(p_business_id, auth.uid()) THEN
    RAISE EXCEPTION 'Réservé aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege', HINT = 'not_manager';
  END IF;
  IF NOT (
    (p_kind = 'product' AND EXISTS (SELECT 1 FROM products WHERE id = p_item_id AND business_id = p_business_id))
    OR (p_kind = 'service' AND EXISTS (SELECT 1 FROM service_catalog WHERE id = p_item_id AND business_id = p_business_id))
  ) THEN
    RAISE EXCEPTION 'Élément introuvable' USING ERRCODE = 'no_data_found', HINT = 'item_not_found';
  END IF;
  IF EXISTS (
    SELECT 1 FROM offer_shares
     WHERE item_id = p_item_id AND user_id = auth.uid()
       AND shared_at > now() - interval '1 minute'
  ) THEN
    -- Déjà noté : seul « À la une » peut être ajouté à un partage récent
    UPDATE offer_shares SET daily = true
     WHERE p_daily AND item_id = p_item_id AND user_id = auth.uid()
       AND shared_at > now() - interval '1 minute';
    RETURN;
  END IF;
  INSERT INTO offer_shares (business_id, kind, item_id, user_id, daily)
  VALUES (p_business_id, p_kind, p_item_id, auth.uid(), coalesce(p_daily, false));
END;
$$;
REVOKE ALL ON FUNCTION public.record_offer_share(uuid, text, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_offer_share(uuid, text, uuid, boolean) TO authenticated, service_role;

-- ── 2. Réglage du résumé du matin ───────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.morning_summary_enabled(p_business_id uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public._is_client_app_manager(p_business_id, auth.uid()) THEN
    RAISE EXCEPTION 'Réservé aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege', HINT = 'not_manager';
  END IF;
  RETURN NOT EXISTS (
    SELECT 1 FROM morning_summary_optouts WHERE user_id = auth.uid() AND business_id = p_business_id
  );
END;
$$;
REVOKE ALL ON FUNCTION public.morning_summary_enabled(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.morning_summary_enabled(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.set_morning_summary(p_business_id uuid, p_enabled boolean)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public._is_client_app_manager(p_business_id, auth.uid()) THEN
    RAISE EXCEPTION 'Réservé aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege', HINT = 'not_manager';
  END IF;
  IF coalesce(p_enabled, true) THEN
    DELETE FROM morning_summary_optouts WHERE user_id = auth.uid() AND business_id = p_business_id;
  ELSE
    INSERT INTO morning_summary_optouts (user_id, business_id) VALUES (auth.uid(), p_business_id)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN coalesce(p_enabled, true);
END;
$$;
REVOKE ALL ON FUNCTION public.set_morning_summary(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_morning_summary(uuid, boolean) TO authenticated, service_role;

-- ── 3. Contenu du résumé ────────────────────────────────────────────────────

-- Ventes d'une journée locale : même règle que partner_dashboard (236)
CREATE OR REPLACE FUNCTION public._shop_day_sales(p_business_id uuid, p_day date, p_tz text)
RETURNS TABLE (total numeric, sales integer)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH bounds AS (
    SELECT (p_day::timestamp AT TIME ZONE p_tz) AS t0, ((p_day + 1)::timestamp AT TIME ZONE p_tz) AS t1
  ), s AS (
    SELECT o.total::numeric AS amount
      FROM orders o, bounds
     WHERE o.business_id = p_business_id AND o.status = 'paid'
       AND o.created_at >= bounds.t0 AND o.created_at < bounds.t1
    UNION ALL
    SELECT coalesce(so.paid_amount, so.total)::numeric
      FROM service_orders so, bounds
     WHERE so.business_id = p_business_id AND so.status = 'paye'
       AND so.paid_at >= bounds.t0 AND so.paid_at < bounds.t1
  )
  SELECT coalesce(sum(amount), 0), count(*)::integer FROM s;
$$;
REVOKE ALL ON FUNCTION public._shop_day_sales(uuid, date, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._shop_day_sales(uuid, date, text) TO service_role;

-- Coup de pouce d'une boutique sans vente depuis 14 jours (null : elle vend).
-- Ordre et alternance : voir l'en-tête.
CREATE OR REPLACE FUNCTION public._morning_tip(p_business_id uuid, p_day date, p_has_pick boolean)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_since    timestamptz := (p_day - 14)::timestamptz;
  v_products integer;
  v_photos   integer;
  v_services integer;
  v_phone    text;
BEGIN
  IF EXISTS (SELECT 1 FROM orders o
              WHERE o.business_id = p_business_id AND o.status = 'paid' AND o.created_at >= v_since)
     OR EXISTS (SELECT 1 FROM service_orders so
                 WHERE so.business_id = p_business_id AND so.status = 'paye' AND so.paid_at >= v_since) THEN
    RETURN NULL;
  END IF;

  SELECT count(*), count(*) FILTER (WHERE nullif(btrim(image_url), '') IS NOT NULL)
    INTO v_products, v_photos
    FROM products WHERE business_id = p_business_id AND is_active;
  SELECT count(*) INTO v_services FROM service_catalog WHERE business_id = p_business_id AND is_active;
  SELECT phone INTO v_phone FROM businesses WHERE id = p_business_id;

  IF v_products = 0 AND v_services = 0 THEN RETURN 'first_offer'; END IF;
  IF nullif(btrim(v_phone), '') IS NULL THEN RETURN 'add_phone'; END IF;
  IF v_products > 0 AND v_photos = 0 THEN RETURN 'add_photo'; END IF;
  IF extract(isodow FROM p_day) IN (2, 5) THEN RETURN 'invite_clients'; END IF;
  RETURN CASE WHEN p_has_pick THEN 'share_pick' ELSE 'share_shop' END;
END;
$$;
REVOKE ALL ON FUNCTION public._morning_tip(uuid, date, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._morning_tip(uuid, date, boolean) TO service_role;

-- Résumé du jour p_day (ventes de la veille). null : boutique inconnue.
CREATE OR REPLACE FUNCTION public._morning_summary(p_business_id uuid, p_day date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  b          record;
  v_tz       text;
  v_y        record;
  v_lw       record;
  v_orders   integer;
  v_rdv      integer;
  v_reviews  integer;
  v_problems integer;
  v_pick     record;
BEGIN
  SELECT id, name, currency, timezone INTO b FROM businesses WHERE id = p_business_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_tz := public._shop_timezone(b.timezone);

  SELECT * INTO v_y  FROM public._shop_day_sales(p_business_id, p_day - 1, v_tz);
  SELECT * INTO v_lw FROM public._shop_day_sales(p_business_id, p_day - 8, v_tz);

  -- Onglet Commandes « À traiter » (openBoutiqueOrders) : à encaisser ou à remettre
  SELECT count(*) INTO v_orders
    FROM orders o
   WHERE o.business_id = p_business_id AND o.source = 'boutique'
     AND o.status IN ('pending', 'paid')
     AND (o.status = 'pending' OR o.delivery_status IS NULL OR o.delivery_status <> 'delivered');

  -- Demandes encore valables (246 : le jour demandé n'est pas passé)
  SELECT count(*) INTO v_rdv
    FROM appointments a
   WHERE a.business_id = p_business_id AND a.status = 'requested' AND a.requested_date >= p_day;

  SELECT count(*) INTO v_reviews
    FROM business_reviews r
   WHERE r.business_id = p_business_id AND r.reply IS NULL AND r.hidden_at IS NULL;

  SELECT count(*) INTO v_problems
    FROM order_problems pb
   WHERE pb.business_id = p_business_id AND pb.status = 'open';

  SELECT c.kind, c.item_id, c.item_name INTO v_pick
    FROM public._daily_pick_candidates(p_business_id, p_day, 1) c;

  RETURN jsonb_build_object(
    'business_id',     b.id,
    'business_name',   b.name,
    'currency',        coalesce(nullif(b.currency, ''), 'XOF'),
    'day',             p_day,
    'yesterday',       p_day - 1,
    'sales_total',     v_y.total,
    'sales_count',     v_y.sales,
    'last_week_total', v_lw.total,
    'orders_todo',     v_orders,
    'appointments_todo', v_rdv,
    'reviews_todo',    v_reviews,
    'problems_todo',   v_problems,
    'pick', CASE WHEN v_pick.item_id IS NOT NULL
                 THEN jsonb_build_object('kind', v_pick.kind, 'id', v_pick.item_id, 'name', v_pick.item_name) END,
    'tip', public._morning_tip(p_business_id, p_day, v_pick.item_id IS NOT NULL)
  );
END;
$$;
REVOKE ALL ON FUNCTION public._morning_summary(uuid, date) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._morning_summary(uuid, date) TO service_role;

-- Appelée par /api/client-push/shop-alert : résumé + téléphones, séparés selon le droit
-- de voir les ventes (view_analytics). Comptes désinscrits exclus.
CREATE OR REPLACE FUNCTION public.morning_summary_payload(p_business_id uuid, p_day date)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH devices AS (
    SELECT DISTINCT d.fcm_token,
           public._user_can(p_business_id, d.user_id, 'view_analytics', ARRAY['manager', 'admin', 'owner']) AS figures
      FROM partner_push_devices d
     WHERE d.business_id = p_business_id
       AND public._is_client_app_manager(p_business_id, d.user_id)
       AND NOT EXISTS (
         SELECT 1 FROM morning_summary_optouts x
          WHERE x.user_id = d.user_id AND x.business_id = p_business_id
       )
  )
  SELECT jsonb_build_object(
    'summary', public._morning_summary(p_business_id, p_day),
    'with_figures',    coalesce((SELECT jsonb_agg(fcm_token) FROM devices WHERE figures), '[]'::jsonb),
    'without_figures', coalesce((SELECT jsonb_agg(fcm_token) FROM devices WHERE NOT figures), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.morning_summary_payload(uuid, date) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.morning_summary_payload(uuid, date) TO service_role;

-- ── 4. Envoi planifié ───────────────────────────────────────────────────────

-- Renvoie le nombre de résumés envoyés. p_now : pour les tests.
CREATE OR REPLACE FUNCTION public.send_morning_summaries(p_now timestamptz DEFAULT now())
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r       record;
  v_tz    text;
  v_local timestamp;
  v_day   date;
  v_sum   jsonb;
  v_sent  integer := 0;
BEGIN
  FOR r IN
    SELECT b.id, b.timezone, b.created_at
      FROM businesses b
     WHERE EXISTS (
       SELECT 1 FROM partner_push_devices d
        WHERE d.business_id = b.id
          AND NOT EXISTS (
            SELECT 1 FROM morning_summary_optouts x WHERE x.user_id = d.user_id AND x.business_id = b.id
          )
     )
  LOOP
    v_tz    := public._shop_timezone(r.timezone);
    v_local := p_now AT TIME ZONE v_tz;
    CONTINUE WHEN v_local::time < time '08:00' OR v_local::time >= time '10:00';
    v_day := v_local::date;
    CONTINUE WHEN EXISTS (SELECT 1 FROM shop_morning_summaries WHERE business_id = r.id AND day = v_day);
    CONTINUE WHEN NOT public.shop_takes_orders(r.id);

    -- Boutique endormie (ni vente ni partage depuis 14 jours, créée depuis plus de
    -- 14 jours) : lundi et jeudi ; personne de l'équipe vu depuis 30 jours : lundi
    IF r.created_at < p_now - interval '14 days'
       AND NOT EXISTS (
         SELECT 1 FROM orders o
          WHERE o.business_id = r.id AND o.status = 'paid' AND o.created_at >= p_now - interval '14 days')
       AND NOT EXISTS (
         SELECT 1 FROM service_orders so
          WHERE so.business_id = r.id AND so.status = 'paye' AND so.paid_at >= p_now - interval '14 days')
       AND NOT EXISTS (
         SELECT 1 FROM offer_shares s WHERE s.business_id = r.id AND s.shared_at >= p_now - interval '14 days')
    THEN
      CONTINUE WHEN extract(isodow FROM v_day) NOT IN (1, 4);
      CONTINUE WHEN extract(isodow FROM v_day) <> 1 AND NOT EXISTS (
        SELECT 1 FROM partner_push_devices d
         WHERE d.business_id = r.id AND d.updated_at >= p_now - interval '30 days');
    END IF;

    v_sum := public._morning_summary(r.id, v_day);
    -- Rien à dire : pas de push
    CONTINUE WHEN v_sum IS NULL OR (
      (v_sum->>'sales_count')::int = 0
      AND (v_sum->>'orders_todo')::int = 0
      AND (v_sum->>'appointments_todo')::int = 0
      AND (v_sum->>'reviews_todo')::int = 0
      AND (v_sum->>'problems_todo')::int = 0
      AND coalesce(jsonb_typeof(v_sum->'pick'), 'null') = 'null'
      AND coalesce(jsonb_typeof(v_sum->'tip'), 'null') = 'null'
    );

    INSERT INTO shop_morning_summaries (business_id, day, pick_id)
    VALUES (r.id, v_day, (v_sum->'pick'->>'id')::uuid)
    ON CONFLICT DO NOTHING;
    CONTINUE WHEN NOT FOUND;
    PERFORM public._post_shop_alert(jsonb_build_object(
      'kind', 'morning_summary', 'businessId', r.id, 'day', v_day));
    v_sent := v_sent + 1;
    EXIT WHEN v_sent >= 300;  -- le reste au passage suivant (fenêtre de 2 h)
  END LOOP;
  RETURN v_sent;
END;
$$;
REVOKE ALL ON FUNCTION public.send_morning_summaries(timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.send_morning_summaries(timestamptz) TO service_role;

DO $cron$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobname) FROM cron.job WHERE jobname = 'morning-summaries';
    PERFORM cron.schedule('morning-summaries', '*/15 * * * *', 'SELECT public.send_morning_summaries()');
  ELSE
    RAISE NOTICE 'pg_cron absent : résumés du matin non planifiés';
  END IF;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'Résumés du matin non planifiés : %', SQLERRM;
END
$cron$;
