-- ============================================================================
-- Migration 184 : carte de fidélité dans l'app ELM Boutique
--
-- Pour chaque boutique liée au comptoir (client_app_links, migration 178) dont le
-- programme de fidélité est actif (loyalty_config, migration 085) : solde de points,
-- valeur en argent, seuil d'utilisation, prochaine expiration, derniers mouvements.
--
-- Identité prouvée par le NUMÉRO (au moins un mouvement enregistré avec le numéro
-- lié) ; solde calculé ensuite par nom, comme la caisse. Si le numéro a servi sous
-- plusieurs noms, la carte montre le meilleur solde d'UN nom (celui que la caisse
-- acceptera) — jamais une somme. Les derniers mouvements ne montrent que ceux
-- enregistrés avec le numéro lié (pas ceux d'un homonyme). Un client dont aucun
-- mouvement ne porte son téléphone n'a pas de carte dans l'app.
--
-- Lecture seule, par le secret de l'appareil (comme client_app_overview).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.client_app_loyalty(p_secret text)
RETURNS jsonb
LANGUAGE plpgsql
-- Pas STABLE : _client_app_device_id met à jour last_seen_at
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device uuid := public._client_app_device_id(p_secret);
  v_cards  jsonb;
BEGIN
  WITH links AS (
    SELECT DISTINCT l.business_id, l.phone_normalized
      FROM client_app_links l
     WHERE l.device_id = v_device
  ),
  -- La caisse tient le solde PAR NOM (create_order, migration 168). Le numéro lié
  -- sert de preuve : il désigne le(s) nom(s) sous lesquels ce client cumule ; le
  -- solde d'un nom compte tous ses mouvements — le même solde qu'à la caisse.
  names AS (
    SELECT DISTINCT t.business_id, lower(btrim(t.client_name)) AS client_key
      FROM links k
      JOIN loyalty_transactions t
        ON t.business_id = k.business_id
       AND public.normalize_phone(t.client_phone) = k.phone_normalized
     WHERE nullif(btrim(t.client_name), '') IS NOT NULL
  ),
  tx AS (
    SELECT t.*, n.client_key
      FROM names n
      JOIN loyalty_transactions t
        ON t.business_id = n.business_id
       AND lower(btrim(t.client_name)) = n.client_key
  ),
  per_name AS (
    SELECT business_id, client_key,
           coalesce(sum(CASE
             WHEN type = 'earn' AND (expires_at IS NULL OR expires_at >= current_date) THEN points
             WHEN type <> 'earn' THEN points
             ELSE 0 END), 0)                                         AS balance,
           coalesce(sum(CASE WHEN type = 'earn' THEN points ELSE 0 END), 0) AS earned,
           -- Prochaine échéance : points gagnés qui expirent le plus tôt (non expirés)
           min(expires_at) FILTER (WHERE type = 'earn' AND expires_at >= current_date) AS next_expiry
      FROM tx
     GROUP BY business_id, client_key
  ),
  -- Une carte par boutique : le nom au meilleur solde (utilisable tel quel en caisse)
  balances AS (
    SELECT DISTINCT ON (business_id) business_id, balance, earned, next_expiry
      FROM per_name
     ORDER BY business_id, balance DESC, earned DESC
  ),
  -- Mouvements portant un des numéros liés (preuve qu'ils sont bien à ce client)
  own_tx AS (
    SELECT DISTINCT t.id, t.business_id, t.type, t.points, t.order_amount, t.created_at
      FROM links k
      JOIN loyalty_transactions t
        ON t.business_id = k.business_id
       AND public.normalize_phone(t.client_phone) = k.phone_normalized
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'business_id',   b.id,
           'business_name', b.name,
           'logo_url',      b.logo_url,
           'currency',      b.currency,
           'balance',       greatest(coalesce(bal.balance, 0), 0),
           'total_earned',  coalesce(bal.earned, 0),
           'next_expiry',   bal.next_expiry,
           'earn_per',      c.earn_per,
           'point_value',   c.point_value,
           'min_redeem',    c.min_redeem,
           'recent',        coalesce(recent.list, '[]'::jsonb)
         ) ORDER BY coalesce(bal.balance, 0) DESC, b.name), '[]'::jsonb)
    INTO v_cards
    -- Une carte par boutique, même liée sous deux numéros
    FROM (SELECT DISTINCT business_id FROM links) k
    JOIN businesses b ON b.id = k.business_id
    JOIN loyalty_config c ON c.business_id = k.business_id AND c.is_active
    LEFT JOIN balances bal ON bal.business_id = k.business_id
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
               'type', x.type, 'points', x.points, 'amount', x.order_amount,
               'created_at', x.created_at
             ) ORDER BY x.created_at DESC) AS list
        FROM (
          SELECT * FROM own_tx WHERE own_tx.business_id = k.business_id
           ORDER BY created_at DESC LIMIT 5
        ) x
    ) recent ON true;

  RETURN jsonb_build_object('cards', v_cards);
END;
$$;

GRANT EXECUTE ON FUNCTION public.client_app_loyalty(text) TO anon, authenticated, service_role;
