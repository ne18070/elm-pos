-- ============================================================================
-- Migration 214 : position de la boutique + « Près de moi »
--
--   businesses.latitude / longitude : point placé par la boutique sur la carte
--   (« Ma boutique » dans l'app, Paramètres sur le web). Facultatif, PUBLIC comme
--   l'adresse : « Voir sur la carte » sur la vitrine.
--   list_directory_businesses(…, p_lat, p_lng) : avec la position du client, les
--   plus proches d'abord (distance_m, à vol d'oiseau) ; les boutiques sans position
--   suivent, par nom. Sans position : même ordre qu'avant. La position du client
--   sert au tri et n'est enregistrée nulle part.
--
-- Annuaire : corps repris de la 195, avec ce seul ajout. Les anciennes versions de
-- l'app appellent avec quatre paramètres nommés : elles continuent de marcher.
-- ============================================================================

ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS latitude  DOUBLE PRECISION;
ALTER TABLE public.businesses ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION;

-- Les deux ou aucune ; 0,0 = GPS sans signal, jamais une boutique
ALTER TABLE public.businesses DROP CONSTRAINT IF EXISTS businesses_location_check;
ALTER TABLE public.businesses ADD  CONSTRAINT businesses_location_check CHECK (
  (latitude IS NULL AND longitude IS NULL)
  OR (latitude IS NOT NULL AND longitude IS NOT NULL
      AND latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180
      AND NOT (latitude = 0 AND longitude = 0)));

COMMENT ON COLUMN public.businesses.latitude  IS 'Position publique de la boutique, facultative (migration 214)';
COMMENT ON COLUMN public.businesses.longitude IS 'Position publique de la boutique, facultative (migration 214)';

-- Distance à vol d'oiseau en mètres (haversine) ; NULL si un point manque : c'est STRICT
-- qui l'assure, least() ignore les NULL et donnerait 20 000 km.
-- least(1, …) : l'arrondi peut dépasser 1 pour deux points opposés (asin échouerait)
CREATE OR REPLACE FUNCTION public._distance_m(
  lat1 DOUBLE PRECISION, lng1 DOUBLE PRECISION, lat2 DOUBLE PRECISION, lng2 DOUBLE PRECISION
)
RETURNS INTEGER
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT round(2 * 6371000 * asin(least(1, sqrt(
           power(sin(radians(lat2 - lat1) / 2), 2)
           + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)
         ))))::int;
$$;
REVOKE ALL ON FUNCTION public._distance_m(double precision, double precision, double precision, double precision)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._distance_m(double precision, double precision, double precision, double precision)
  TO service_role;

-- Nouveaux paramètres et nouvelle colonne : l'ancienne signature doit partir, sinon
-- un appel à quatre paramètres serait ambigu
DROP FUNCTION IF EXISTS public.list_directory_businesses(TEXT, TEXT, INTEGER, INTEGER);

CREATE OR REPLACE FUNCTION public.list_directory_businesses(
  p_search TEXT    DEFAULT NULL,
  p_kind   TEXT    DEFAULT NULL,   -- NULL = tout, 'boutique' ou 'service'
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
  distance_m   INTEGER           -- NULL sans position (du client ou de la boutique)
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH listed AS (
    SELECT
      b.id, b.name, b.logo_url, b.address, b.public_slug,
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
    l.distance_m
  FROM listed l
  WHERE (l.has_products OR l.has_services)
    AND (p_kind IS NULL
         OR (p_kind = 'boutique' AND l.has_products)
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
