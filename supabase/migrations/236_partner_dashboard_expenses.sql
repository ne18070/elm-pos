-- ============================================================================
-- Migration 236 : tableau de bord et dépenses dans l'espace partenaire (app)
--
-- 1. _member_can(business, permission, rôles par défaut) : même règle que
--    checkPermission (renderer/lib/permissions.ts) pour l'établissement DONNÉ —
--    droit personnalisé (member_permission_overrides) s'il existe, sinon le rôle.
--    _business_has_feature : businesses.features ou types (hasFeature).
--
-- 2. partner_dashboard(business, début, fin exclue) — permission view_analytics.
--    Ventes = même règle que getAnalyticsSummary (services/supabase/analytics.ts) :
--    commandes `paid` créées dans la période (total) + travaux `paye` payés dans la
--    période (paid_amount). Dépenses (view_depenses) et « Ventes − dépenses »
--    (view_financials) ne sont rendues qu'à ceux qui ont ces droits (null sinon).
--
-- 3. Dépenses = écritures manuelles du journal avec un débit en 6xx, comme la page
--    web /depenses. record_expense écrit l'écriture et ses deux lignes en UNE
--    transaction (le web fait deux requêtes) ; les comptes viennent de
--    _expense_category, même table que EXPENSE_TYPES de la page web — changer les
--    deux ensemble. Passe par SECURITY DEFINER : la policy je_insert (005) ne laisse
--    écrire que owner/admin, alors que manage_expenses inclut le manager.
--    list_expenses (view_depenses), delete_expense (delete_expense : owner/admin).
--    La page web /depenses passe aussi par ces fonctions.
--
-- 4. Véhicule lié à une dépense : journal_entries.vehicle_id (rental_vehicles ou
--    voitures de l'établissement). La page web le mettait dans source_id, ce qui
--    refusait une 2e dépense pour le même véhicule (index unique je_biz_source_uidx,
--    que l'import du journal utilise : on n'y touche pas). Les anciennes dépenses
--    gardent leur source_id.
--
-- À appliquer APRÈS la 235. Rejouable.
-- ============================================================================

-- ── 1. Droits ───────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._member_can(
  p_business_id   UUID,
  p_permission    TEXT,
  p_default_roles TEXT[]
) RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN public._member_role(p_business_id) IS NULL THEN false
    ELSE COALESCE(
      (SELECT o.granted
         FROM member_permission_overrides o
        WHERE o.business_id = p_business_id
          AND o.user_id     = auth.uid()
          AND o.permission  = p_permission),
      public._member_role(p_business_id) = ANY (p_default_roles)
    )
  END;
$$;
REVOKE ALL ON FUNCTION public._member_can(UUID, TEXT, TEXT[]) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._business_has_feature(p_business_id UUID, p_features TEXT[])
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM businesses b
     WHERE b.id = p_business_id
       AND (COALESCE(b.features, '{}') && p_features OR COALESCE(b.types, '{}') && p_features)
  );
$$;
REVOKE ALL ON FUNCTION public._business_has_feature(UUID, TEXT[]) FROM PUBLIC, anon, authenticated;

-- Défauts de renderer/lib/permissions.ts
CREATE OR REPLACE FUNCTION public._can_view_expenses(p_business_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public._business_has_feature(p_business_id, ARRAY['expenses', 'comptabilite'])
     AND public._member_can(p_business_id, 'view_depenses', ARRAY['manager', 'admin', 'owner']);
$$;
REVOKE ALL ON FUNCTION public._can_view_expenses(UUID) FROM PUBLIC, anon, authenticated;

-- ── 2. Tableau de bord ──────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.partner_dashboard(
  p_business_id UUID,
  p_start       DATE,
  p_end         DATE   -- exclue
) RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_from      TIMESTAMPTZ := p_start::timestamptz;
  v_to        TIMESTAMPTZ := p_end::timestamptz;
  v_days      INTEGER     := p_end - p_start;
  v_prev_from TIMESTAMPTZ := (p_start - (p_end - p_start))::timestamptz;
  v_expenses  BOOLEAN;
  v_profit    BOOLEAN;
  v_sales     NUMERIC;
  v_count     INTEGER;
  v_prev      NUMERIC;
  v_spent     NUMERIC;
  v_to_collect NUMERIC;
  v_daily     JSONB;
  v_top       JSONB;
BEGIN
  IF NOT public._member_can(p_business_id, 'view_analytics', ARRAY['manager', 'admin', 'owner']) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: les statistiques sont réservées aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_start IS NULL OR p_end IS NULL OR v_days < 1 OR v_days > 400 THEN
    RAISE EXCEPTION 'PERIODE_INVALIDE: choisissez une période de 1 à 400 jours' USING ERRCODE = '22023';
  END IF;

  v_expenses := public._can_view_expenses(p_business_id);
  v_profit   := v_expenses AND public._member_can(p_business_id, 'view_financials', ARRAY['admin', 'owner']);

  -- Ventes encaissées, par jour
  WITH sales AS (
    SELECT o.created_at::date AS d, o.total::numeric AS amount
      FROM orders o
     WHERE o.business_id = p_business_id AND o.status = 'paid'
       AND o.created_at >= v_from AND o.created_at < v_to
    UNION ALL
    SELECT so.paid_at::date, COALESCE(so.paid_amount, so.total)::numeric
      FROM service_orders so
     WHERE so.business_id = p_business_id AND so.status = 'paye'
       AND so.paid_at >= v_from AND so.paid_at < v_to
  ), days AS (
    SELECT gs::date AS d FROM generate_series(p_start, p_end - 1, interval '1 day') gs
  )
  SELECT
    (SELECT COALESCE(SUM(amount), 0) FROM sales),
    (SELECT COUNT(*) FROM sales),
    (SELECT jsonb_agg(jsonb_build_object('date', days.d, 'sales', COALESCE(s.total, 0)) ORDER BY days.d)
       FROM days
       LEFT JOIN (SELECT d, SUM(amount) AS total FROM sales GROUP BY d) s ON s.d = days.d)
    INTO v_sales, v_count, v_daily;

  -- Même période juste avant, pour comparer
  SELECT COALESCE(SUM(amount), 0) INTO v_prev FROM (
    SELECT o.total::numeric AS amount
      FROM orders o
     WHERE o.business_id = p_business_id AND o.status = 'paid'
       AND o.created_at >= v_prev_from AND o.created_at < v_from
    UNION ALL
    SELECT COALESCE(so.paid_amount, so.total)::numeric
      FROM service_orders so
     WHERE so.business_id = p_business_id AND so.status = 'paye'
       AND so.paid_at >= v_prev_from AND so.paid_at < v_from
  ) p;

  -- Reste à encaisser sur les ventes de la période (commandes en ligne non payées exclues,
  -- comme splitBilled : elles peuvent encore être annulées)
  SELECT COALESCE(SUM(r), 0) INTO v_to_collect FROM (
    SELECT GREATEST(o.total - LEAST(o.total, COALESCE(o.amount_paid, 0)), 0) AS r
      FROM orders o
     WHERE o.business_id = p_business_id AND o.status = 'pending'
       AND COALESCE(o.source, '') NOT IN ('whatsapp', 'boutique')
       AND o.created_at >= v_from AND o.created_at < v_to
    UNION ALL
    SELECT GREATEST(so.total - LEAST(so.total, COALESCE(so.paid_amount, 0)), 0)
      FROM service_orders so
     WHERE so.business_id = p_business_id AND so.status = 'termine'
       AND so.created_at >= v_from AND so.created_at < v_to
  ) t;

  -- Meilleures ventes (produits et prestations)
  SELECT COALESCE(jsonb_agg(t ORDER BY t.revenue DESC), '[]'::jsonb) INTO v_top FROM (
    SELECT name, SUM(quantity)::numeric AS quantity, SUM(revenue)::numeric AS revenue
      FROM (
        SELECT oi.name, oi.quantity, oi.total AS revenue
          FROM order_items oi
          JOIN orders o ON o.id = oi.order_id
         WHERE o.business_id = p_business_id AND o.status = 'paid'
           AND o.created_at >= v_from AND o.created_at < v_to
        UNION ALL
        SELECT soi.name, soi.quantity, soi.total
          FROM service_order_items soi
          JOIN service_orders so ON so.id = soi.order_id
         WHERE so.business_id = p_business_id AND so.status = 'paye'
           AND so.paid_at >= v_from AND so.paid_at < v_to
      ) x
     GROUP BY name
     ORDER BY SUM(revenue) DESC
     LIMIT 5
  ) t;

  IF v_expenses THEN
    SELECT COALESCE(SUM(l.debit), 0) INTO v_spent
      FROM journal_entries e
      JOIN journal_lines l ON l.entry_id = e.id
     WHERE e.business_id = p_business_id AND e.source = 'manual'
       AND e.entry_date >= p_start AND e.entry_date < p_end
       AND l.debit > 0 AND l.account_code LIKE '6%';
  END IF;

  RETURN jsonb_build_object(
    'sales_total',    v_sales,
    'sales_count',    v_count,
    'previous_sales', v_prev,
    'to_collect',     v_to_collect,
    'expenses_total', CASE WHEN v_expenses THEN v_spent END,
    'result',         CASE WHEN v_profit THEN v_sales - v_spent END,
    'daily',          COALESCE(v_daily, '[]'::jsonb),
    'top_items',      v_top
  );
END;
$$;
REVOKE ALL ON FUNCTION public.partner_dashboard(UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.partner_dashboard(UUID, DATE, DATE) TO authenticated, service_role;

-- ── 3. Dépenses ─────────────────────────────────────────────────────────────
ALTER TABLE public.journal_entries
  ADD COLUMN IF NOT EXISTS vehicle_id UUID;

-- Même table que EXPENSE_TYPES (renderer/app/(dashboard)/depenses/page.tsx)
CREATE OR REPLACE FUNCTION public._expense_category(p_category TEXT)
RETURNS TABLE (label TEXT, debit_code TEXT, debit_name TEXT, default_credit TEXT)
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT c.label, c.debit_code, c.debit_name, c.default_credit
    FROM (VALUES
      ('loyer',           'Loyer',                  '613', 'Loyers et charges locatives',  '571'),
      ('salaire',         'Salaires',               '641', 'Rémunérations du personnel',   '571'),
      ('cs',              'Charges sociales',       '646', 'Charges sociales',             '571'),
      ('transport',       'Transport',              '611', 'Transports sur achats',        '571'),
      ('telephone',       'Téléphone / Internet',   '625', 'Frais de télécommunications',  '571'),
      ('publicite',       'Publicité',              '621', 'Publicité, publications',      '571'),
      ('frais_banque',    'Frais bancaires',        '631', 'Frais bancaires',              '521'),
      ('impots',          'Impôts / Taxes',         '444', 'État —impôts et taxes divers', '571'),
      ('fournitures',     'Fournitures',            '604', 'Achats de fournitures',        '571'),
      ('eau_electricite', 'Eau / Électricité',      '626', 'Eau, gaz, électricité',        '571'),
      ('entretien',       'Entretien / Réparation', '615', 'Entretien et réparations',     '571'),
      ('autre',           'Autre dépense',          '628', 'Divers services extérieurs',   '571')
    ) AS c(id, label, debit_code, debit_name, default_credit)
   WHERE c.id = p_category;
$$;
REVOKE ALL ON FUNCTION public._expense_category(TEXT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_expense(
  p_business_id UUID,
  p_category    TEXT,
  p_amount      NUMERIC,
  p_date        DATE,
  p_description TEXT DEFAULT NULL,
  p_method      TEXT DEFAULT 'cash',  -- cash | card | mobile
  p_vehicle_id  UUID DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat         RECORD;
  v_credit_code TEXT;
  v_credit_name TEXT;
  v_amount      NUMERIC := round(p_amount, 2);
  v_entry       UUID;
BEGIN
  IF NOT public._business_has_feature(p_business_id, ARRAY['expenses'])
     OR NOT public._member_can(p_business_id, 'manage_expenses', ARRAY['manager', 'admin', 'owner']) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: vous ne pouvez pas enregistrer de dépense pour cette boutique'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_cat FROM public._expense_category(p_category);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'DEPENSE_INVALIDE: type de dépense inconnu' USING ERRCODE = '22023';
  END IF;
  IF v_amount IS NULL OR v_amount <= 0 THEN
    RAISE EXCEPTION 'DEPENSE_INVALIDE: le montant doit être supérieur à 0' USING ERRCODE = '22023';
  END IF;
  IF p_date IS NULL OR p_date > current_date + 1 THEN
    RAISE EXCEPTION 'DEPENSE_INVALIDE: la date ne peut pas être dans le futur' USING ERRCODE = '22023';
  END IF;
  IF p_vehicle_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM rental_vehicles v WHERE v.id = p_vehicle_id AND v.business_id = p_business_id)
     AND NOT EXISTS (SELECT 1 FROM voitures v WHERE v.id = p_vehicle_id AND v.business_id = p_business_id) THEN
    RAISE EXCEPTION 'DEPENSE_INVALIDE: véhicule introuvable' USING ERRCODE = '22023';
  END IF;

  v_credit_code := CASE p_method WHEN 'card' THEN '521' WHEN 'mobile' THEN '576' ELSE v_cat.default_credit END;
  v_credit_name := CASE v_credit_code
                     WHEN '521' THEN 'Banques —comptes courants'
                     WHEN '576' THEN 'Mobile Money'
                     ELSE 'Caisse' END;

  INSERT INTO journal_entries (business_id, entry_date, description, source, created_by, vehicle_id)
  VALUES (p_business_id, p_date, COALESCE(NULLIF(btrim(p_description), ''), v_cat.label), 'manual', auth.uid(),
          p_vehicle_id)
  RETURNING id INTO v_entry;

  INSERT INTO journal_lines (entry_id, account_code, account_name, debit, credit) VALUES
    (v_entry, v_cat.debit_code, v_cat.debit_name, v_amount, 0),
    (v_entry, v_credit_code,    v_credit_name,    0,        v_amount);

  RETURN v_entry;
END;
$$;
REVOKE ALL ON FUNCTION public.record_expense(UUID, TEXT, NUMERIC, DATE, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_expense(UUID, TEXT, NUMERIC, DATE, TEXT, TEXT, UUID) TO authenticated, service_role;

-- Dépenses de la période (300 au plus, les plus récentes d'abord) + total par compte
CREATE OR REPLACE FUNCTION public.list_expenses(
  p_business_id UUID,
  p_start       DATE,
  p_end         DATE   -- exclue
) RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_can_delete BOOLEAN;
  v_items      JSONB;
  v_by_account JSONB;
  v_total      NUMERIC;
BEGIN
  IF NOT public._can_view_expenses(p_business_id) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: le suivi des dépenses est réservé aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_start IS NULL OR p_end IS NULL OR p_end <= p_start OR p_end - p_start > 400 THEN
    RAISE EXCEPTION 'PERIODE_INVALIDE: choisissez une période de 1 à 400 jours' USING ERRCODE = '22023';
  END IF;
  v_can_delete := public._business_has_feature(p_business_id, ARRAY['expenses'])
              AND public._member_can(p_business_id, 'delete_expense', ARRAY['admin', 'owner']);

  WITH x AS (
    SELECT e.id, e.entry_date, e.description, e.created_at, e.created_by,
           SUM(l.debit) FILTER (WHERE l.debit > 0 AND l.account_code LIKE '6%')  AS amount,
           MIN(l.account_code) FILTER (WHERE l.debit > 0 AND l.account_code LIKE '6%') AS account_code,
           MIN(l.account_name) FILTER (WHERE l.debit > 0 AND l.account_code LIKE '6%') AS account_name,
           MIN(l.account_code) FILTER (WHERE l.credit > 0) AS paid_from
      FROM journal_entries e
      JOIN journal_lines l ON l.entry_id = e.id
     WHERE e.business_id = p_business_id AND e.source = 'manual'
       AND e.entry_date >= p_start AND e.entry_date < p_end
     GROUP BY e.id
    HAVING SUM(l.debit) FILTER (WHERE l.debit > 0 AND l.account_code LIKE '6%') > 0
  )
  SELECT
    (SELECT COALESCE(SUM(amount), 0) FROM x),
    (SELECT COALESCE(jsonb_agg(jsonb_build_object(
         'account_code', account_code, 'account_name', account_name, 'amount', total
       ) ORDER BY total DESC), '[]'::jsonb)
       FROM (SELECT account_code, MIN(account_name) AS account_name, SUM(amount) AS total
               FROM x GROUP BY account_code) a),
    (SELECT COALESCE(jsonb_agg(jsonb_build_object(
         'id', x.id, 'date', x.entry_date, 'description', x.description, 'amount', x.amount,
         'account_code', x.account_code, 'account_name', x.account_name,
         'method', CASE x.paid_from WHEN '521' THEN 'card' WHEN '576' THEN 'mobile' ELSE 'cash' END,
         'created_by_name', NULLIF(u.full_name, '')
       ) ORDER BY x.entry_date DESC, x.created_at DESC), '[]'::jsonb)
       FROM (SELECT * FROM x ORDER BY entry_date DESC, created_at DESC LIMIT 300) x
       LEFT JOIN users u ON u.id = x.created_by)
    INTO v_total, v_by_account, v_items;

  RETURN jsonb_build_object(
    'total', v_total, 'by_account', v_by_account, 'items', v_items, 'can_delete', v_can_delete
  );
END;
$$;
REVOKE ALL ON FUNCTION public.list_expenses(UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_expenses(UUID, DATE, DATE) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.delete_expense(p_entry_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business UUID;
BEGIN
  SELECT e.business_id INTO v_business
    FROM journal_entries e
   WHERE e.id = p_entry_id AND e.source = 'manual'
     AND EXISTS (SELECT 1 FROM journal_lines l
                  WHERE l.entry_id = e.id AND l.debit > 0 AND l.account_code LIKE '6%');
  IF v_business IS NULL THEN
    RAISE EXCEPTION 'DEPENSE_INTROUVABLE: cette dépense n''existe plus' USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT public._business_has_feature(v_business, ARRAY['expenses'])
     OR NOT public._member_can(v_business, 'delete_expense', ARRAY['admin', 'owner']) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: seuls le propriétaire et les administrateurs suppriment une dépense'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  DELETE FROM journal_entries WHERE id = p_entry_id;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_expense(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_expense(UUID) TO authenticated, service_role;
