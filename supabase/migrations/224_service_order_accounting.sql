-- ============================================================================
-- Migration 224 : travaux de l'atelier, comptabilité par versement et paiement
-- points + espèces
--
-- 1. Comptabilité. Tout le montant était écrit le jour du solde, sur le dernier mode de
--    paiement. Désormais :
--      · acompte : une écriture au jour où il est reçu, sur son mode de paiement, en 419
--        (avances reçues) ;
--      · solde : la vente entière (7065) au jour du solde, qui reprend les acomptes du 419 ;
--      · points de fidélité : une remise (7091), plus jamais de la caisse ;
--      · annulation : ce que le journal contient est inversé, l'argent étant rendu au client.
--        Annulé avant d'être comptabilisé, le travail n'y laisse rien.
--    Une vente déjà au journal n'est pas réécrite, sauf si son montant ou sa date a changé
--    (comme avant).
--
-- 2. pay_service_order_with_points : points et argent enregistrés ensemble. L'écran retirait
--    les points puis n'enregistrait que l'argent : le travail restait « à payer » pour la
--    valeur des points.
--
-- 3. Réparation des travaux restés bloqués par ce défaut.
--
-- À appliquer APRÈS la 222, et AVANT de déployer le web. Rejouable.
-- ============================================================================

-- ── 1. Comptabilité ─────────────────────────────────────────────────────────

-- Compte débité par un versement. Chèque : caisse, comme avant.
CREATE OR REPLACE FUNCTION public._service_payment_account(p_method text, OUT code text, OUT name text)
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT a.code, a.name
    FROM (VALUES ('576', 'Mobile Money'),
                 ('521', 'Banques – comptes courants'),
                 ('7091', 'RRR accordés sur ventes'),
                 ('571', 'Caisse')) AS a(code, name)
   WHERE a.code = CASE
           WHEN p_method IN ('mobile', 'mobile_money') THEN '576'
           WHEN p_method IN ('card', 'bank')           THEN '521'
           WHEN p_method = 'loyalty'                   THEN '7091'
           ELSE '571'
         END;
$$;
REVOKE ALL ON FUNCTION public._service_payment_account(text) FROM PUBLIC, anon, authenticated;

-- Ce que la comptabilité lit d'un travail
CREATE OR REPLACE FUNCTION public._service_orders_to_book(p_business_id uuid)
RETURNS TABLE (id uuid, status text, amount numeric, method text, settled_on date, cancelled_on date, ref text, detail text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT so.id, so.status,
         ROUND(COALESCE(NULLIF(so.paid_amount, 0), so.total, 0)::numeric, 2),
         so.payment_method,
         COALESCE(so.paid_at, so.created_at)::date,
         COALESCE(so.cancelled_at, now())::date,
         'OT-' || LPAD(so.order_number::text, GREATEST(4, LENGTH(so.order_number::text)), '0'),
         COALESCE(' - ' || NULLIF(so.subject_ref, ''), '') || COALESCE(' / ' || NULLIF(so.client_name, ''), '')
    FROM service_orders so
   WHERE so.business_id = p_business_id;
$$;
REVOKE ALL ON FUNCTION public._service_orders_to_book(uuid) FROM PUBLIC, anon, authenticated;

-- Écritures : source 'service_order', source_id = le travail (vente) ou le versement (acompte) ;
-- annulation : source 'refund', source_id = le travail.
CREATE OR REPLACE FUNCTION public.sync_service_orders_accounting(p_business_id UUID)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER := 0;
  v_n     INTEGER;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM business_members bm
                  WHERE bm.business_id = p_business_id AND bm.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Access denied';
  END IF;

  -- Deux encaissements simultanés : l'un après l'autre
  PERFORM pg_advisory_xact_lock(hashtext('sync_service_orders_accounting'), hashtext(p_business_id::text));

  -- Écritures périmées : montant ou date de la vente changés, travail rouvert. Refaites plus bas.
  DELETE FROM journal_entries je
   USING _service_orders_to_book(p_business_id) so
   WHERE je.business_id = p_business_id
     AND je.source_id = so.id
     AND ((je.source = 'refund' AND so.status <> 'annule')
       OR (je.source = 'service_order' AND so.status NOT IN ('paye', 'annule'))
       OR (je.source = 'service_order' AND so.status = 'paye'
           AND (je.entry_date <> so.settled_on
                OR so.amount <> (SELECT COALESCE(SUM(jl.credit), 0) FROM journal_lines jl
                                  WHERE jl.entry_id = je.id AND jl.account_code = '7065'))));

  -- Client ou objet modifié
  UPDATE journal_entries je
     SET reference = so.ref, description = 'Prestation ' || so.ref || so.detail
    FROM _service_orders_to_book(p_business_id) so
   WHERE je.business_id = p_business_id
     AND je.source = 'service_order'
     AND je.source_id = so.id
     AND so.status = 'paye'
     AND (je.reference, je.description) IS DISTINCT FROM (so.ref, 'Prestation ' || so.ref || so.detail);
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_count := v_count + v_n;

  -- Acomptes. Les points ne sont pas de l'argent : ils attendent la vente.
  WITH versements AS (
    SELECT p.id, p.amount, p.paid_at::date AS paid_on, so.id AS so_id, so.status, so.settled_on, so.ref, so.detail,
           a.code, a.name,
           ROW_NUMBER() OVER (PARTITION BY p.order_id ORDER BY p.paid_at, p.id) AS rang
      FROM _service_orders_to_book(p_business_id) so
      JOIN service_order_payments p ON p.order_id = so.id
      CROSS JOIN LATERAL _service_payment_account(p.method) a
     WHERE p.method <> 'loyalty' AND p.amount <> 0
  ), todo AS (
    SELECT * FROM versements v
     WHERE v.status <> 'annule'
       AND (v.status <> 'paye' OR v.paid_on < v.settled_on)
       AND NOT EXISTS (SELECT 1 FROM journal_entries je
                        WHERE je.business_id = p_business_id AND je.source = 'service_order'
                          AND je.source_id IN (v.id, v.so_id))
  ), entries AS (
    INSERT INTO journal_entries (business_id, entry_date, reference, description, source, source_id, created_by)
    SELECT p_business_id, paid_on, ref,
           -- Le rang distingue deux versements égaux du même jour (contrôle des doublons du journal)
           'Acompte ' || ref || CASE WHEN rang > 1 THEN ' (' || rang || 'e versement)' ELSE '' END || detail,
           'service_order', id, auth.uid()
      FROM todo
    RETURNING id, source_id
  ), lines AS (
    INSERT INTO journal_lines (entry_id, account_code, account_name, debit, credit)
    SELECT e.id, l.code, l.name, GREATEST(l.amount, 0), GREATEST(-l.amount, 0)
      FROM entries e
      JOIN todo t ON t.id = e.source_id
      CROSS JOIN LATERAL (VALUES (t.code, t.name, t.amount),
                                 ('419', 'Clients – avances et acomptes reçus', -t.amount)) AS l(code, name, amount)
  )
  SELECT COUNT(*) INTO v_n FROM entries;
  v_count := v_count + v_n;

  -- Ventes, au jour du solde
  WITH todo AS (
    SELECT * FROM _service_orders_to_book(p_business_id) so
     WHERE so.status = 'paye' AND so.amount > 0
       AND NOT EXISTS (SELECT 1 FROM journal_entries je
                        WHERE je.business_id = p_business_id AND je.source = 'service_order' AND je.source_id = so.id)
  ), entries AS (
    INSERT INTO journal_entries (business_id, entry_date, reference, description, source, source_id, created_by)
    SELECT p_business_id, settled_on, ref, 'Prestation ' || ref || detail, 'service_order', id, auth.uid()
      FROM todo
    RETURNING id, source_id
  ), parts AS (
    SELECT p.order_id, p.amount,
           CASE WHEN je.id IS NULL THEN a.code ELSE '419' END AS code,
           CASE WHEN je.id IS NULL THEN a.name ELSE 'Clients – avances et acomptes reçus' END AS name
      FROM todo t
      JOIN service_order_payments p ON p.order_id = t.id
      CROSS JOIN LATERAL _service_payment_account(p.method) a
      LEFT JOIN journal_entries je ON je.business_id = p_business_id AND je.source = 'service_order' AND je.source_id = p.id
    UNION ALL
    -- Montant sans versement détaillé : facture payée puis corrigée, ordres d'avant la 035
    SELECT t.id, t.amount - COALESCE((SELECT SUM(p.amount) FROM service_order_payments p WHERE p.order_id = t.id), 0),
           a.code, a.name
      FROM todo t
      CROSS JOIN LATERAL _service_payment_account(t.method) a
  ), lines AS (
    INSERT INTO journal_lines (entry_id, account_code, account_name, debit, credit)
    SELECT e.id, p.code, p.name, GREATEST(SUM(p.amount), 0), GREATEST(-SUM(p.amount), 0)
      FROM entries e JOIN parts p ON p.order_id = e.source_id
     GROUP BY e.id, p.code, p.name
    HAVING SUM(p.amount) <> 0
    UNION ALL
    SELECT e.id, '7065', 'Prestations de services', 0, t.amount
      FROM entries e JOIN todo t ON t.id = e.source_id
  )
  SELECT COUNT(*) INTO v_n FROM entries;
  v_count := v_count + v_n;

  -- Annulations : chaque compte mouvementé revient à zéro
  WITH cancelled AS (
    SELECT * FROM _service_orders_to_book(p_business_id) so
     WHERE so.status = 'annule'
       AND NOT EXISTS (SELECT 1 FROM journal_entries je
                        WHERE je.business_id = p_business_id AND je.source = 'refund' AND je.source_id = so.id)
  ), keys AS (
    SELECT id AS so_id, id AS source_id FROM cancelled
    UNION ALL
    SELECT c.id, p.id FROM cancelled c JOIN service_order_payments p ON p.order_id = c.id
  ), balances AS (
    SELECT k.so_id, jl.account_code, MIN(jl.account_name) AS account_name, SUM(jl.debit - jl.credit) AS amount
      FROM keys k
      JOIN journal_entries je ON je.business_id = p_business_id AND je.source = 'service_order' AND je.source_id = k.source_id
      JOIN journal_lines jl ON jl.entry_id = je.id
     GROUP BY k.so_id, jl.account_code
    HAVING SUM(jl.debit - jl.credit) <> 0
  ), entries AS (
    INSERT INTO journal_entries (business_id, entry_date, reference, description, source, source_id, created_by)
    SELECT p_business_id, cancelled_on, ref, 'Annulation ' || ref || detail, 'refund', id, auth.uid()
      FROM cancelled
     WHERE id IN (SELECT so_id FROM balances)
    RETURNING id, source_id
  ), lines AS (
    INSERT INTO journal_lines (entry_id, account_code, account_name, debit, credit)
    SELECT e.id, b.account_code, b.account_name, GREATEST(-b.amount, 0), GREATEST(b.amount, 0)
      FROM entries e JOIN balances b ON b.so_id = e.source_id
  )
  SELECT COUNT(*) INTO v_n FROM entries;

  RETURN v_count + v_n;
END;
$$;
REVOKE ALL ON FUNCTION public.sync_service_orders_accounting(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sync_service_orders_accounting(uuid) TO authenticated, service_role;

-- ── 2. Points + argent, en une seule opération ──────────────────────────────
-- Mêmes contrôles que create_order (198). p_amount = 0 : tout est réglé en points.
CREATE OR REPLACE FUNCTION public.pay_service_order_with_points(
  p_id uuid, p_points integer, p_amount numeric, p_method text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order   service_orders%ROWTYPE;
  v_config  loyalty_config%ROWTYPE;
  v_name    text;
  v_balance integer;
  v_value   numeric;
  v_result  json;
BEGIN
  SELECT * INTO v_order FROM service_orders WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Travail introuvable : %', p_id;
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);

  v_name := NULLIF(btrim(v_order.client_name), '');
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'FIDELITE_CLIENT_MANQUANT' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO v_config FROM loyalty_config WHERE business_id = v_order.business_id;
  IF NOT COALESCE(v_config.is_active, false) THEN
    RAISE EXCEPTION 'FIDELITE_INACTIVE' USING ERRCODE = 'check_violation';
  END IF;
  IF COALESCE(p_points, 0) < GREATEST(v_config.min_redeem, 1) THEN
    RAISE EXCEPTION 'FIDELITE_MIN_NON_ATTEINT: % pts requis', v_config.min_redeem USING ERRCODE = 'check_violation';
  END IF;

  -- Les mêmes points ne peuvent pas servir sur deux travaux à la fois
  PERFORM pg_advisory_xact_lock(hashtext('loyalty:' || v_order.business_id), hashtext(lower(v_name)));
  SELECT COALESCE(SUM(points) FILTER (WHERE type <> 'earn' OR expires_at IS NULL OR expires_at >= CURRENT_DATE), 0)
    INTO v_balance
    FROM loyalty_transactions
   WHERE business_id = v_order.business_id AND lower(btrim(client_name)) = lower(v_name);
  IF v_balance < p_points THEN
    RAISE EXCEPTION 'FIDELITE_SOLDE_INSUFFISANT: solde % pts, requis % pts', v_balance, p_points
      USING ERRCODE = 'check_violation';
  END IF;

  v_value := p_points * v_config.point_value;
  IF v_value > v_order.total - COALESCE(v_order.paid_amount, 0) THEN
    RAISE EXCEPTION 'MONTANT_SUPERIEUR_AU_RESTE: Le reste à payer a changé. Fermez cette fenêtre et recommencez.'
      USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO loyalty_transactions (business_id, client_name, client_phone, type, points, service_order_id, note)
  VALUES (v_order.business_id, v_name, v_order.client_phone, 'redeem', -p_points, p_id, 'Remise ' || v_value || ' CFA');

  v_result := public.pay_service_order(p_id, v_value, 'loyalty');
  IF COALESCE(p_amount, 0) > 0 AND NOT (v_result->>'is_fully_paid')::boolean THEN
    v_result := public.pay_service_order(p_id, p_amount, p_method);
  END IF;
  RETURN v_result;
END;
$$;
REVOKE ALL ON FUNCTION public.pay_service_order_with_points(uuid, integer, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.pay_service_order_with_points(uuid, integer, numeric, text) TO authenticated, service_role;

-- ── 3. Travaux restés « à payer » pour la valeur des points ─────────────────
-- Des points ont été retirés au client pour ce travail (valeur écrite dans la note du retrait)
-- mais jamais comptés comme payés : on ajoute ce versement, à la date du retrait. Le travail
-- est soldé s'il ne reste plus rien, à la date du dernier versement.
WITH used AS (
  SELECT service_order_id AS id, MAX(created_at) AS used_at,
         SUM(NULLIF(regexp_replace(note, '\D', '', 'g'), '')::numeric) AS value
    FROM loyalty_transactions
   WHERE type = 'redeem' AND service_order_id IS NOT NULL AND note LIKE 'Remise %'
   GROUP BY service_order_id
), missing AS (
  SELECT so.id, so.business_id, u.used_at,
         LEAST(u.value - COALESCE((SELECT SUM(amount) FROM service_order_payments WHERE order_id = so.id AND method = 'loyalty'), 0),
               so.total - COALESCE(so.paid_amount, 0)) AS amount,
         GREATEST(u.used_at, (SELECT MAX(paid_at) FROM service_order_payments WHERE order_id = so.id)) AS last_paid_at
    FROM service_orders so
    JOIN used u ON u.id = so.id
   WHERE so.status NOT IN ('paye', 'annule')
), added AS (
  INSERT INTO service_order_payments (order_id, business_id, amount, method, paid_at)
  SELECT id, business_id, amount, 'loyalty', used_at FROM missing WHERE amount > 0
  RETURNING order_id
)
UPDATE service_orders so
   SET paid_amount    = COALESCE(so.paid_amount, 0) + m.amount,
       payment_method = COALESCE(so.payment_method, 'loyalty'),
       status         = CASE WHEN COALESCE(so.paid_amount, 0) + m.amount >= so.total THEN 'paye' ELSE so.status END,
       paid_at        = CASE WHEN COALESCE(so.paid_amount, 0) + m.amount >= so.total THEN m.last_paid_at ELSE so.paid_at END
  FROM missing m
  JOIN added a ON a.order_id = m.id
 WHERE so.id = m.id;
