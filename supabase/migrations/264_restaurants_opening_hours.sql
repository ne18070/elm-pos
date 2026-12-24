-- ============================================================================
-- Migration 264 : restaurants dans l'annuaire + horaires d'ouverture
--
--   businesses.opening_hours : {"1": [{"from":"11:00","to":"15:00"},{"from":"19:00","to":"02:00"}], …}
--     Clés = jour ISO (1 lundi … 7 dimanche), jour absent = fermé, 1 à 3 plages par jour.
--     `to` <= `from` : la plage finit le lendemain ; heures égales = 24 h.
--     NULL = horaires non indiqués : rien n'est affiché, rien n'est refusé. PUBLIC.
--   Commandes en ligne hors horaires :
--     * restaurant : refusées (hint shop_hours), avec la prochaine ouverture. Tolérance de
--       10 min après la fermeture (commande en cours de saisie) et 5 min avant l'ouverture ;
--     * autres boutiques : acceptées, les pages disent qu'elles seront traitées à l'ouverture.
--   list_directory_businesses : filtre p_kind 'restaurant', colonnes is_restaurant,
--     opening_hours, utc_offset_min. 'boutique' ne renvoie plus les restaurants purs
--     (toujours dans « Tout », y compris pour les versions déjà installées de l'appli).
--
-- Même règle d'ouverture à trois endroits, à changer ensemble : _shop_open_at (ici),
-- buyer_app/lib/models/opening_hours.dart, domain/opening-hours.ts.
--
-- Pas de code devant le refus : les versions déjà installées l'affichent tel quel (254).
-- À appliquer APRÈS la 263. Rejouable.
-- ============================================================================

-- ─── 1. Format ────────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public._valid_opening_hours(p jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  d record;
  r jsonb;
BEGIN
  IF p IS NULL THEN RETURN true; END IF;
  -- {} serait « toujours fermé » : horaires retirés = NULL
  IF jsonb_typeof(p) <> 'object' OR p = '{}'::jsonb THEN RETURN false; END IF;
  FOR d IN SELECT key, value FROM jsonb_each(p) LOOP
    IF d.key !~ '^[1-7]$' OR jsonb_typeof(d.value) <> 'array' THEN RETURN false; END IF;
    IF jsonb_array_length(d.value) NOT BETWEEN 1 AND 3 THEN RETURN false; END IF;
    FOR r IN SELECT * FROM jsonb_array_elements(d.value) LOOP
      IF jsonb_typeof(r) <> 'object'
         OR COALESCE(r->>'from', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
         OR COALESCE(r->>'to', '')   !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' THEN
        RETURN false;
      END IF;
    END LOOP;
  END LOOP;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public._valid_opening_hours(jsonb) FROM PUBLIC, anon;
-- Appelée par la contrainte CHECK, avec les droits de celui qui modifie la fiche
GRANT EXECUTE ON FUNCTION public._valid_opening_hours(jsonb) TO authenticated, service_role;

ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS opening_hours jsonb;
ALTER TABLE public.businesses DROP CONSTRAINT IF EXISTS businesses_opening_hours_check;
ALTER TABLE public.businesses ADD  CONSTRAINT businesses_opening_hours_check
  CHECK (public._valid_opening_hours(opening_hours));

COMMENT ON COLUMN public.businesses.opening_hours IS
  'Horaires publics par jour ISO, NULL = non indiqués (migration 264)';

-- ─── 2. Heure locale et ouverture ─────────────────────────────────────────────

-- Fuseau illisible : celui par défaut, jamais une erreur qui bloquerait une commande
CREATE OR REPLACE FUNCTION public._shop_local_time(p_timezone text, p_at timestamptz)
RETURNS timestamp
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
BEGIN
  RETURN p_at AT TIME ZONE COALESCE(NULLIF(p_timezone, ''), 'Africa/Dakar');
EXCEPTION WHEN invalid_parameter_value THEN
  RETURN p_at AT TIME ZONE 'Africa/Dakar';
END;
$$;
REVOKE ALL ON FUNCTION public._shop_local_time(text, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._shop_local_time(text, timestamptz) TO service_role;

-- Colonne calculée PostgREST (select=…,utc_offset_min) : l'appli n'a pas de base de fuseaux
CREATE OR REPLACE FUNCTION public.utc_offset_min(b public.businesses)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT round(extract(epoch FROM public._shop_local_time(b.timezone, now()) - (now() AT TIME ZONE 'UTC')) / 60)::int;
$$;
REVOKE ALL ON FUNCTION public.utc_offset_min(public.businesses) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.utc_offset_min(public.businesses) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public._is_restaurant(p_type text, p_types text[])
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT COALESCE(p_type = 'restaurant', false) OR COALESCE('restaurant' = ANY (p_types), false);
$$;
REVOKE ALL ON FUNCTION public._is_restaurant(text, text[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._is_restaurant(text, text[]) TO service_role;

-- Plages en minutes depuis lundi 00:00 ; dimanche soir peut dépasser 10080 (une semaine)
CREATE OR REPLACE FUNCTION public._opening_ranges(p_hours jsonb)
RETURNS TABLE (start_min integer, end_min integer)
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT x.day + x.f, x.day + CASE WHEN x.t > x.f THEN x.t ELSE x.t + 1440 END
  FROM (
    SELECT (d.key::int - 1) * 1440 AS day,
           left(r->>'from', 2)::int * 60 + right(r->>'from', 2)::int AS f,
           left(r->>'to', 2)::int   * 60 + right(r->>'to', 2)::int   AS t
    FROM jsonb_each(p_hours) d, jsonb_array_elements(d.value) r
  ) x;
$$;
REVOKE ALL ON FUNCTION public._opening_ranges(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._opening_ranges(jsonb) TO service_role;

CREATE OR REPLACE FUNCTION public._week_minute(p_local timestamp)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT ((extract(isodow FROM p_local) - 1) * 1440
          + extract(hour FROM p_local) * 60 + extract(minute FROM p_local))::int;
$$;
REVOKE ALL ON FUNCTION public._week_minute(timestamp) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._week_minute(timestamp) TO service_role;

CREATE OR REPLACE FUNCTION public._shop_open_at(p_hours jsonb, p_local timestamp)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT p_hours IS NULL OR EXISTS (
    SELECT 1 FROM public._opening_ranges(p_hours) r, public._week_minute(p_local) m
    WHERE (m >= r.start_min AND m < r.end_min)
       OR (m + 10080 >= r.start_min AND m + 10080 < r.end_min)
  );
$$;
REVOKE ALL ON FUNCTION public._shop_open_at(jsonb, timestamp) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._shop_open_at(jsonb, timestamp) TO service_role;

-- « aujourd'hui à 19 h », « demain à 11 h 30 », « lundi à 11 h »
CREATE OR REPLACE FUNCTION public._shop_next_opening_label(p_hours jsonb, p_local timestamp)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  WITH now_min AS (SELECT public._week_minute(p_local) AS m),
  next AS (
    SELECT m, min(CASE WHEN r.start_min > m THEN r.start_min ELSE r.start_min + 10080 END) AS s
    FROM now_min, public._opening_ranges(p_hours) r
    GROUP BY m
  )
  SELECT CASE s / 1440 - m / 1440
           WHEN 0 THEN 'aujourd''hui'
           WHEN 1 THEN 'demain'
           ELSE (ARRAY['lundi','mardi','mercredi','jeudi','vendredi','samedi','dimanche'])[(s / 1440) % 7 + 1]
         END
         || ' à ' || (s % 1440) / 60 || ' h'
         || CASE WHEN s % 60 = 0 THEN '' ELSE ' ' || lpad((s % 60)::text, 2, '0') END
  FROM next;
$$;
REVOKE ALL ON FUNCTION public._shop_next_opening_label(jsonb, timestamp) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._shop_next_opening_label(jsonb, timestamp) TO service_role;

-- ─── 3. Restaurant fermé : pas de commande en ligne ───────────────────────────

CREATE OR REPLACE FUNCTION public._assert_restaurant_open()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  b       record;
  v_local timestamp;
BEGIN
  SELECT opening_hours, timezone INTO b FROM businesses
   WHERE id = NEW.business_id AND opening_hours IS NOT NULL AND public._is_restaurant(type, types);
  IF NOT FOUND THEN RETURN NEW; END IF;
  v_local := public._shop_local_time(b.timezone, now());
  IF NOT public._shop_open_at(b.opening_hours, v_local)
     AND NOT public._shop_open_at(b.opening_hours, v_local - interval '10 minutes')
     AND NOT public._shop_open_at(b.opening_hours, v_local + interval '5 minutes') THEN
    RAISE EXCEPTION 'Ce restaurant est fermé pour le moment. Vous pourrez commander dès l''ouverture, %.',
      public._shop_next_opening_label(b.opening_hours, v_local)
      USING ERRCODE = 'check_violation', HINT = 'shop_hours';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_restaurant_open() FROM PUBLIC, anon, authenticated;

-- Après trg_orders_shop_takes_orders (ordre alphabétique) : un abonnement expiré est dit d'abord
DROP TRIGGER IF EXISTS trg_orders_within_opening_hours ON public.orders;
CREATE TRIGGER trg_orders_within_opening_hours
  BEFORE INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.source = 'boutique')
  EXECUTE FUNCTION public._assert_restaurant_open();

-- ─── 4. Annuaire (corps repris de la 214) ─────────────────────────────────────

-- Nouvelles colonnes renvoyées : la fonction doit être recréée
DROP FUNCTION IF EXISTS public.list_directory_businesses(TEXT, TEXT, INTEGER, INTEGER, DOUBLE PRECISION, DOUBLE PRECISION);

CREATE OR REPLACE FUNCTION public.list_directory_businesses(
  p_search TEXT    DEFAULT NULL,
  p_kind   TEXT    DEFAULT NULL,   -- NULL = tout, 'restaurant', 'boutique' ou 'service'
  p_limit  INTEGER DEFAULT 30,
  p_offset INTEGER DEFAULT 0,
  p_lat    DOUBLE PRECISION DEFAULT NULL,   -- position du client : les plus proches d'abord
  p_lng    DOUBLE PRECISION DEFAULT NULL
)
RETURNS TABLE (
  id           UUID,
  name         TEXT,
  logo_url     TEXT,
  address      TEXT,
  public_slug  TEXT,
  has_products BOOLEAN,
  has_services BOOLEAN,
  highlights   TEXT[],
  cover_url    TEXT,
  rating_avg   NUMERIC,
  rating_count INTEGER,
  distance_m   INTEGER,          -- NULL sans position (du client ou de la boutique)
  is_restaurant  BOOLEAN,
  opening_hours  JSONB,          -- NULL = horaires non indiqués
  utc_offset_min INTEGER         -- heure locale de la boutique
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH listed AS (
    SELECT
      b.id, b.name, b.logo_url, b.address, b.public_slug,
      public._is_restaurant(b.type, b.types)                     AS is_restaurant,
      b.type = 'retail' OR 'retail' = ANY (b.types)              AS is_shop,
      b.opening_hours,
      public.utc_offset_min(b)                                   AS utc_offset_min,
      public._distance_m(p_lat, p_lng, b.latitude, b.longitude)  AS distance_m,
      EXISTS (SELECT 1 FROM products p
              WHERE p.business_id = b.id AND p.is_active)        AS has_products,
      EXISTS (SELECT 1 FROM service_catalog s
              WHERE s.business_id = b.id AND s.is_active)        AS has_services,
      -- Catégories des produits et prestations en ligne, les plus fournies d'abord
      ARRAY(
        SELECT c.label
        FROM (
          SELECT cat.name AS label, count(*) AS n
          FROM products p
          JOIN categories cat ON cat.id = p.category_id
          WHERE p.business_id = b.id AND p.is_active
          GROUP BY cat.name
          UNION ALL
          SELECT coalesce(sc.name, nullif(s.category, 'autre')) AS label, count(*) AS n
          FROM service_catalog s
          LEFT JOIN service_categories sc ON sc.id = s.category_id
          WHERE s.business_id = b.id AND s.is_active
          GROUP BY coalesce(sc.name, nullif(s.category, 'autre'))
        ) c
        WHERE nullif(trim(c.label), '') IS NOT NULL
        GROUP BY c.label
        ORDER BY sum(c.n) DESC, c.label
        LIMIT 3
      ) AS category_labels,
      -- Repli sans catégorie : les noms des derniers produits / prestations
      ARRAY(
        SELECT x.name
        FROM (
          SELECT p.name, p.created_at FROM products p
          WHERE p.business_id = b.id AND p.is_active
          UNION ALL
          SELECT s.name, s.created_at FROM service_catalog s
          WHERE s.business_id = b.id AND s.is_active
        ) x
        ORDER BY x.created_at DESC NULLS LAST
        LIMIT 3
      ) AS item_names,
      (SELECT p.image_url FROM products p
       WHERE p.business_id = b.id AND p.is_active AND nullif(p.image_url, '') IS NOT NULL
       ORDER BY p.created_at DESC NULLS LAST
       LIMIT 1)                                                   AS cover_url,
      rv.rating_avg,
      coalesce(rv.rating_count, 0)                                AS rating_count
    FROM businesses b
    LEFT JOIN LATERAL (
      SELECT round(avg(r.rating)::numeric, 1) AS rating_avg, count(*)::int AS rating_count
      FROM business_reviews r
      WHERE r.business_id = b.id AND r.hidden_at IS NULL AND r.held_at IS NULL
    ) rv ON true
    WHERE b.directory_listed
      AND NOT EXISTS (SELECT 1 FROM directory_suspensions ds WHERE ds.business_id = b.id)
      AND NOT EXISTS (SELECT 1 FROM organization_blocks ob WHERE ob.organization_id = b.organization_id)
  )
  SELECT
    l.id, l.name, l.logo_url, l.address, l.public_slug, l.has_products, l.has_services,
    CASE WHEN cardinality(l.category_labels) > 0 THEN l.category_labels ELSE l.item_names END,
    l.cover_url,
    l.rating_avg,
    l.rating_count,
    l.distance_m,
    l.is_restaurant,
    l.opening_hours,
    l.utc_offset_min
  FROM listed l
  WHERE (l.has_products OR l.has_services)
    AND (p_kind IS NULL
         OR (p_kind = 'restaurant' AND l.has_products AND l.is_restaurant)
         -- Un restaurant n'est pas aussi rangé dans les boutiques, sauf s'il fait les deux
         OR (p_kind = 'boutique' AND l.has_products AND (l.is_shop OR NOT l.is_restaurant))
         OR (p_kind = 'service'  AND l.has_services))
    AND (
      nullif(trim(p_search), '') IS NULL
      OR unaccent(lower(
           l.name || ' ' || coalesce(l.address, '') || ' '
           || array_to_string(l.category_labels, ' ')
         ))
         LIKE '%' || unaccent(lower(
               -- % et _ saisis par l'utilisateur sont pris littéralement
               replace(replace(replace(trim(p_search), '\', '\\'), '%', '\%'), '_', '\_')
             )) || '%'
    )
  ORDER BY l.distance_m NULLS LAST, lower(l.name), l.id
  LIMIT  least(greatest(coalesce(p_limit, 30), 1), 100)
  OFFSET greatest(coalesce(p_offset, 0), 0);
$$;

GRANT EXECUTE ON FUNCTION public.list_directory_businesses(TEXT, TEXT, INTEGER, INTEGER, DOUBLE PRECISION, DOUBLE PRECISION)
  TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
