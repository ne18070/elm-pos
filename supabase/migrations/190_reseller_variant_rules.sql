-- ============================================================================
-- Migration 190 : variantes proposées par revendeur
--
-- Ce qui est restreint par revendeur, ce sont les variantes de
-- conditionnement (Pièce / Paquet / Carton…) portées par products.variants
-- (JSONB). Retire au passage resellers.allowed_price_types, ajouté par une
-- ancienne version de la migration 190 (types de prix) sur les bases où elle a tourné.
--
-- 1. resellers.disabled_variants : noms de variantes NON proposées au
--    revendeur, sur tout le catalogue. Nom normalisé (minuscules, sans
--    accents ni espaces superflus) — variantKey() dans
--    services/supabase/resellers.ts, reseller_variant_key() ici.
--    Vide = toutes proposées ; une variante créée plus tard l'est par défaut.
-- 2. resellers.variant_overrides : exceptions par produit, prioritaires, dans
--    les deux sens : { "<product_id>": { "<clé variante>": true | false } }.
-- 3. reseller_variant_allowed() porte la règle (exception, sinon générale).
-- 4. create_order refuse une commande revendeur (orders.reseller_id) dont le
--    revendeur n'est pas de l'établissement (REVENDEUR_INVALIDE), ou qui
--    contient une ligne payante sur une variante non proposée — ou sans
--    variante sur un produit dont aucune variante n'est proposée. Garde-fou
--    pour un onglet resté ouvert ou un appel direct à l'API ; contrôle fait
--    après l'idempotence (client_order_id), donc sans effet sur le rejeu d'une
--    vente hors ligne déjà enregistrée.
--    Erreur « VARIANTE_NON_PROPOSEE: <Produit - Variante> (revendeur <Nom>) »,
--    traduite par orderErrorMessage (renderer/lib/net.ts). Corps de
--    create_order identique à 168 ; seul ce contrôle est ajouté.
-- 5. Trigger sur products : les règles suivent le catalogue.
--    - Renommage (même id de variante) : l'état effectif pour chaque
--      revendeur est conservé (exception posée si besoin).
--    - Variante / produit supprimé : ses exceptions disparaissent.
--    - Exceptions égales à la règle générale : retirées.
--    - Nom absent de tout produit de l'établissement : retiré de
--      disabled_variants.
-- ============================================================================

-- ── 1-2. Colonnes ─────────────────────────────────────────────────────────────

ALTER TABLE public.resellers
  DROP CONSTRAINT IF EXISTS resellers_allowed_price_types_check;

ALTER TABLE public.resellers
  DROP COLUMN IF EXISTS allowed_price_types;

ALTER TABLE public.resellers
  ADD COLUMN IF NOT EXISTS disabled_variants TEXT[] NOT NULL DEFAULT '{}'::TEXT[];

COMMENT ON COLUMN public.resellers.disabled_variants IS
  'Noms normalisés (minuscules, sans accents) des variantes produit NON proposées à ce revendeur. Vide = toutes.';

ALTER TABLE public.resellers
  ADD COLUMN IF NOT EXISTS variant_overrides JSONB NOT NULL DEFAULT '{}'::JSONB;

ALTER TABLE public.resellers
  DROP CONSTRAINT IF EXISTS resellers_variant_overrides_check;

ALTER TABLE public.resellers
  ADD CONSTRAINT resellers_variant_overrides_check
  CHECK (jsonb_typeof(variant_overrides) = 'object');

COMMENT ON COLUMN public.resellers.variant_overrides IS
  'Exceptions par produit : { product_id: { clé variante: proposée (bool) } }, prioritaires sur disabled_variants.';

-- ── 3. Règle ─────────────────────────────────────────────────────────────────

-- Clé de variante — DOIT rester identique à variantKey()
-- (services/supabase/resellers.ts), caractère pour caractère :
--   1. lettres accentuées de la table ci-dessous → lettre sans accent
--      (minuscules ET majuscules : indépendant de la collation pour lower) ;
--   2. minuscules ;
--   3. toute suite d'espaces de la classe explicite ci-dessous (dont
--      l'insécable U+00A0) → un espace, puis espaces de bord retirés.
-- Classe et table énumérées plutôt que \s / unaccent : leur contenu dépend
-- de la locale / du schéma de l'extension, pas celui de JavaScript.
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

-- Variante proposée à ce revendeur sur ce produit ? Exception produit, sinon
-- règle générale. Revendeur introuvable : oui (pas de restriction).
CREATE OR REPLACE FUNCTION public.reseller_variant_allowed(
  p_reseller_id  UUID,
  p_product_id   UUID,
  p_variant_name TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  SELECT COALESCE(
    (
      SELECT CASE jsonb_typeof(r.variant_overrides -> p_product_id::TEXT -> k.key)
               WHEN 'boolean' THEN (r.variant_overrides -> p_product_id::TEXT ->> k.key)::BOOLEAN
               ELSE NOT (k.key = ANY (COALESCE(r.disabled_variants, '{}'::TEXT[])))
             END
      FROM public.resellers r
      CROSS JOIN LATERAL (SELECT public.reseller_variant_key(p_variant_name) AS key) k
      WHERE r.id = p_reseller_id
    ),
    TRUE
  );
$$;

GRANT EXECUTE ON FUNCTION public.reseller_variant_allowed(UUID, UUID, TEXT) TO authenticated, service_role;

-- ── 4. create_order ──────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.create_order(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order_id        UUID;
  v_order           JSONB;
  v_item            JSONB;
  v_payment         JSONB;
  v_status          TEXT;
  v_pay_method      TEXT;
  v_pay_amount      NUMERIC;
  v_hotel_res_id    UUID;
  v_business_id     UUID := (order_data->>'business_id')::UUID;
  v_client_order_id UUID := NULLIF(order_data->>'client_order_id', '')::UUID;
  v_need            NUMERIC;
  v_stock           NUMERIC;
  v_track           BOOLEAN;
  v_pname           TEXT;
  v_sub_in          NUMERIC;
  v_disc_in         NUMERIC;
  v_item_count      NUMERIC;
  v_cid             UUID;
  v_c               coupons%ROWTYPE;
  v_lty_name        TEXT;
  v_lty_points      INTEGER;
  v_lty_active      BOOLEAN;
  v_lty_pvalue      NUMERIC;
  v_lty_min         INTEGER;
  v_lty_balance     INTEGER;
  v_reseller_id     UUID := NULLIF(order_data->>'reseller_id', '')::UUID;
  v_reseller_name   TEXT;
  v_vname           TEXT;
BEGIN
  -- ── Contrôle d'accès (migration 168) ───────────────────────────────────────
  IF auth.role() IS DISTINCT FROM 'service_role'
     AND NOT COALESCE(public.is_superadmin(), false) THEN
    IF auth.uid() IS NULL OR NOT (
      EXISTS (SELECT 1 FROM public.business_members bm
               WHERE bm.business_id = v_business_id AND bm.user_id = auth.uid())
      OR EXISTS (SELECT 1 FROM public.businesses b
                  WHERE b.id = v_business_id AND b.owner_id = auth.uid())
    ) THEN
      RAISE EXCEPTION 'ACCES_REFUSE: vous n''êtes pas membre de cet établissement'
        USING ERRCODE = 'insufficient_privilege';
    END IF;

    IF NOT (
      EXISTS (SELECT 1 FROM public.business_members bm
               WHERE bm.business_id = v_business_id
                 AND bm.user_id = NULLIF(order_data->>'cashier_id', '')::UUID)
      OR EXISTS (SELECT 1 FROM public.businesses b
                  WHERE b.id = v_business_id
                    AND b.owner_id = NULLIF(order_data->>'cashier_id', '')::UUID)
    ) THEN
      RAISE EXCEPTION 'ACCES_REFUSE: caissier inconnu dans cet établissement'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  v_pay_method   := order_data->'payment'->>'method';
  v_pay_amount   := (order_data->'payment'->>'amount')::NUMERIC;
  v_hotel_res_id := NULLIF(order_data->>'hotel_reservation_id', '')::UUID;

  -- C1 — borne de sécurité sur la remise (pas de recalcul complet ici, mais
  -- on refuse une remise négative ou supérieure au sous-total).
  v_sub_in  := (order_data->>'subtotal')::NUMERIC;
  v_disc_in := COALESCE((order_data->>'discount_amount')::NUMERIC, 0);
  IF v_disc_in < 0 OR v_disc_in > COALESCE(v_sub_in, 0) + 0.01 THEN
    RAISE EXCEPTION 'REMISE_INVALIDE: remise % pour un sous-total %', v_disc_in, v_sub_in
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_client_order_id IS NOT NULL THEN
    SELECT id INTO v_order_id
    FROM orders
    WHERE business_id = v_business_id AND client_order_id = v_client_order_id;
    IF FOUND THEN
      SELECT to_jsonb(o.*) INTO v_order FROM orders o WHERE o.id = v_order_id;
      RETURN v_order;
    END IF;
  END IF;

  -- ── Revendeur et variantes proposées (migration 190) ───────────────────────
  -- Placé APRÈS le contrôle d'idempotence : une vente hors ligne déjà reçue
  -- (réponse perdue) est renvoyée telle quelle au rejeu, même si les règles
  -- du revendeur ont changé entre-temps.
  IF v_reseller_id IS NOT NULL THEN
    -- Le revendeur doit appartenir à l'établissement de la commande.
    SELECT r.name INTO v_reseller_name
    FROM public.resellers r
    WHERE r.id = v_reseller_id AND r.business_id = v_business_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'REVENDEUR_INVALIDE: %', v_reseller_id
        USING ERRCODE = 'check_violation';
    END IF;

    -- Ligne payante sur une variante non proposée (règle générale + exceptions
    -- produit, cf. reseller_variant_allowed). Lignes offertes (prix 0) exclues.
    SELECT p.name || ' - ' || (v->>'name')
      INTO v_vname
    FROM jsonb_array_elements(COALESCE(order_data->'items', '[]'::JSONB)) AS it
    JOIN public.products p
      ON p.id = NULLIF(it->>'product_id', '')::UUID
    CROSS JOIN LATERAL jsonb_array_elements(
      CASE WHEN jsonb_typeof(p.variants) = 'array' THEN p.variants ELSE '[]'::JSONB END
    ) AS v
    WHERE NULLIF(it->>'variant_id', '') IS NOT NULL
      AND v->>'id' = it->>'variant_id'
      AND COALESCE((it->>'price')::NUMERIC, 0) > 0
      AND NOT public.reseller_variant_allowed(v_reseller_id, p.id, v->>'name')
    LIMIT 1;

    -- Ligne payante SANS variante sur un produit à variantes dont aucune
    -- n'est proposée (même règle que productSellableTo côté client).
    IF v_vname IS NULL THEN
      SELECT p.name
        INTO v_vname
      FROM jsonb_array_elements(COALESCE(order_data->'items', '[]'::JSONB)) AS it
      JOIN public.products p
        ON p.id = NULLIF(it->>'product_id', '')::UUID
      WHERE NULLIF(it->>'variant_id', '') IS NULL
        AND COALESCE((it->>'price')::NUMERIC, 0) > 0
        AND jsonb_typeof(p.variants) = 'array'
        AND jsonb_array_length(p.variants) > 0
        AND NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(p.variants) v
          WHERE public.reseller_variant_allowed(v_reseller_id, p.id, v->>'name')
        )
      LIMIT 1;
    END IF;

    IF v_vname IS NOT NULL THEN
      RAISE EXCEPTION 'VARIANTE_NON_PROPOSEE: % (revendeur %)', v_vname, v_reseller_name
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF v_pay_method = 'partial' THEN
    v_status := 'pending';
  ELSE
    v_status := 'paid';
  END IF;

  INSERT INTO orders (
    business_id, cashier_id, status,
    subtotal, tax_amount, discount_amount, total,
    coupon_id, coupon_code, coupon_notes, notes,
    coupon_ids, coupon_codes,
    customer_name, customer_phone,
    hotel_reservation_id,
    reseller_id, reseller_client_id, order_type,
    order_channel, delivery_address,
    client_order_id
  )
  VALUES (
    v_business_id,
    (order_data->>'cashier_id')::UUID,
    v_status,
    (order_data->>'subtotal')::NUMERIC,
    (order_data->>'tax_amount')::NUMERIC,
    (order_data->>'discount_amount')::NUMERIC,
    (order_data->>'total')::NUMERIC,
    NULLIF(order_data->>'coupon_id', '')::UUID,
    order_data->>'coupon_code',
    order_data->>'coupon_notes',
    order_data->>'notes',
    COALESCE(order_data->'coupon_ids', '[]'::JSONB),
    COALESCE(order_data->'coupon_codes', '[]'::JSONB),
    order_data->>'customer_name',
    order_data->>'customer_phone',
    v_hotel_res_id,
    NULLIF(order_data->>'reseller_id', '')::UUID,
    NULLIF(order_data->>'reseller_client_id', '')::UUID,
    CASE
      WHEN NULLIF(order_data->>'reseller_id', '') IS NOT NULL THEN 'wholesale'
      ELSE COALESCE(order_data->>'order_type', 'retail')
    END,
    COALESCE(NULLIF(order_data->>'order_channel', ''), 'salle'),
    NULLIF(order_data->>'delivery_address', ''),
    v_client_order_id
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(order_data->'items')
  LOOP
    v_need := (v_item->>'quantity')::NUMERIC
            * COALESCE(NULLIF(v_item->>'stock_consumption', '')::NUMERIC, 1);

    SELECT stock, track_stock, name
      INTO v_stock, v_track, v_pname
    FROM products
    WHERE id = (v_item->>'product_id')::UUID
    FOR UPDATE;

    IF COALESCE(v_track, FALSE) AND COALESCE(v_stock, 0) < v_need THEN
      RAISE EXCEPTION 'STOCK_INSUFFISANT: % (reste %, demandé %)',
        COALESCE(v_pname, v_item->>'name'), COALESCE(v_stock, 0), v_need
        USING ERRCODE = 'check_violation';
    END IF;

    INSERT INTO order_items (
      order_id, product_id, variant_id, name,
      price, quantity, discount_amount, total, notes, stock_qty
    )
    VALUES (
      v_order_id,
      (v_item->>'product_id')::UUID,
      NULLIF(v_item->>'variant_id', '')::UUID,
      v_item->>'name',
      (v_item->>'price')::NUMERIC,
      (v_item->>'quantity')::INTEGER,
      COALESCE((v_item->>'discount_amount')::NUMERIC, 0),
      (v_item->>'total')::NUMERIC,
      v_item->>'notes',
      v_need
    );

    PERFORM decrement_stock((v_item->>'product_id')::UUID, v_need, v_order_id);
  END LOOP;

  IF jsonb_array_length(COALESCE(order_data->'payments', '[]'::JSONB)) > 0 THEN
    FOR v_payment IN SELECT * FROM jsonb_array_elements(order_data->'payments')
    LOOP
      IF (v_payment->>'amount')::NUMERIC > 0 THEN
        INSERT INTO payments (order_id, method, amount)
        VALUES (v_order_id, v_payment->>'method', (v_payment->>'amount')::NUMERIC);
      END IF;

      IF v_payment->>'method' = 'room_charge' AND v_hotel_res_id IS NOT NULL THEN
        INSERT INTO hotel_services (business_id, reservation_id, order_id, label, amount, service_date)
        VALUES (
          v_business_id, v_hotel_res_id, v_order_id,
          'Restaurant/Bar Order #' || v_order_id,
          (v_payment->>'amount')::NUMERIC, NOW()
        );
      END IF;
    END LOOP;
  ELSE
    IF v_pay_amount > 0 THEN
      INSERT INTO payments (order_id, method, amount, reference)
      VALUES (v_order_id, v_pay_method, v_pay_amount, order_data->'payment'->>'reference');
    END IF;

    IF v_pay_method = 'room_charge' AND v_hotel_res_id IS NOT NULL THEN
      INSERT INTO hotel_services (business_id, reservation_id, order_id, label, amount, service_date)
      VALUES (
        v_business_id, v_hotel_res_id, v_order_id,
        'Restaurant/Bar Order #' || v_order_id,
        v_pay_amount, NOW()
      );
    END IF;
  END IF;

  -- C1 — validation + verrou de chaque coupon appliqué, puis incrément.
  SELECT COALESCE(SUM((value->>'quantity')::NUMERIC), 0)
    INTO v_item_count
  FROM jsonb_array_elements(COALESCE(order_data->'items', '[]'::JSONB));

  FOR v_cid IN
    SELECT (value #>> '{}')::UUID
    FROM jsonb_array_elements(COALESCE(order_data->'coupon_ids', '[]'::JSONB))
  LOOP
    SELECT * INTO v_c FROM coupons WHERE id = v_cid FOR UPDATE;

    IF NOT FOUND OR v_c.business_id IS DISTINCT FROM v_business_id THEN
      RAISE EXCEPTION 'COUPON_INVALIDE: %', v_cid USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_c.is_active THEN
      RAISE EXCEPTION 'COUPON_INACTIF: %', v_c.code USING ERRCODE = 'check_violation';
    END IF;
    -- NB : l'expiration n'est PAS bloquante ici — une commande créée hors ligne
    -- puis rejouée après l'échéance ne doit pas échouer. L'expiration est
    -- contrôlée au point de vente (validate_coupon + filtres client).
    IF v_c.max_uses IS NOT NULL AND v_c.uses_count >= v_c.max_uses THEN
      RAISE EXCEPTION 'COUPON_EPUISE: %', v_c.code USING ERRCODE = 'check_violation';
    END IF;
    IF v_c.min_order_amount IS NOT NULL AND COALESCE(v_sub_in, 0) < v_c.min_order_amount THEN
      RAISE EXCEPTION 'COUPON_MIN_COMMANDE: % (min %)', v_c.code, v_c.min_order_amount
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_c.min_quantity IS NOT NULL AND v_item_count < v_c.min_quantity THEN
      RAISE EXCEPTION 'COUPON_MIN_QUANTITE: % (min % articles)', v_c.code, v_c.min_quantity
        USING ERRCODE = 'check_violation';
    END IF;

    UPDATE coupons SET uses_count = uses_count + 1 WHERE id = v_cid;
  END LOOP;

  -- H2 — rachat de points fidélité DANS la transaction.
  IF COALESCE((order_data->'loyalty_redeem'->>'points')::INTEGER, 0) > 0 THEN
    v_lty_name   := btrim(order_data->'loyalty_redeem'->>'client_name');
    v_lty_points := (order_data->'loyalty_redeem'->>'points')::INTEGER;

    IF v_lty_name IS NULL OR v_lty_name = '' THEN
      RAISE EXCEPTION 'FIDELITE_CLIENT_MANQUANT' USING ERRCODE = 'check_violation';
    END IF;

    SELECT is_active, point_value, min_redeem
      INTO v_lty_active, v_lty_pvalue, v_lty_min
    FROM loyalty_config
    WHERE business_id = v_business_id;

    IF NOT COALESCE(v_lty_active, FALSE) THEN
      RAISE EXCEPTION 'FIDELITE_INACTIVE' USING ERRCODE = 'check_violation';
    END IF;

    SELECT COALESCE(SUM(
             CASE
               WHEN type = 'earn' AND (expires_at IS NULL OR expires_at >= CURRENT_DATE) THEN points
               WHEN type <> 'earn' THEN points
               ELSE 0
             END), 0)
      INTO v_lty_balance
    FROM loyalty_transactions
    WHERE business_id = v_business_id
      AND lower(btrim(client_name)) = lower(v_lty_name);

    IF v_lty_balance < v_lty_points THEN
      RAISE EXCEPTION 'FIDELITE_SOLDE_INSUFFISANT: solde % pts, requis % pts',
        v_lty_balance, v_lty_points USING ERRCODE = 'check_violation';
    END IF;

    IF v_lty_points < COALESCE(v_lty_min, 1) THEN
      RAISE EXCEPTION 'FIDELITE_MIN_NON_ATTEINT: % pts requis', COALESCE(v_lty_min, 1)
        USING ERRCODE = 'check_violation';
    END IF;

    IF (order_data->'loyalty_redeem'->>'cash_value') IS NOT NULL
       AND ABS(v_lty_points * COALESCE(v_lty_pvalue, 0)
               - (order_data->'loyalty_redeem'->>'cash_value')::NUMERIC) > 0.5
    THEN
      RAISE EXCEPTION 'FIDELITE_VALEUR_INCOHERENTE' USING ERRCODE = 'check_violation';
    END IF;

    INSERT INTO loyalty_transactions (
      business_id, client_name, client_phone, type, points, order_id, note
    )
    VALUES (
      v_business_id,
      v_lty_name,
      NULLIF(btrim(order_data->'loyalty_redeem'->>'client_phone'), ''),
      'redeem',
      -v_lty_points,
      v_order_id,
      'Remise ' || round(v_lty_points * COALESCE(v_lty_pvalue, 0))::TEXT || ' CFA'
    );
  END IF;

  SELECT to_jsonb(o.*) INTO v_order FROM orders o WHERE o.id = v_order_id;
  RETURN v_order;
END;
$$;

REVOKE ALL ON FUNCTION public.create_order(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_order(jsonb) TO authenticated, service_role;

-- ── 5. Synchronisation avec le catalogue ─────────────────────────────────────

CREATE OR REPLACE FUNCTION public.sync_reseller_variant_rules()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_biz      UUID := OLD.business_id;
  v_pid      TEXT := OLD.id::TEXT;
  v_old      JSONB := CASE WHEN jsonb_typeof(OLD.variants) = 'array' THEN OLD.variants ELSE '[]'::JSONB END;
  v_new      JSONB := '[]'::JSONB;
  v_gone     TEXT[];
  r          RECORD;
  nv         JSONB;
  v_prod     JSONB;
  v_out      JSONB;
  v_nk       TEXT;
  v_ok       TEXT;
  v_state    BOOLEAN;
  v_dis      TEXT[];
BEGIN
  IF TG_OP = 'UPDATE' THEN
    v_new := CASE WHEN jsonb_typeof(NEW.variants) = 'array' THEN NEW.variants ELSE '[]'::JSONB END;
    -- Rien à faire si ni les ids ni les noms ne changent (ex. stock de variante).
    IF (SELECT COALESCE(array_agg(sig ORDER BY sig), '{}')
          FROM (SELECT (x->>'id') || ':' || reseller_variant_key(x->>'name') AS sig
                FROM jsonb_array_elements(v_old) x) a)
       = (SELECT COALESCE(array_agg(sig ORDER BY sig), '{}')
          FROM (SELECT (x->>'id') || ':' || reseller_variant_key(x->>'name') AS sig
                FROM jsonb_array_elements(v_new) x) b)
    THEN
      RETURN NULL;
    END IF;
  END IF;

  -- Noms disparus de CE produit et absents de tous les autres produits.
  SELECT COALESCE(array_agg(DISTINCT k), '{}') INTO v_gone
  FROM (
    SELECT reseller_variant_key(x->>'name') AS k FROM jsonb_array_elements(v_old) x
    EXCEPT
    SELECT reseller_variant_key(x->>'name') FROM jsonb_array_elements(v_new) x
  ) d
  WHERE NOT EXISTS (
    SELECT 1
    FROM products p
    CROSS JOIN LATERAL jsonb_array_elements(
      CASE WHEN jsonb_typeof(p.variants) = 'array' THEN p.variants ELSE '[]'::JSONB END
    ) y
    WHERE p.business_id = v_biz
      AND p.id <> OLD.id
      AND reseller_variant_key(y->>'name') = d.k
  );

  FOR r IN
    SELECT id, disabled_variants, variant_overrides
    FROM resellers
    WHERE business_id = v_biz
      AND (cardinality(disabled_variants) > 0 OR variant_overrides <> '{}'::JSONB)
    FOR UPDATE
  LOOP
    v_dis  := COALESCE(r.disabled_variants, '{}');
    v_prod := COALESCE(r.variant_overrides -> v_pid, '{}'::JSONB);
    v_out  := '{}'::JSONB;

    -- Reconstruit les exceptions du produit à partir de ses variantes actuelles.
    FOR nv IN SELECT * FROM jsonb_array_elements(v_new)
    LOOP
      v_nk := reseller_variant_key(nv->>'name');
      SELECT reseller_variant_key(x->>'name') INTO v_ok
      FROM jsonb_array_elements(v_old) x
      WHERE x->>'id' = nv->>'id'
      LIMIT 1;

      IF v_ok IS NOT NULL THEN
        -- Variante existante (renommée ou non) : état effectif d'avant.
        v_state := CASE jsonb_typeof(v_prod -> v_ok)
                     WHEN 'boolean' THEN (v_prod ->> v_ok)::BOOLEAN
                     ELSE NOT (v_ok = ANY (v_dis))
                   END;
      ELSIF jsonb_typeof(v_prod -> v_nk) = 'boolean' THEN
        v_state := (v_prod ->> v_nk)::BOOLEAN;
      ELSE
        CONTINUE; -- nouvelle variante sans exception : règle générale
      END IF;

      IF v_state IS DISTINCT FROM NOT (v_nk = ANY (v_dis)) THEN
        v_out := v_out || jsonb_build_object(v_nk, v_state);
      END IF;
    END LOOP;

    UPDATE resellers
    SET variant_overrides = CASE
          WHEN v_out = '{}'::JSONB THEN variant_overrides - v_pid
          ELSE variant_overrides || jsonb_build_object(v_pid, v_out)
        END,
        disabled_variants = ARRAY(
          SELECT k FROM unnest(v_dis) k WHERE NOT (k = ANY (v_gone))
        )
    WHERE id = r.id;
  END LOOP;

  RETURN NULL;
END;
$$;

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
