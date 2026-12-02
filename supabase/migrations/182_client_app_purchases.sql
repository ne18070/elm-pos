-- ============================================================================
-- Migration 182 : l'espace client de l'app voit aussi ses commandes
--
-- Jusqu'ici, une boutique liée (code client scanné au comptoir, migration 178)
-- ne remontait que les ordres de travail. client_app_purchases renvoie les
-- commandes (public.orders) passées avec le numéro lié : achats en caisse,
-- commandes en ligne, livraisons.
--
-- Même couverture que les ordres de travail (_client_app_link_covers) :
-- commandes encore ouvertes au moment de la liaison (non payées, ou payées mais
-- pas encore remises), puis toutes celles qui suivent — jamais l'historique
-- antérieur, que le client n'a pas demandé à rapatrier.
--
-- Lecture seule, par le secret de l'appareil (comme client_app_overview) :
-- aucune donnée d'un autre numéro ni d'une boutique non liée.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.client_app_purchases(p_secret text, p_limit integer DEFAULT 50)
RETURNS jsonb
LANGUAGE plpgsql
-- Pas STABLE : _client_app_device_id met à jour last_seen_at
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device uuid := public._client_app_device_id(p_secret);
  v_limit  integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_rows   jsonb;
  v_more   boolean;
BEGIN
  WITH covered AS (
    SELECT DISTINCT ON (o.id)
           o.id, o.business_id, o.created_at, o.status, o.total, o.source,
           o.delivery_type, o.delivery_status, o.payment_token
      FROM client_app_links l
      JOIN orders o
        ON o.business_id = l.business_id
       AND public.normalize_phone(o.customer_phone) = l.phone_normalized
     WHERE l.device_id = v_device
       AND (
         o.created_at >= l.created_at
         -- Ouverte à la liaison : à payer, ou payée mais pas encore remise
         OR o.status = 'pending'
         OR (o.status = 'paid' AND o.delivery_status IS DISTINCT FROM 'delivered'
             AND o.source = 'boutique')
       )
     ORDER BY o.id
  ),
  ranked AS (
    SELECT c.*, row_number() OVER (ORDER BY c.created_at DESC) AS rn
      FROM covered c
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id',              r.id,
           'business_id',     r.business_id,
           'business_name',   b.name,
           'logo_url',        b.logo_url,
           'currency',        b.currency,
           'created_at',      r.created_at,
           'status',          r.status,
           'total',           r.total,
           'source',          r.source,
           'delivery_type',   r.delivery_type,
           'delivery_status', r.delivery_status,
           -- Détail public (get_boutique_order) : commandes en ligne seulement
           'tracking_token',  CASE WHEN r.source = 'boutique' THEN r.payment_token END,
           'items',           coalesce(items.list, '[]'::jsonb),
           'item_count',      coalesce(items.n, 0)
         ) ORDER BY r.created_at DESC) FILTER (WHERE r.rn <= v_limit), '[]'::jsonb),
         count(*) > v_limit
    INTO v_rows, v_more
    FROM ranked r
    JOIN businesses b ON b.id = r.business_id
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
               'name', oi.name, 'quantity', oi.quantity, 'total', oi.total
             ) ORDER BY oi.name) FILTER (WHERE oi.rn <= 20) AS list,
             sum(oi.quantity) AS n
        FROM (
          SELECT x.*, row_number() OVER (ORDER BY x.name) AS rn
            FROM order_items x
           WHERE x.order_id = r.id
        ) oi
    ) items ON true
   WHERE r.rn <= v_limit + 1;

  RETURN jsonb_build_object('orders', v_rows, 'truncated', v_more);
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_app_purchases(text, integer) TO anon, authenticated, service_role;
