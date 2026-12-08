-- ============================================================================
-- Migration 192 : avis clients publics et vérifiés
--
-- Un avis ne peut venir que d'un achat réel, une fois par achat :
--   * commande en ligne (orders.source = 'boutique') payée ET remise au client,
--     prouvée par son jeton (payment_token) → submit_order_review ;
--   * ordre de service terminé ou payé, prouvé par son jeton de suivi →
--     submit_service_order_feedback (migration 049), qui écrit désormais aussi ici.
-- Pas de compte, pas de saisie libre : impossible de noter une boutique sans y
-- avoir acheté, ni de noter deux fois le même achat.
--
-- Affichage public (anon, via RPC SECURITY DEFINER — pas de lecture directe) :
--   * business_review_summary : moyenne, nombre, répartition par étoile ;
--   * list_business_reviews   : derniers avis (note, commentaire, « Awa D. », date) ;
--   * list_directory_businesses renvoie rating_avg / rating_count (étoiles des cartes).
-- Signature publique : prénom + initiale du nom, dérivés côté serveur du nom de
-- la commande — jamais le téléphone ni le nom complet.
--
-- Notes déjà données (migration 049) : elles étaient privées. Seule la NOTE est
-- reprise dans la moyenne, anonyme et sans commentaire.
--
-- Modération : hidden_at (posé par ELM en SQL / backoffice) retire un avis abusif
-- de l'affichage et de la moyenne.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.business_reviews (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id  UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  source       TEXT NOT NULL CHECK (source IN ('boutique_order', 'service_order')),
  source_id    UUID NOT NULL,
  rating       SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
  comment      TEXT CHECK (comment IS NULL OR char_length(comment) <= 500),
  author_name  TEXT,
  hidden_at    TIMESTAMPTZ,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (source, source_id)
);

CREATE INDEX IF NOT EXISTS idx_business_reviews_business
  ON public.business_reviews (business_id, created_at DESC)
  WHERE hidden_at IS NULL;

ALTER TABLE public.business_reviews ENABLE ROW LEVEL SECURITY;

-- Les membres voient les avis de leur établissement ; le public passe par les RPC
DROP POLICY IF EXISTS "business_reviews_select_members" ON public.business_reviews;
CREATE POLICY "business_reviews_select_members" ON public.business_reviews
  FOR SELECT TO authenticated
  USING (
    business_id IN (
      SELECT id FROM public.businesses WHERE owner_id = auth.uid()
      UNION
      SELECT business_id FROM public.business_members WHERE user_id = auth.uid()
    )
  );

-- Écriture uniquement par les RPC ci-dessous (SECURITY DEFINER)
GRANT SELECT ON TABLE public.business_reviews TO authenticated;
GRANT ALL ON TABLE public.business_reviews TO service_role;

-- ── Signature publique : « Awa D. » ─────────────────────────────────────────
-- Le nom de la commande est une saisie libre : un client y tape parfois son
-- numéro (« 771234567 »), une boutique « Client 77 123… ». Jamais de chiffre
-- dans la signature :
--   * premier mot avec un chiffre, ou sans lettre → NULL (« Client vérifié ») ;
--   * second mot qui ne commence pas par une lettre → pas d'initiale.
CREATE OR REPLACE FUNCTION public._review_author(p_name TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE
    WHEN w.first IS NULL OR w.first ~ '[0-9]' OR w.first !~ '[[:alpha:]]' THEN NULL
    WHEN w.second !~ '^[[:alpha:]]' THEN initcap(lower(w.first))
    ELSE initcap(lower(w.first)) || ' ' || upper(left(w.second, 1)) || '.'
  END
  FROM (
    SELECT nullif(split_part(n.v, ' ', 1), '') AS first,
           split_part(n.v, ' ', 2)             AS second
    FROM (SELECT regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g') AS v) n
  ) w;
$$;

GRANT EXECUTE ON FUNCTION public._review_author(TEXT) TO authenticated, service_role;

-- ── Reprise des notes existantes (privées) : la note seule, anonyme ─────────
INSERT INTO public.business_reviews (business_id, source, source_id, rating, created_at)
SELECT so.business_id, 'service_order', so.id, so.client_rating,
       coalesce(so.finished_at, so.paid_at, so.created_at, now())
FROM public.service_orders so
WHERE so.client_rating IS NOT NULL
ON CONFLICT (source, source_id) DO NOTHING;

-- ── Ordres de service : l'avis du suivi devient public ──────────────────────
CREATE OR REPLACE FUNCTION public.submit_service_order_feedback(
  p_token    text,
  p_rating   smallint,
  p_feedback text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order_id uuid;
  v_status   text;
  v_business uuid;
  v_client   text;
  v_comment  text := left(NULLIF(TRIM(p_feedback), ''), 500);
BEGIN
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN
    RAISE EXCEPTION 'Note invalide';
  END IF;

  SELECT service_order_id INTO v_order_id
  FROM client_tracking_tokens
  WHERE token = p_token AND expires_at > now()
  LIMIT 1;

  IF v_order_id IS NULL THEN
    RAISE EXCEPTION 'Token invalide ou expiré';
  END IF;

  SELECT status, business_id, client_name INTO v_status, v_business, v_client
  FROM service_orders WHERE id = v_order_id;

  IF v_status NOT IN ('paye', 'termine') THEN
    RAISE EXCEPTION 'Feedback disponible uniquement pour les prestations terminées';
  END IF;

  -- Idempotent : ne jamais écraser un avis déjà soumis
  UPDATE service_orders
  SET client_rating = p_rating, client_feedback = v_comment
  WHERE id = v_order_id AND client_rating IS NULL;

  IF FOUND THEN
    INSERT INTO business_reviews (business_id, source, source_id, rating, comment, author_name)
    VALUES (v_business, 'service_order', v_order_id, p_rating, v_comment, _review_author(v_client))
    ON CONFLICT (source, source_id) DO NOTHING;
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.submit_service_order_feedback(text, smallint, text)
  TO anon, authenticated, service_role;

-- ── Commandes en ligne : avis après remise ───────────────────────────────────
-- Erreurs renvoyées en jsonb {error, message} (lisibles par l'app).
CREATE OR REPLACE FUNCTION public.submit_order_review(
  p_token   uuid,
  p_rating  integer,
  p_comment text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_id    uuid;
BEGIN
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN
    RETURN jsonb_build_object('error', 'invalid_rating', 'message', 'Choisissez une note de 1 à 5 étoiles.');
  END IF;

  SELECT o.id, o.business_id, o.status, o.delivery_status, o.customer_name
  INTO v_order
  FROM orders o
  WHERE o.payment_token = p_token AND o.source = 'boutique'
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'unknown_order', 'message', 'Commande introuvable.');
  END IF;

  IF v_order.status <> 'paid' OR v_order.delivery_status <> 'delivered' THEN
    RETURN jsonb_build_object('error', 'not_received',
      'message', 'Vous pourrez donner votre avis une fois la commande reçue.');
  END IF;

  INSERT INTO business_reviews (business_id, source, source_id, rating, comment, author_name)
  VALUES (v_order.business_id, 'boutique_order', v_order.id, p_rating::smallint,
          left(nullif(trim(p_comment), ''), 500), _review_author(v_order.customer_name))
  ON CONFLICT (source, source_id) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RETURN jsonb_build_object('error', 'already_reviewed', 'message', 'Vous avez déjà donné votre avis sur cette commande.');
  END IF;

  RETURN jsonb_build_object('review_id', v_id, 'rating', p_rating);
END;
$$;

GRANT EXECUTE ON FUNCTION public.submit_order_review(uuid, integer, text) TO anon, authenticated, service_role;

-- ── Lecture publique ─────────────────────────────────────────────────────────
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
  WHERE r.business_id = p_business_id AND r.hidden_at IS NULL;
$$;

GRANT EXECUTE ON FUNCTION public.business_review_summary(uuid) TO anon, authenticated, service_role;

-- Derniers avis ; p_with_comment = seulement ceux qui ont un commentaire
CREATE OR REPLACE FUNCTION public.list_business_reviews(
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
  created_at  timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT r.id, r.rating, r.comment, r.author_name, r.source, r.created_at
  FROM business_reviews r
  WHERE r.business_id = p_business_id
    AND r.hidden_at IS NULL
    AND (NOT coalesce(p_with_comment, false) OR r.comment IS NOT NULL)
  ORDER BY r.created_at DESC, r.id
  LIMIT  least(greatest(coalesce(p_limit, 20), 1), 50)
  OFFSET greatest(coalesce(p_offset, 0), 0);
$$;

GRANT EXECUTE ON FUNCTION public.list_business_reviews(uuid, integer, integer, boolean)
  TO anon, authenticated, service_role;

-- ── get_boutique_order (013) : + review_rating (avis déjà donné ?) ──────────
CREATE OR REPLACE FUNCTION public.get_boutique_order(p_token UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order  RECORD;
  v_items  JSONB;
  v_rating SMALLINT;
BEGIN
  SELECT o.id, o.status, o.subtotal, o.total,
         o.customer_name, o.customer_phone, o.delivery_address,
         o.delivery_type, o.delivery_status, o.source,
         o.notes, o.created_at
  INTO v_order
  FROM orders o
  WHERE o.payment_token = p_token
    AND o.source = 'boutique'
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT jsonb_agg(
    jsonb_build_object(
      'name',     oi.name,
      'price',    oi.price,
      'quantity', oi.quantity,
      'total',    oi.total
    )
  )
  INTO v_items
  FROM order_items oi
  WHERE oi.order_id = v_order.id;

  SELECT r.rating INTO v_rating
  FROM business_reviews r
  WHERE r.source = 'boutique_order' AND r.source_id = v_order.id;

  RETURN jsonb_build_object(
    'id',               v_order.id,
    'status',           v_order.status,
    'subtotal',         v_order.subtotal,
    'total',            v_order.total,
    'customer_name',    v_order.customer_name,
    'customer_phone',   v_order.customer_phone,
    'delivery_address', v_order.delivery_address,
    'delivery_type',    v_order.delivery_type,
    'delivery_status',  v_order.delivery_status,
    'notes',            v_order.notes,
    'created_at',       v_order.created_at,
    'items',            COALESCE(v_items, '[]'::JSONB),
    'review_rating',    v_rating
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_boutique_order(UUID) TO anon, authenticated, service_role;

-- ── Annuaire (180) : + rating_avg / rating_count ─────────────────────────────
-- Le type de retour change : DROP puis CREATE.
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
      WHERE r.business_id = b.id AND r.hidden_at IS NULL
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
