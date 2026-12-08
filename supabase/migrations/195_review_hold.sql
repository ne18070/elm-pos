-- ============================================================================
-- Migration 195 : avis suspects retenus avant publication (suite des 192-194)
--
-- Un « avis vérifié » prouve un achat, pas que l'acheteur est un vrai client :
-- l'établissement crée lui-même ses ordres de service (et donc leur lien
-- /track), et peut commander chez lui depuis l'app. Pour qu'il ne puisse pas
-- gonfler sa note, un avis qui présente un signal d'auto-évaluation est
-- RETENU : enregistré, visible de l'établissement (« En vérification par ELM »),
-- mais hors affichage public et hors moyenne tant qu'ELM ne l'a pas publié
-- (/backoffice/moderation?tab=reviews, file « À vérifier »).
--
-- Retenir plutôt que refuser : chaque signal peut aussi venir d'un vrai client
-- (numéro de la boutique saisi faute de mieux, coupe de cheveux notée dans la
-- foulée, client fidèle…). Rien n'est perdu, ELM tranche.
--
-- Signaux (held_reasons) :
--   shop_phone    : numéro du client = numéro de l'établissement ;
--   fast          : avis moins de 30 min après la création de la commande / l'ordre ;
--   repeat_client : même numéro déjà auteur d'un avis sur cet établissement < 30 jours ;
--   burst         : 10 avis ou plus sur l'établissement en 24 h.
-- ============================================================================

ALTER TABLE public.business_reviews
  ADD COLUMN IF NOT EXISTS held_at         TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS held_reasons    TEXT[],
  ADD COLUMN IF NOT EXISTS held_cleared_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS held_cleared_by UUID REFERENCES auth.users(id) ON DELETE SET NULL;

-- Lecture publique : ni masqués ni retenus
DROP INDEX IF EXISTS public.idx_business_reviews_business;
CREATE INDEX IF NOT EXISTS idx_business_reviews_public
  ON public.business_reviews (business_id, created_at DESC)
  WHERE hidden_at IS NULL AND held_at IS NULL;

-- File « À vérifier » du backoffice
CREATE INDEX IF NOT EXISTS idx_business_reviews_held
  ON public.business_reviews (held_at)
  WHERE held_at IS NOT NULL AND hidden_at IS NULL;

-- ── Détection, à chaque nouvel avis ──────────────────────────────────────────
-- Trigger plutôt que dans submit_order_review / submit_service_order_feedback :
-- toute écriture passe par là, quelle que soit la RPC.
CREATE OR REPLACE FUNCTION public._business_reviews_hold()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone   text;
  v_created timestamptz;
  v_shop    text;
  v_reasons text[] := '{}';
BEGIN
  IF NEW.source = 'boutique_order' THEN
    SELECT normalize_phone(o.customer_phone), o.created_at
    INTO v_phone, v_created
    FROM orders o WHERE o.id = NEW.source_id;
  ELSE
    SELECT normalize_phone(so.client_phone), so.created_at
    INTO v_phone, v_created
    FROM service_orders so WHERE so.id = NEW.source_id;
  END IF;

  SELECT normalize_phone(b.phone) INTO v_shop FROM businesses b WHERE b.id = NEW.business_id;

  IF v_phone IS NOT NULL AND v_phone = v_shop THEN
    v_reasons := v_reasons || 'shop_phone'::text;
  END IF;

  IF v_created IS NOT NULL AND NEW.created_at - v_created < interval '30 minutes' THEN
    v_reasons := v_reasons || 'fast'::text;
  END IF;

  IF v_phone IS NOT NULL AND EXISTS (
    SELECT 1
    FROM business_reviews r
    LEFT JOIN orders o          ON r.source = 'boutique_order' AND o.id  = r.source_id
    LEFT JOIN service_orders so ON r.source = 'service_order'  AND so.id = r.source_id
    WHERE r.business_id = NEW.business_id
      AND r.created_at > NEW.created_at - interval '30 days'
      AND normalize_phone(coalesce(o.customer_phone, so.client_phone)) = v_phone
  ) THEN
    v_reasons := v_reasons || 'repeat_client'::text;
  END IF;

  IF (SELECT count(*) FROM business_reviews r
      WHERE r.business_id = NEW.business_id
        AND r.created_at > NEW.created_at - interval '24 hours') >= 10 THEN
    v_reasons := v_reasons || 'burst'::text;
  END IF;

  IF cardinality(v_reasons) > 0 THEN
    NEW.held_at      := NEW.created_at;
    NEW.held_reasons := v_reasons;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_business_reviews_hold ON public.business_reviews;
CREATE TRIGGER trg_business_reviews_hold
  BEFORE INSERT ON public.business_reviews
  FOR EACH ROW EXECUTE FUNCTION public._business_reviews_hold();

-- ── Lecture publique (192-193) : + held_at IS NULL ───────────────────────────
CREATE OR REPLACE FUNCTION public.business_review_summary(p_business_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'count',   count(*),
    'average', round(avg(r.rating)::numeric, 1),
    'distribution', jsonb_build_object(
      '1', count(*) FILTER (WHERE r.rating = 1),
      '2', count(*) FILTER (WHERE r.rating = 2),
      '3', count(*) FILTER (WHERE r.rating = 3),
      '4', count(*) FILTER (WHERE r.rating = 4),
      '5', count(*) FILTER (WHERE r.rating = 5)
    )
  )
  FROM business_reviews r
  WHERE r.business_id = p_business_id AND r.hidden_at IS NULL AND r.held_at IS NULL;
$$;

GRANT EXECUTE ON FUNCTION public.business_review_summary(uuid) TO anon, authenticated, service_role;

-- DROP d'abord : passe quelle que soit la version en place (192 ou 193)
DROP FUNCTION IF EXISTS public.list_business_reviews(uuid, integer, integer, boolean);

CREATE FUNCTION public.list_business_reviews(
  p_business_id  uuid,
  p_limit        integer DEFAULT 20,
  p_offset       integer DEFAULT 0,
  p_with_comment boolean DEFAULT false
)
RETURNS TABLE (
  id          uuid,
  rating      smallint,
  comment     text,
  author_name text,
  source      text,
  created_at  timestamptz,
  reply       text,
  replied_at  timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT r.id, r.rating, r.comment, r.author_name, r.source, r.created_at, r.reply, r.replied_at
  FROM business_reviews r
  WHERE r.business_id = p_business_id
    AND r.hidden_at IS NULL
    AND r.held_at IS NULL
    AND (NOT coalesce(p_with_comment, false) OR r.comment IS NOT NULL)
  ORDER BY r.created_at DESC, r.id
  LIMIT  least(greatest(coalesce(p_limit, 20), 1), 50)
  OFFSET greatest(coalesce(p_offset, 0), 0);
$$;

GRANT EXECUTE ON FUNCTION public.list_business_reviews(uuid, integer, integer, boolean)
  TO anon, authenticated, service_role;

-- Annuaire (192) : même corps, étoiles sans les avis retenus
CREATE OR REPLACE FUNCTION public.list_directory_businesses(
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
  cover_url    TEXT,
  rating_avg   NUMERIC,
  rating_count INTEGER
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
    l.rating_count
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

-- ── Décision d'ELM (194) : + approve ─────────────────────────────────────────
--   approve : avis retenu publié (held_reasons conservés pour la trace) ;
--   restore : un avis masqué redevient visible, et n'est plus retenu ;
--   une action sans effet (déjà publié, pas signalé…) n'est pas journalisée.
CREATE OR REPLACE FUNCTION public.moderate_business_review(
  p_review_id uuid,
  p_action    text,              -- 'hide' | 'restore' | 'dismiss' | 'approve'
  p_reason    text DEFAULT NULL  -- motif du masquage (affiché à l'établissement)
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
BEGIN
  IF NOT public.is_superadmin() THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT business_id INTO v_business FROM business_reviews WHERE id = p_review_id;
  IF v_business IS NULL THEN
    RAISE EXCEPTION 'Avis introuvable';
  END IF;

  IF p_action = 'hide' THEN
    UPDATE business_reviews
    SET hidden_at          = now(),
        hidden_by          = auth.uid(),
        hidden_reason      = left(nullif(trim(p_reason), ''), 500),
        report_resolved_at = CASE WHEN reported_at IS NOT NULL THEN now() ELSE report_resolved_at END,
        report_resolved_by = CASE WHEN reported_at IS NOT NULL THEN auth.uid() ELSE report_resolved_by END
    WHERE id = p_review_id AND hidden_at IS NULL;
  ELSIF p_action = 'restore' THEN
    UPDATE business_reviews
    SET hidden_at       = NULL, hidden_by = NULL, hidden_reason = NULL,
        held_at         = NULL,
        held_cleared_at = CASE WHEN held_at IS NOT NULL THEN now() ELSE held_cleared_at END,
        held_cleared_by = CASE WHEN held_at IS NOT NULL THEN auth.uid() ELSE held_cleared_by END
    WHERE id = p_review_id AND hidden_at IS NOT NULL;
  ELSIF p_action = 'dismiss' THEN
    UPDATE business_reviews
    SET report_resolved_at = now(), report_resolved_by = auth.uid()
    WHERE id = p_review_id AND reported_at IS NOT NULL AND report_resolved_at IS NULL;
  ELSIF p_action = 'approve' THEN
    UPDATE business_reviews
    SET held_at = NULL, held_cleared_at = now(), held_cleared_by = auth.uid()
    WHERE id = p_review_id AND held_at IS NOT NULL;
  ELSE
    RAISE EXCEPTION 'Action inconnue : %', p_action;
  END IF;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('review_id', p_review_id, 'action', p_action, 'changed', false);
  END IF;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_business, auth.uid(), 'review.moderation.' || p_action, 'business_review', p_review_id,
          jsonb_build_object('reason', nullif(trim(p_reason), '')));

  RETURN jsonb_build_object('review_id', p_review_id, 'action', p_action, 'changed', true);
END;
$$;

GRANT EXECUTE ON FUNCTION public.moderate_business_review(uuid, text, text) TO authenticated, service_role;
