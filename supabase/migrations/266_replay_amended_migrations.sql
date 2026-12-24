-- ============================================================================
-- Migration 266 : rattrapage de migrations corrigées après leur application
--
-- Les fichiers 103, 190, 192, 207 et 222 ont été corrigés après avoir été exécutés en
-- production, sans être relancés : la production avait encore leur première version.
-- Leurs numéros sont dans l'historique, ils ne repasseront plus : ce fichier reprend,
-- sans les modifier, les définitions actuelles du dépôt qui manquaient.
--
-- 1. Atelier (222) : pay_service_order était ouverte à tous, même sans connexion ; elle
--    est réservée à l'équipe, et n'enregistre jamais plus que le montant dû.
-- 2. Caisse (222) : chaque versement de l'atelier compte à son jour et sur son mode
--    (acomptes, Mobile Money « mobile »). Les sessions ouvertes affichent aussitôt les
--    nouveaux chiffres, les sessions clôturées ne changent pas.
-- 3. Avis (192) : jamais de chiffre dans la signature publique (numéro tapé comme nom).
-- 4. Journal (103) : ré-importer une écriture déjà présente l'ignore au lieu d'échouer ;
--    l'appel sans connexion, déjà refusé dans la fonction, est aussi retiré des droits.
-- 5. Livreurs (207) : numéro du client trouvé aussi quand on le tape depuis le début.
-- 6. Revendeurs (190) : clé de variante identique à variantKey() (web) ; le trigger ne
--    s'exécute plus quand variants ne change pas.
--
-- check_email_exists (030) diffère aussi, volontairement laissée telle quelle : la règle du
-- fichier refuserait l'inscription à qui a une demande d'abonnement mais pas de compte.
--
-- Rejouable. Aucune dépendance avec la version du site.
-- ============================================================================

-- ── 1. Encaissement d'un travail (222) ────────────────────────────────────
CREATE OR REPLACE FUNCTION public.pay_service_order(
  p_id     UUID,
  p_amount NUMERIC,
  p_method TEXT
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order     service_orders%ROWTYPE;
  v_new_paid  NUMERIC;
  v_is_full   BOOLEAN;
  v_paid_at   TIMESTAMPTZ;
  v_due       NUMERIC;
BEGIN
  -- Verrouille la ligne pour éviter les paiements concurrents sur le même OT
  SELECT * INTO v_order
  FROM service_orders
  WHERE id = p_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Travail introuvable : %', p_id;
  END IF;

  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status = 'annule' THEN
    RAISE EXCEPTION 'Impossible d''encaisser un travail annulé';
  END IF;

  -- Le montant dû, pas le montant tendu : la monnaie repart avec le client. Les anciennes
  -- versions du poste envoient encore le montant tendu. Ordre sans prix (total 0) : tel quel.
  v_due := v_order.total - COALESCE(v_order.paid_amount, 0);
  IF v_due > 0 THEN
    p_amount := LEAST(p_amount, v_due);
  END IF;

  v_new_paid := COALESCE(v_order.paid_amount, 0) + p_amount;
  v_is_full  := v_new_paid >= v_order.total;
  v_paid_at  := NOW();

  UPDATE service_orders SET
    paid_amount    = v_new_paid,
    payment_method = p_method,
    status         = CASE WHEN v_is_full THEN 'paye' ELSE status END,
    paid_at        = CASE WHEN v_is_full THEN v_paid_at ELSE paid_at END
  WHERE id = p_id;

  INSERT INTO service_order_payments (order_id, business_id, amount, method, paid_at)
  VALUES (p_id, v_order.business_id, p_amount, p_method, v_paid_at);

  RETURN json_build_object(
    'id',              v_order.id,
    'business_id',     v_order.business_id,
    'order_number',    v_order.order_number,
    'total',           v_order.total,
    'new_paid_amount', v_new_paid,
    'is_fully_paid',   v_is_full,
    'client_name',     v_order.client_name,
    'client_phone',    v_order.client_phone
  );
END;
$$;
REVOKE ALL ON FUNCTION public.pay_service_order(uuid, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.pay_service_order(uuid, numeric, text) TO authenticated, service_role;

-- ── 2. Caisse : versements de l'atelier (222) ─────────────────────────────
-- 'partial' : acomptes du comptoir enregistrés avant cette version, leur vrai mode n'a pas été
-- gardé. Comptés comme des espèces, comme en comptabilité (571).
CREATE OR REPLACE FUNCTION public._session_cash_moves(
  p_business_id uuid, p_opened_at timestamptz,
  OUT deposits numeric, OUT returned numeric
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    -- Le reste est déjà dans _session_sales. Reçu et rendu dans la même session : ni l'un ni l'autre.
    (SELECT COALESCE(SUM(p.amount), 0)
       FROM payments p
       JOIN orders o ON o.id = p.order_id
      WHERE o.business_id = p_business_id
        AND p.method IN ('cash', 'partial')
        AND p.paid_at >= p_opened_at
        AND (o.status = 'pending'
             OR (o.status IN ('paid', 'refunded') AND (o.created_at < p_opened_at OR p.method = 'partial')))
        -- Chez le livreur, pas dans le tiroir : compté quand il le remet. Les lignes d'avant
        -- la 220 n'ont pas de payment_id.
        AND NOT EXISTS (
          SELECT 1 FROM livreur_cash_entries e
           WHERE e.kind = 'collected'
             AND (e.payment_id = p.id
                  OR (e.payment_id IS NULL AND e.order_id = p.order_id AND e.amount = p.amount))))
    + (SELECT COALESCE(SUM(p.amount), 0)
         FROM service_order_payments p
         JOIN service_orders so ON so.id = p.order_id
        WHERE p.business_id = p_business_id
          AND so.business_id = p_business_id
          AND p.method = 'cash'
          AND p.paid_at >= p_opened_at
          AND so.status <> 'annule'
          -- Soldé pendant la session : dans _session_service_sales
          AND NOT (so.status = 'paye' AND COALESCE(so.paid_at >= p_opened_at, false))),
    (SELECT COALESCE(SUM(p.amount), 0)
       FROM orders o
       JOIN payments p ON p.order_id = o.id
      WHERE o.business_id = p_business_id
        AND o.status = 'cancelled'
        AND o.cancelled_at >= p_opened_at
        AND p.method IN ('cash', 'partial')
        AND p.paid_at < p_opened_at)
    + (SELECT COALESCE(SUM(p.amount), 0)
         FROM service_orders so
         JOIN service_order_payments p ON p.order_id = so.id
        WHERE so.business_id = p_business_id
          AND so.status = 'annule'
          AND so.cancelled_at >= p_opened_at
          AND p.method = 'cash'
          AND p.paid_at < p_opened_at);
$$;
REVOKE ALL ON FUNCTION public._session_cash_moves(uuid, timestamptz) FROM PUBLIC, anon, authenticated;

-- Ordres de travail soldés pendant la session. total : montant entier ; cash / card / mobile :
-- versements reçus pendant la session seulement (les acomptes d'avant ont déjà été comptés).
CREATE OR REPLACE FUNCTION public._session_service_sales(
  p_business_id uuid, p_opened_at timestamptz,
  OUT total numeric, OUT cash numeric, OUT card numeric, OUT mobile numeric
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH settled AS (
    SELECT id, paid_amount, payment_method
      FROM service_orders
     WHERE business_id = p_business_id AND status = 'paye' AND paid_at >= p_opened_at
  ), received AS (
    SELECT p.method, p.amount
      FROM settled s
      JOIN service_order_payments p ON p.order_id = s.id
     WHERE p.paid_at >= p_opened_at
    UNION ALL
    -- Montant sans versement détaillé : facture payée puis corrigée, ordres d'avant la 035
    SELECT s.payment_method,
           s.paid_amount - COALESCE((SELECT SUM(p.amount) FROM service_order_payments p WHERE p.order_id = s.id), 0)
      FROM settled s
  )
  SELECT (SELECT COALESCE(SUM(paid_amount), 0) FROM settled),
         COALESCE(SUM(amount) FILTER (WHERE method = 'cash'), 0),
         COALESCE(SUM(amount) FILTER (WHERE method = 'card'), 0),
         COALESCE(SUM(amount) FILTER (WHERE method IN ('mobile', 'mobile_money')), 0)
    FROM received;
$$;
REVOKE ALL ON FUNCTION public._session_service_sales(uuid, timestamptz) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_session_live_summary(p_session_id uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_session      public.cash_sessions;
  v_sales        record;
  v_h_cash       numeric(12,2) := 0;
  v_h_card       numeric(12,2) := 0;
  v_h_mobile     numeric(12,2) := 0;
  v_h_total      numeric(12,2) := 0;
  v_services     record;
  v_refunds      numeric(12,2) := 0;
  v_moves        record;
BEGIN
  SELECT * INTO v_session FROM public.cash_sessions WHERE id = p_session_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Session introuvable.'; END IF;
  PERFORM public._assert_order_access(v_session.business_id);

  -- Ventes boutique / caisse
  SELECT * INTO v_sales FROM public._session_sales(v_session.business_id, v_session.opened_at);

  -- Paiements hôtel
  SELECT
    COALESCE(SUM(amount) FILTER (WHERE method = 'cash'),         0),
    COALESCE(SUM(amount) FILTER (WHERE method = 'card'),         0),
    COALESCE(SUM(amount) FILTER (WHERE method = 'mobile_money'), 0),
    COALESCE(SUM(amount), 0)
  INTO v_h_cash, v_h_card, v_h_mobile, v_h_total
  FROM public.hotel_payments
  WHERE session_id = p_session_id;

  -- Ordres de travail soldés pendant la session
  SELECT * INTO v_services FROM public._session_service_sales(v_session.business_id, v_session.opened_at);

  -- Remboursements (boutique uniquement pour l'instant)
  SELECT COALESCE(SUM(r.amount), 0)
  INTO v_refunds
  FROM public.refunds r
  JOIN public.orders ord ON ord.id = r.order_id
  WHERE ord.business_id = v_session.business_id
    AND r.refunded_at  >= v_session.opened_at;

  -- Acomptes et soldes reçus, argent rendu sur les commandes annulées
  SELECT * INTO v_moves FROM public._session_cash_moves(v_session.business_id, v_session.opened_at);

  RETURN json_build_object(
    'total_sales',   v_sales.sales  + v_h_total  + v_services.total,
    'total_cash',    v_sales.cash   + v_h_cash   + v_services.cash,
    'total_card',    v_sales.card   + v_h_card   + v_services.card,
    'total_mobile',  v_sales.mobile + v_h_mobile + v_services.mobile,
    'total_orders',  v_sales.orders_count,
    'total_refunds', v_refunds,
    'livreur_collected', public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'collected'),
    'livreur_remitted',  public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'remitted'),
    'deposits_cash',     v_moves.deposits,
    'returned_cash',     v_moves.returned
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_session_live_summary(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_session_live_summary(uuid) TO authenticated, service_role;

-- ── 3. Signature publique des avis (192) ──────────────────────────────────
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

UPDATE public.business_reviews SET author_name = NULL WHERE author_name ~ '[0-9]';

-- ── 4. Import du journal comptable (103) ──────────────────────────────────
CREATE OR REPLACE FUNCTION public.import_journal_entries(
  p_business_id uuid,
  p_entries     jsonb
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET statement_timeout = '600000'
AS $$
DECLARE
  v_count integer;
BEGIN
  IF p_business_id IS DISTINCT FROM get_user_business_id() THEN
    RAISE EXCEPTION 'Non autorisé pour cet établissement';
  END IF;
  IF get_user_role() NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Réservé au propriétaire ou administrateur';
  END IF;

  IF p_entries IS NULL OR jsonb_typeof(p_entries) <> 'array' THEN
    RETURN 0;
  END IF;

  WITH ins AS (
    INSERT INTO public.journal_entries
      (business_id, entry_date, reference, description, source, source_id)
    SELECT
      p_business_id,
      (e->>'entry_date')::date,
      NULLIF(e->>'reference', ''),
      COALESCE(e->>'description', ''),
      e->>'source',
      (e->>'sid')::uuid
    FROM jsonb_array_elements(p_entries) AS e
    ON CONFLICT (business_id, source, source_id) WHERE source_id IS NOT NULL DO NOTHING
    RETURNING id, source_id
  ),
  lines_written AS (
    INSERT INTO public.journal_lines
      (entry_id, account_code, account_name, debit, credit)
    SELECT
      ins.id,
      l->>'account_code',
      COALESCE(l->>'account_name', ''),
      COALESCE((l->>'debit')::numeric, 0),
      COALESCE((l->>'credit')::numeric, 0)
    FROM ins
    JOIN jsonb_array_elements(p_entries) AS e ON (e->>'sid')::uuid = ins.source_id
    CROSS JOIN LATERAL jsonb_array_elements(COALESCE(e->'lines', '[]'::jsonb)) AS l
    RETURNING 1
  )
  SELECT count(*) INTO v_count FROM ins;

  RETURN v_count;
END;
$$;

GRANT EXECUTE ON FUNCTION public.import_journal_entries(uuid, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.import_journal_entries(uuid, jsonb) FROM PUBLIC, anon;

-- ── 5. « À prendre » : recherche par numéro (207) ─────────────────────────
CREATE OR REPLACE FUNCTION public.livreur_claimable_orders(p_business_id UUID, p_phone TEXT DEFAULT NULL)
RETURNS TABLE (
  id               uuid,
  created_at       timestamptz,
  status           text,
  delivery_status  text,
  total            numeric,
  customer_name    text,
  delivery_address text,
  item_count       int,
  cash_on_delivery boolean,
  claimed_by_me    boolean,
  claimed_by_other boolean,
  my_open_count    int,
  claim_limit      int
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me     uuid := public._my_livreur_id(p_business_id);
  v_count  int;
  v_digits text := right(regexp_replace(COALESCE(p_phone, ''), '\D', '', 'g'), 9);
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux livreurs de cet établissement'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_phone IS NOT NULL AND length(v_digits) < 7 THEN
    RAISE EXCEPTION 'NUMERO_TROP_COURT: saisissez au moins 7 chiffres du numéro du client'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_count := public._livreur_open_count(v_me);

  RETURN QUERY
  SELECT o.id, o.created_at, o.status::text, o.delivery_status::text, o.total,
         o.customer_name::text, o.delivery_address::text,
         COALESCE((SELECT sum(oi.quantity)::int FROM order_items oi WHERE oi.order_id = o.id), 0),
         (o.status = 'pending' AND o.requested_payment_method = 'cash'),
         o.livreur_claim_id IS NOT DISTINCT FROM v_me,
         o.livreur_claim_id IS NOT NULL AND o.livreur_claim_id <> v_me,
         v_count,
         public._livreur_claim_limit()
    FROM orders o
   WHERE o.business_id = p_business_id
     AND o.delivery_type = 'delivery'
     AND o.livreur_id IS NULL
     AND o.status IN ('pending', 'paid')
     AND o.delivery_status IN ('pending', 'picking')
     AND o.created_at >= now() - interval '7 days'
     AND (p_phone IS NULL
          OR strpos(regexp_replace(COALESCE(o.customer_phone, ''), '\D', '', 'g'), v_digits) > 0)
   ORDER BY o.created_at ASC
   LIMIT 100;
END;
$$;

REVOKE ALL ON FUNCTION public.livreur_claimable_orders(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_claimable_orders(uuid, text) TO authenticated, service_role;

-- ── 6. Variantes par revendeur (190) ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public.reseller_variant_key(p_name TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = public
AS $$
  SELECT btrim(regexp_replace(
    lower(translate(
      COALESCE(p_name, ''),
      'àáâãäåçèéêëìíîïñòóôõöùúûüýÿÀÁÂÃÄÅÇÈÉÊËÌÍÎÏÑÒÓÔÕÖÙÚÛÜÝ',
      'aaaaaaceeeeiiiinooooouuuuyyaaaaaaceeeeiiiinooooouuuuy'
    )),
    '[ \t\n\r\f\v\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+', ' ', 'g'
  ), ' ');
$$;

GRANT EXECUTE ON FUNCTION public.reseller_variant_key(TEXT) TO authenticated, service_role;

-- Deux triggers : la clause WHEN (qui écarte, sans appeler la fonction, les
-- UPDATE où variants ne change pas réellement) ne peut pas citer NEW sur un
-- trigger qui couvre aussi DELETE.
DROP TRIGGER IF EXISTS trg_products_reseller_variant_rules ON public.products;
CREATE TRIGGER trg_products_reseller_variant_rules
  AFTER UPDATE OF variants ON public.products
  FOR EACH ROW
  WHEN (OLD.variants IS DISTINCT FROM NEW.variants)
  EXECUTE FUNCTION public.sync_reseller_variant_rules();

DROP TRIGGER IF EXISTS trg_products_reseller_variant_rules_del ON public.products;
CREATE TRIGGER trg_products_reseller_variant_rules_del
  AFTER DELETE ON public.products
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_reseller_variant_rules();
