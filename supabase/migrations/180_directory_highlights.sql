-- ============================================================================
-- Migration 180 : l'annuaire dit ce que fait chaque boutique
--
-- list_directory_businesses (app ELM Boutique, accueil en grille) renvoie en plus :
--   * highlights : jusqu'à 3 libellés de ce que vend / propose l'établissement —
--     ses catégories de produits et de prestations les plus fournies, à défaut
--     les noms de ses produits / prestations ;
--   * cover_url  : la photo d'un produit en ligne (le plus récent qui en a une),
--     vignette de la carte.
-- La recherche couvre aussi ces catégories (« coiffure », « pièces auto »…).
--
-- Le type de retour change : DROP puis CREATE (CREATE OR REPLACE refuse).
-- ============================================================================

DROP FUNCTION IF EXISTS public.list_directory_businesses(TEXT, TEXT, INTEGER, INTEGER);

CREATE FUNCTION public.list_directory_businesses(
  p_search TEXT    DEFAULT NULL,
  p_kind   TEXT    DEFAULT NULL,   -- NULL = tout, 'boutique' ou 'service'
  p_limit  INTEGER DEFAULT 30,
  p_offset INTEGER DEFAULT 0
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
  cover_url    TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH listed AS (
    SELECT
      b.id, b.name, b.logo_url, b.address, b.public_slug,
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
       LIMIT 1)                                                   AS cover_url
    FROM businesses b
    WHERE b.directory_listed
      AND NOT EXISTS (SELECT 1 FROM directory_suspensions ds WHERE ds.business_id = b.id)
      AND NOT EXISTS (SELECT 1 FROM organization_blocks ob WHERE ob.organization_id = b.organization_id)
  )
  SELECT
    l.id, l.name, l.logo_url, l.address, l.public_slug, l.has_products, l.has_services,
    CASE WHEN cardinality(l.category_labels) > 0 THEN l.category_labels ELSE l.item_names END,
    l.cover_url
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
  ORDER BY lower(l.name), l.id
  LIMIT  least(greatest(coalesce(p_limit, 30), 1), 100)
  OFFSET greatest(coalesce(p_offset, 0), 0);
$$;

GRANT EXECUTE ON FUNCTION public.list_directory_businesses(TEXT, TEXT, INTEGER, INTEGER)
  TO anon, authenticated, service_role;
