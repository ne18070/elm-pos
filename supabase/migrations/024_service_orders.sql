-- Deux migrations regroupées sous le même numéro (numéros uniques exigés par Supabase).
-- 1/2 : ancien fichier 024_add_logo_to_owner_report.sql

-- Update get_vehicle_owner_report to include business logo_url
CREATE OR REPLACE FUNCTION get_vehicle_owner_report(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_rental RECORD;
  v_sale RECORD;
  v_total numeric := 0;
  v_commission numeric := 0;
BEGIN
  SELECT rv.*, b.name AS business_name, b.currency, b.phone AS business_phone, b.logo_url AS business_logo
  INTO v_rental
  FROM rental_vehicles rv
  JOIN businesses b ON b.id = rv.business_id
  WHERE rv.owner_report_token = p_token
  LIMIT 1;

  IF FOUND THEN
    SELECT COALESCE(SUM(c.total_amount), 0)
    INTO v_total
    FROM contracts c
    WHERE c.vehicle_id = v_rental.id
      AND c.status IN ('sent', 'signed', 'active', 'archived');

    v_commission := CASE
      WHEN v_rental.owner_type = 'third_party' AND v_rental.commission_type = 'fixed'
        THEN LEAST(v_total, GREATEST(0, v_rental.commission_value))
      WHEN v_rental.owner_type = 'third_party'
        THEN LEAST(v_total, GREATEST(0, v_total * (v_rental.commission_value / 100)))
      ELSE v_total
    END;

    RETURN jsonb_build_object(
      'kind', 'rental',
      'business_name', v_rental.business_name,
      'business_phone', v_rental.business_phone,
      'business_logo', v_rental.business_logo,
      'currency', v_rental.currency,
      'vehicle', jsonb_build_object(
        'name', v_rental.name,
        'brand', v_rental.brand,
        'model', v_rental.model,
        'year', v_rental.year,
        'plate', v_rental.license_plate,
        'image', v_rental.image_url,
        'owner_name', v_rental.owner_name,
        'owner_phone', v_rental.owner_phone,
        'commission_type', v_rental.commission_type,
        'commission_value', v_rental.commission_value
      ),
      'totals', jsonb_build_object(
        'gross', v_total,
        'commission', v_commission,
        'owner_share', GREATEST(0, v_total - v_commission)
      ),
      'rentals', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'client_name', c.client_name,
          'start_date', c.start_date,
          'start_time', c.start_time,
          'end_date', c.end_date,
          'end_time', c.end_time,
          'status', c.status,
          'total_amount', c.total_amount,
          'amount_paid', c.amount_paid
        ) ORDER BY c.start_date DESC)
        FROM contracts c
        WHERE c.vehicle_id = v_rental.id
          AND c.status IN ('sent', 'signed', 'archived', 'cancelled')
      ), '[]'::jsonb),
      'sales', '[]'::jsonb,
      'expenses', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'date', je.entry_date,
          'label', je.description,
          'amount', COALESCE((
            SELECT SUM(jl.debit)
            FROM journal_lines jl
            WHERE jl.entry_id = je.id
              AND jl.account_code LIKE '6%'
          ), 0)
        ) ORDER BY je.entry_date DESC)
        FROM journal_entries je
        WHERE je.source = 'manual'
          AND je.source_id = v_rental.id
      ), '[]'::jsonb)
    );
  END IF;

  SELECT v.*, b.name AS business_name, b.currency, b.phone AS business_phone, b.logo_url AS business_logo
  INTO v_sale
  FROM voitures v
  JOIN businesses b ON b.id = v.business_id
  WHERE v.owner_report_token = p_token
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  v_total := CASE WHEN v_sale.statut = 'vendu' THEN v_sale.prix ELSE 0 END;
  v_commission := CASE
    WHEN v_sale.owner_type = 'third_party' AND v_sale.commission_type = 'fixed'
      THEN LEAST(v_total, GREATEST(0, v_sale.commission_value))
    WHEN v_sale.owner_type = 'third_party'
      THEN LEAST(v_total, GREATEST(0, v_total * (v_sale.commission_value / 100)))
    ELSE v_total
  END;

  RETURN jsonb_build_object(
    'kind', 'sale',
    'business_name', v_sale.business_name,
    'business_phone', v_sale.business_phone,
    'business_logo', v_sale.business_logo,
    'currency', v_sale.currency,
    'vehicle', jsonb_build_object(
      'name', concat_ws(' ', v_sale.marque, v_sale.modele),
      'brand', v_sale.marque,
      'model', v_sale.modele,
      'year', v_sale.annee,
      'plate', NULL,
      'image', v_sale.image_principale,
      'owner_name', v_sale.owner_name,
      'owner_phone', v_sale.owner_phone,
      'commission_type', v_sale.commission_type,
      'commission_value', v_sale.commission_value
    ),
    'totals', jsonb_build_object(
      'gross', v_total,
      'commission', v_commission,
      'owner_share', GREATEST(0, v_total - v_commission)
    ),
    'rentals', '[]'::jsonb,
    'sales', jsonb_build_array(jsonb_build_object(
      'status', v_sale.statut,
      'price', v_sale.prix,
      'updated_at', v_sale.updated_at
    )),
    'expenses', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'date', je.entry_date,
        'label', je.description,
        'amount', COALESCE((
          SELECT SUM(jl.debit)
          FROM journal_lines jl
          WHERE jl.entry_id = je.id
            AND jl.account_code LIKE '6%'
        ), 0)
      ) ORDER BY je.entry_date DESC)
      FROM journal_entries je
      WHERE je.source = 'manual'
        AND je.source_id = v_sale.id
    ), '[]'::jsonb)
  );
END;
$$;


-- ─────────────────────────────────────────────────────────────────────────────
-- 2/2 : ancien fichier 024_service_orders.sql

-- ============================================================
-- Module Prestations de Service (flexible — lavage, billet,
-- réparation, mécanique, conseil, etc.)
-- ============================================================

-- Catalogue des types de prestations
CREATE TABLE IF NOT EXISTS service_catalog (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id   UUID NOT NULL REFERENCES businesses(id) ON DELETE CASCADE,
  name          TEXT NOT NULL,
  category      TEXT NOT NULL DEFAULT 'autre',  -- 'lavage','vidange','mecanique','autre'
  price         NUMERIC(10,2) NOT NULL DEFAULT 0,
  duration_min  INT,                            -- durée estimée en minutes
  is_active     BOOLEAN NOT NULL DEFAULT true,
  sort_order    INT NOT NULL DEFAULT 0,
  created_at    TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_service_catalog_business ON service_catalog(business_id);

-- Sujets de service (générique : véhicule, appareil, billet, client…)
-- 'reference' est l'identifiant principal libre (plaque, n° série, nom, n° billet…)
-- 'type_sujet' permet au métier de qualifier ce qu'il suit (vehicule, appareil, billet, client, autre)
-- 'designation' est une description libre (marque + modèle + couleur, compagnie + vol, etc.)
CREATE TABLE IF NOT EXISTS service_subjects (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id     UUID NOT NULL REFERENCES businesses(id) ON DELETE CASCADE,
  client_id       UUID REFERENCES clients(id) ON DELETE SET NULL,
  reference       TEXT NOT NULL,      -- identifiant principal (plaque, n° série, nom…)
  type_sujet      TEXT NOT NULL DEFAULT 'vehicule',
  designation     TEXT,               -- description libre (Toyota Corolla / iPhone 12 / DKR→CDG)
  notes           TEXT,
  created_at      TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_service_subjects_business ON service_subjects(business_id);
CREATE INDEX IF NOT EXISTS idx_service_subjects_ref      ON service_subjects(business_id, reference);

-- Ordres de travail / Bons de prestation (OT)
CREATE TABLE IF NOT EXISTS service_orders (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id     UUID NOT NULL REFERENCES businesses(id) ON DELETE CASCADE,
  order_number    SERIAL,                       -- numéro interne affiché (OT-0001…)
  subject_id      UUID REFERENCES service_subjects(id) ON DELETE SET NULL,
  subject_ref     TEXT,               -- copie de service_subjects.reference
  subject_type    TEXT,               -- copie de service_subjects.type_sujet
  subject_info    TEXT,               -- copie de service_subjects.designation
  client_name     TEXT,
  client_phone    TEXT,
  status          TEXT NOT NULL DEFAULT 'attente'
                    CHECK (status IN ('attente','en_cours','termine','paye','annule')),
  total           NUMERIC(10,2) NOT NULL DEFAULT 0,
  paid_amount     NUMERIC(10,2) NOT NULL DEFAULT 0,
  payment_method  TEXT,
  notes           TEXT,
  started_at      TIMESTAMPTZ,
  finished_at     TIMESTAMPTZ,
  paid_at         TIMESTAMPTZ,
  created_by      UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at      TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_service_orders_business   ON service_orders(business_id);
CREATE INDEX IF NOT EXISTS idx_service_orders_status     ON service_orders(business_id, status);
CREATE INDEX IF NOT EXISTS idx_service_orders_created_at ON service_orders(business_id, created_at DESC);

-- Lignes de prestation par OT
CREATE TABLE IF NOT EXISTS service_order_items (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id    UUID NOT NULL REFERENCES service_orders(id) ON DELETE CASCADE,
  service_id  UUID REFERENCES service_catalog(id) ON DELETE SET NULL,
  name        TEXT NOT NULL,
  price       NUMERIC(10,2) NOT NULL DEFAULT 0,
  quantity    INT NOT NULL DEFAULT 1,
  total       NUMERIC(10,2) NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_service_order_items_order ON service_order_items(order_id);

-- ============================================================
-- RLS
-- ============================================================

ALTER TABLE service_catalog      ENABLE ROW LEVEL SECURITY;
ALTER TABLE service_subjects     ENABLE ROW LEVEL SECURITY;
ALTER TABLE service_orders       ENABLE ROW LEVEL SECURITY;
ALTER TABLE service_order_items  ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "service_catalog_member"     ON service_catalog;
DROP POLICY IF EXISTS "service_subjects_member"    ON service_subjects;
DROP POLICY IF EXISTS "service_orders_member"      ON service_orders;
DROP POLICY IF EXISTS "service_order_items_member" ON service_order_items;

CREATE POLICY "service_catalog_member" ON service_catalog
  FOR ALL TO authenticated
  USING  (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()))
  WITH CHECK (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()));

CREATE POLICY "service_subjects_member" ON service_subjects
  FOR ALL TO authenticated
  USING  (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()))
  WITH CHECK (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()));

CREATE POLICY "service_orders_member" ON service_orders
  FOR ALL TO authenticated
  USING  (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()))
  WITH CHECK (business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid()));

CREATE POLICY "service_order_items_member" ON service_order_items
  FOR ALL TO authenticated
  USING  (order_id IN (SELECT id FROM service_orders WHERE business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid())))
  WITH CHECK (order_id IN (SELECT id FROM service_orders WHERE business_id IN (SELECT business_id FROM business_members WHERE user_id = auth.uid())));
