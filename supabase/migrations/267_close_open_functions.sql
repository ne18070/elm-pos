-- ============================================================================
-- Migration 267 : fonctions ouvertes à tous, réservées à qui doit s'en servir
--
-- EXECUTE est donné à PUBLIC par défaut, et ces fonctions SECURITY DEFINER passent outre
-- les règles d'accès des tables. Sans contrôle de l'appelant, la clé publique du site et
-- l'identifiant d'une boutique (public) suffisaient pour :
--   - lire ses conversations WhatsApp (noms, numéros) et sa balance comptable ;
--   - changer ses stocks (« pas d'utilisateur » y voulait dire « le serveur »), ouvrir sa
--     caisse, modifier une commande en attente, fausser un coupon ou un paiement.
--
-- 1. Fonctions des écrans : l'équipe de la boutique (_assert_order_access : ni livreur ni
--    autre boutique) ; propriétaire pour seed_demo_data ; ELM pour get_db_health.
-- 2. Stock : le contrôle du rôle existait, il manquait le refus des visiteurs.
-- 3. Fonctions internes ou sans écran : le serveur seulement. Celles appelées par create_order,
--    cancel_order… continuent de marcher, ces fonctions s'exécutant comme leur propriétaire.
--
-- Définitions reprises de la production, seul le contrôle d'accès change. Rejouable.
-- ============================================================================

-- 1. Fonctions des écrans ----------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_whatsapp_conversations(p_business_id uuid, p_search text DEFAULT NULL::text, p_unread_only boolean DEFAULT false, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS TABLE(from_phone text, from_name text, last_message text, last_at timestamp with time zone, unread bigint)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT public._assert_order_access(p_business_id);

  WITH norm AS (
    -- Normalise le numéro : ajoute '+' si absent pour fusionner les doublons
    SELECT
      CASE WHEN from_phone LIKE '+%' THEN from_phone ELSE '+' || from_phone END AS nphone,
      from_name,
      body,
      created_at,
      direction,
      status,
      order_id
    FROM whatsapp_messages
    WHERE business_id = p_business_id
  ),
  latest_msg AS (
    -- Dernier message par contact (normalisé)
    SELECT DISTINCT ON (nphone)
      nphone,
      body        AS last_message,
      created_at  AS last_at
    FROM norm
    ORDER BY nphone, created_at DESC
  ),
  latest_name AS (
    -- Dernier nom connu par contact
    SELECT DISTINCT ON (nphone)
      nphone,
      from_name
    FROM norm
    WHERE from_name IS NOT NULL AND from_name <> ''
    ORDER BY nphone, created_at DESC
  ),
  unread AS (
    -- Comptage des messages non lus par contact
    SELECT nphone, COUNT(*) AS cnt
    FROM norm
    WHERE direction = 'inbound' AND status = 'received'
    GROUP BY nphone
  ),
  body_match AS (
    -- Contacts ayant au moins un message dont le contenu correspond à la recherche
    SELECT DISTINCT nphone
    FROM norm
    WHERE p_search IS NOT NULL AND p_search <> ''
      AND body ILIKE '%' || p_search || '%'
  ),
  order_match AS (
    -- Contacts ayant une commande dont l'UUID commence par la recherche
    -- ex: 'A20813F6' → order_id ILIKE 'a20813f6%'
    SELECT DISTINCT nphone
    FROM norm
    WHERE order_id IS NOT NULL
      AND p_search IS NOT NULL AND p_search <> ''
      AND order_id::TEXT ILIKE p_search || '%'
  )
  SELECT
    lm.nphone        AS from_phone,
    ln.from_name,
    lm.last_message,
    lm.last_at,
    COALESCE(u.cnt, 0) AS unread
  FROM latest_msg lm
  LEFT JOIN latest_name ln USING (nphone)
  LEFT JOIN unread u       USING (nphone)
  WHERE
    (
      p_search IS NULL OR p_search = '' OR
      lm.nphone        ILIKE '%' || p_search || '%' OR
      ln.from_name     ILIKE '%' || p_search || '%' OR
      lm.nphone IN (SELECT nphone FROM body_match)  OR
      lm.nphone IN (SELECT nphone FROM order_match)
    )
    AND (NOT p_unread_only OR COALESCE(u.cnt, 0) > 0)
  ORDER BY lm.last_at DESC
  -- +1 pour détecter s'il y a une page suivante
  LIMIT  p_limit + 1
  OFFSET p_offset;
$function$;

CREATE OR REPLACE FUNCTION public.get_trial_balance(p_business_id uuid, p_date_from date DEFAULT NULL::date, p_date_to date DEFAULT NULL::date)
 RETURNS TABLE(account_code text, account_name text, class_num smallint, nature text, balance_type text, total_debit numeric, total_credit numeric, balance numeric)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT public._assert_order_access(p_business_id);

  WITH acc AS (
    -- une seule définition par code : le compte propre au commerce l'emporte
    SELECT DISTINCT ON (a.code)
      a.code, a.name, a.class, a.nature, a.balance_type
    FROM accounts a
    WHERE a.business_id = p_business_id OR a.business_id IS NULL
    ORDER BY a.code, (a.business_id IS NOT NULL) DESC
  ),
  mv AS (
    SELECT
      jl.account_code,
      SUM(jl.debit)        AS total_debit,
      SUM(jl.credit)       AS total_credit,
      MIN(jl.account_name) AS fallback_name
    FROM journal_lines jl
    JOIN journal_entries je ON je.id = jl.entry_id
    WHERE je.business_id = p_business_id
      AND (p_date_from IS NULL OR je.entry_date >= p_date_from)
      AND (p_date_to   IS NULL OR je.entry_date <= p_date_to)
    GROUP BY jl.account_code
  )
  SELECT
    mv.account_code::TEXT,
    COALESCE(acc.name, mv.fallback_name)                          AS account_name,
    COALESCE(acc.class, LEFT(mv.account_code, 1)::SMALLINT)       AS class_num,
    COALESCE(acc.nature,
      CASE LEFT(mv.account_code, 1)
        WHEN '1' THEN 'passif'  WHEN '2' THEN 'actif'
        WHEN '3' THEN 'actif'   WHEN '4' THEN 'passif'
        WHEN '5' THEN 'actif'   WHEN '6' THEN 'charge'
        WHEN '7' THEN 'produit' ELSE 'actif'
      END)                                                        AS nature,
    COALESCE(acc.balance_type,
      CASE LEFT(mv.account_code, 1)
        WHEN '1' THEN 'credit'  WHEN '4' THEN 'credit'
        WHEN '7' THEN 'credit'  ELSE 'debit'
      END)                                                        AS balance_type,
    mv.total_debit,
    mv.total_credit,
    mv.total_debit - mv.total_credit                              AS balance
  FROM mv
  LEFT JOIN acc ON acc.code = mv.account_code
  ORDER BY mv.account_code;
$function$;

CREATE OR REPLACE FUNCTION public.get_service_order_counts(p_business_id uuid, p_date text DEFAULT NULL::text, p_search text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_result JSON;
BEGIN
  PERFORM public._assert_order_access(p_business_id);

  SELECT json_object_agg(status, cnt)
  INTO v_result
  FROM (
    SELECT
      status,
      COUNT(*)::INT AS cnt
    FROM service_orders
    WHERE business_id = p_business_id
      AND (
        p_date IS NULL OR p_date = '' OR (
          created_at >= (p_date || 'T00:00:00Z')::TIMESTAMPTZ AND
          created_at <= (p_date || 'T23:59:59Z')::TIMESTAMPTZ
        )
      )
      AND (
        p_search IS NULL OR p_search = '' OR (
          subject_ref  ILIKE '%' || p_search || '%' OR
          subject_info ILIKE '%' || p_search || '%' OR
          client_name  ILIKE '%' || p_search || '%' OR
          client_phone ILIKE '%' || p_search || '%'
        )
      )
    GROUP BY status
  ) sub;

  -- Retourne toujours un objet JSON valide, même si aucun OT
  RETURN COALESCE(v_result, '{}'::JSON);
END;
$function$;

CREATE OR REPLACE FUNCTION public.open_cash_session(p_business_id uuid, p_opening_amount numeric DEFAULT 0)
 RETURNS cash_sessions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_session public.cash_sessions;
BEGIN
  PERFORM public._assert_order_access(p_business_id);

  IF EXISTS (
    SELECT 1 FROM public.cash_sessions
    WHERE business_id = p_business_id AND status = 'open'
  ) THEN
    RAISE EXCEPTION 'Une session de caisse est déjà ouverte.';
  END IF;

  INSERT INTO public.cash_sessions (business_id, opened_by, opening_amount)
  VALUES (p_business_id, auth.uid(), p_opening_amount)
  RETURNING * INTO v_session;

  RETURN v_session;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_pending_order(p_order_id uuid, p_items jsonb, p_tax_rate numeric DEFAULT 0, p_tax_inclusive boolean DEFAULT false, p_customer_name text DEFAULT NULL::text, p_customer_phone text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_discount_amount numeric DEFAULT NULL::numeric, p_remove_coupon boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_order    orders%ROWTYPE;
  v_item     order_items%ROWTYPE;
  v_row      jsonb;
  v_old      jsonb;
  v_paid     numeric;
  v_qty      numeric;
  v_price    numeric;
  v_pid      uuid;
  v_vid      text;
  v_cons     numeric;
  v_need     numeric;
  v_stock    numeric;
  v_track    boolean;
  v_subtotal numeric := 0;
  v_taxable  numeric;
  v_tax      numeric;
  v_total    numeric;
  v_discount numeric;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  -- « business_id <> get_user_business_id() » laissait passer un appelant sans établissement (NULL)
  PERFORM public._assert_order_access(v_order.business_id);
  IF v_order.status <> 'pending' THEN
    RAISE EXCEPTION 'Seules les commandes en attente sont modifiables (statut : %)', v_order.status;
  END IF;

  SELECT COALESCE(SUM(amount), 0) INTO v_paid FROM payments WHERE order_id = p_order_id;
  IF v_paid > 0 THEN
    RAISE EXCEPTION 'Commande déjà partiellement encaissée — modification impossible';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Au moins un article est requis';
  END IF;

  PERFORM set_config('app.stock_reason', 'modif_commande', true);
  PERFORM set_config('app.stock_source_id', p_order_id::text, true);

  -- Consommation par unité des lignes d'origine, avant suppression.
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'product_id', product_id,
           'variant_id', variant_id,
           'price',      price,
           'cons',       COALESCE(stock_qty, quantity)::numeric / NULLIF(quantity, 0)
         )), '[]'::jsonb)
    INTO v_old
  FROM order_items WHERE order_id = p_order_id;

  FOR v_item IN SELECT * FROM order_items WHERE order_id = p_order_id LOOP
    UPDATE products
    SET stock = COALESCE(stock, 0) + COALESCE(v_item.stock_qty, v_item.quantity), updated_at = NOW()
    WHERE id = v_item.product_id AND track_stock = true;
  END LOOP;

  DELETE FROM order_items WHERE order_id = p_order_id;

  FOR v_row IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    v_qty   := COALESCE((v_row->>'quantity')::numeric, 0);
    v_price := COALESCE((v_row->>'price')::numeric, 0);
    v_pid   := (v_row->>'product_id')::uuid;
    v_vid   := NULLIF(v_row->>'variant_id', '');
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Quantité invalide pour « % »', COALESCE(v_row->>'name', '?');
    END IF;
    IF v_qty <> trunc(v_qty) THEN
      RAISE EXCEPTION 'Quantité entière requise pour « % » (reçu %)', COALESCE(v_row->>'name', '?'), v_qty;
    END IF;

    SELECT (o->>'cons')::numeric INTO v_cons
    FROM jsonb_array_elements(v_old) o
    WHERE o->>'product_id' = v_pid::text
      AND (o->>'variant_id') IS NOT DISTINCT FROM v_vid
    ORDER BY ((o->>'price')::numeric = v_price) DESC
    LIMIT 1;
    v_cons := COALESCE(NULLIF(v_cons, 0), _variant_stock_consumption(v_pid, v_vid));
    v_need := v_qty * v_cons;

    SELECT stock, track_stock INTO v_stock, v_track
    FROM products WHERE id = v_pid FOR UPDATE;

    IF COALESCE(v_track, false) AND COALESCE(v_stock, 0) < v_need THEN
      RAISE EXCEPTION 'Stock insuffisant pour « % » : % en stock, % demandé(s)',
        COALESCE(v_row->>'name', '?'), COALESCE(v_stock, 0), v_need;
    END IF;

    INSERT INTO order_items
      (order_id, product_id, variant_id, name, price, quantity, discount_amount, total, notes, stock_qty)
    VALUES (
      p_order_id,
      v_pid,
      v_vid,
      COALESCE(v_row->>'name', ''),
      v_price,
      v_qty,
      0,
      v_price * v_qty,
      v_row->>'notes',
      v_need
    );

    UPDATE products
    SET stock = COALESCE(stock, 0) - v_need, updated_at = NOW()
    WHERE id = v_pid AND track_stock = true;

    v_subtotal := v_subtotal + v_price * v_qty;
  END LOOP;

  v_discount := COALESCE(p_discount_amount, v_order.discount_amount, 0);
  IF v_discount < 0 THEN
    RAISE EXCEPTION 'La remise ne peut pas être négative';
  END IF;
  IF v_discount > v_subtotal THEN
    RAISE EXCEPTION 'La remise (%) dépasse le sous-total (%)', v_discount, v_subtotal;
  END IF;

  IF p_remove_coupon THEN
    PERFORM _release_order_coupons(v_order.coupon_id, v_order.coupon_ids);
  END IF;

  v_taxable := v_subtotal - v_discount;
  IF p_tax_inclusive THEN
    v_total := v_taxable;
    v_tax   := CASE WHEN p_tax_rate > 0 THEN round(v_taxable * p_tax_rate / (100 + p_tax_rate), 2) ELSE 0 END;
  ELSE
    v_tax   := round(v_taxable * p_tax_rate / 100, 2);
    v_total := v_taxable + v_tax;
  END IF;

  UPDATE orders SET
    subtotal        = v_subtotal,
    tax_amount      = v_tax,
    discount_amount = v_discount,
    coupon_id       = CASE WHEN p_remove_coupon THEN NULL ELSE coupon_id END,
    coupon_code     = CASE WHEN p_remove_coupon THEN NULL ELSE coupon_code END,
    coupon_notes    = CASE WHEN p_remove_coupon THEN NULL ELSE coupon_notes END,
    coupon_ids      = CASE WHEN p_remove_coupon THEN '[]'::jsonb ELSE coupon_ids END,
    coupon_codes    = CASE WHEN p_remove_coupon THEN '[]'::jsonb ELSE coupon_codes END,
    total           = v_total + COALESCE(v_order.delivery_fee, 0),
    customer_name   = COALESCE(p_customer_name, customer_name),
    customer_phone  = COALESCE(p_customer_phone, customer_phone),
    notes           = COALESCE(p_notes, notes),
    updated_at      = NOW()
  WHERE id = p_order_id;

  RETURN (SELECT to_jsonb(o.*) FROM orders o WHERE o.id = p_order_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.seed_demo_data(p_biz_id uuid, p_sector text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_cat_id   UUID;
  v_cat2_id  UUID;
  v_floor_id UUID;
  v_already  INT;
BEGIN
  -- Le propriétaire, à la création de son établissement (ou le serveur)
  IF auth.role() IS DISTINCT FROM 'service_role'
     AND COALESCE(public._member_role(p_biz_id), '') <> 'owner' THEN
    RAISE EXCEPTION 'Réservé au propriétaire de l''établissement'
      USING ERRCODE = 'insufficient_privilege', HINT = 'not_owner';
  END IF;

  -- Guard : si le business a déjà des données, on sort sans rien faire.
  -- Empêche les doublons sur retry d'onboarding.
  SELECT COUNT(*) INTO v_already
  FROM public.categories
  WHERE business_id = p_biz_id;

  IF v_already > 0 THEN RETURN; END IF;

  -- ── BOUTIQUE / RETAIL / AUTRE ──────────────────────────────────
  IF p_sector IN ('boutique', 'retail', 'autre') THEN

    -- categories : UNIQUE(business_id, name) → ON CONFLICT fiable
    INSERT INTO public.categories (business_id, name, color)
    VALUES (p_biz_id, 'Alimentation', '#3b82f6')
    ON CONFLICT (business_id, name) DO NOTHING
    RETURNING id INTO v_cat_id;

    INSERT INTO public.categories (business_id, name, color)
    VALUES (p_biz_id, 'Boissons', '#f59e0b')
    ON CONFLICT (business_id, name) DO NOTHING;

    INSERT INTO public.categories (business_id, name, color)
    VALUES (p_biz_id, 'Divers', '#6b7280')
    ON CONFLICT (business_id, name) DO NOTHING;

    UPDATE public.businesses SET tax_rate = 18 WHERE id = p_biz_id;

    IF v_cat_id IS NOT NULL THEN
      -- Colonne réelle : "stock" (NUMERIC 10,3), pas "stock_quantity"
      -- track_stock = TRUE pour que le stock soit actif et visible
      INSERT INTO public.products (business_id, category_id, name, price, stock, track_stock)
      VALUES
        (p_biz_id, v_cat_id, 'Riz 5kg',  2500, 50, TRUE),
        (p_biz_id, v_cat_id, 'Huile 1L', 1200, 30, TRUE);
    END IF;

  -- ── RESTAURANT ────────────────────────────────────────────────
  ELSIF p_sector = 'restaurant' THEN

    INSERT INTO public.categories (business_id, name, color)
    VALUES (p_biz_id, 'Boissons', '#ef4444')
    ON CONFLICT (business_id, name) DO NOTHING
    RETURNING id INTO v_cat_id;

    INSERT INTO public.categories (business_id, name, color)
    VALUES (p_biz_id, 'Plats', '#f59e0b')
    ON CONFLICT (business_id, name) DO NOTHING
    RETURNING id INTO v_cat2_id;

    IF v_cat_id IS NOT NULL THEN
      INSERT INTO public.products (business_id, category_id, name, price)
      VALUES
        (p_biz_id, v_cat_id,  'Eau minérale',  300),
        (p_biz_id, v_cat2_id, 'Thiéboudienne', 2500);
    END IF;

    -- restaurant_floors n'a pas de UNIQUE → guard par SELECT
    SELECT id INTO v_floor_id
    FROM public.restaurant_floors
    WHERE business_id = p_biz_id LIMIT 1;

    IF v_floor_id IS NULL THEN
      INSERT INTO public.restaurant_floors (business_id, name)
      VALUES (p_biz_id, 'Salle principale')
      RETURNING id INTO v_floor_id;
    END IF;

    FOR i IN 1..6 LOOP
      INSERT INTO public.restaurant_tables (business_id, floor_id, name, capacity)
      VALUES (p_biz_id, v_floor_id, 'Table ' || i, 4);
    END LOOP;

  -- ── HÔTEL ─────────────────────────────────────────────────────
  ELSIF p_sector = 'hotel' THEN

    -- hotel_rooms n'a pas de UNIQUE sur (business_id, number) → guard par SELECT
    SELECT COUNT(*) INTO v_already FROM public.hotel_rooms WHERE business_id = p_biz_id;
    IF v_already = 0 THEN
      FOR i IN 1..8 LOOP
        INSERT INTO public.hotel_rooms (
          business_id, number, type, capacity, price_per_night, status
        )
        VALUES (
          p_biz_id,
          (100 + i)::TEXT,
          CASE WHEN i <= 4 THEN 'simple' ELSE 'double' END,
          CASE WHEN i <= 4 THEN 1        ELSE 2         END,
          CASE WHEN i <= 4 THEN 25000    ELSE 40000      END,
          'available'
        );
      END LOOP;
    END IF;

  -- ── LOCATION ──────────────────────────────────────────────────
  ELSIF p_sector = 'location' THEN

    -- rental_vehicles n'a pas de UNIQUE → guard par SELECT
    SELECT COUNT(*) INTO v_already FROM public.rental_vehicles WHERE business_id = p_biz_id;
    IF v_already = 0 THEN
      INSERT INTO public.rental_vehicles (business_id, name, brand, model, price_per_day, is_available)
      VALUES
        (p_biz_id, 'Toyota Corolla', 'Toyota',  'Corolla', 30000, TRUE),
        (p_biz_id, 'Renault Logan',  'Renault', 'Logan',   20000, TRUE),
        (p_biz_id, 'Hyundai Tucson', 'Hyundai', 'Tucson',  45000, TRUE);
    END IF;

  -- ── JURIDIQUE ─────────────────────────────────────────────────
  ELSIF p_sector = 'juridique' THEN

    -- dossiers n'a pas de UNIQUE sur reference → guard par SELECT
    SELECT COUNT(*) INTO v_already FROM public.dossiers WHERE business_id = p_biz_id;
    IF v_already = 0 THEN
      INSERT INTO public.dossiers (business_id, reference, client_name, type_affaire)
      VALUES (p_biz_id, 'DOS-DEMO-001', 'Client Démonstration', 'civil');
    END IF;

  END IF;

END;
$function$;

CREATE OR REPLACE FUNCTION public.create_snapshot(p_business_id uuid, p_label text DEFAULT NULL::text, p_type text DEFAULT 'manual'::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id             uuid;
  v_product_count  int;
  v_category_count int;
  v_coupon_count   int;
  v_data           jsonb;
BEGIN
  -- Owner/admin, whatever the type: only the server calls it without a signed-in user
  IF p_type = 'manual' OR auth.uid() IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.business_members
      WHERE user_id = auth.uid()
        AND business_id = p_business_id
        AND role IN ('owner', 'admin')
    ) THEN
      RAISE EXCEPTION 'Accès refusé';
    END IF;

    -- Rate limit: 20 manual snapshots per 60s per business
    IF NOT check_rate_limit('snapshot:' || p_business_id::text, 20, 60) THEN
      RAISE EXCEPTION 'Trop de snapshots — réessayez dans quelques secondes';
    END IF;
  END IF;

  -- Count items for the summary columns
  SELECT COUNT(*) INTO v_product_count
  FROM public.products WHERE business_id = p_business_id;

  SELECT COUNT(*) INTO v_category_count
  FROM public.categories WHERE business_id = p_business_id;

  SELECT COUNT(*) INTO v_coupon_count
  FROM public.coupons WHERE business_id = p_business_id;

  -- Build the full JSON snapshot
  SELECT jsonb_build_object(
    'products',
    COALESCE(
      (SELECT jsonb_agg(to_jsonb(p))
       FROM public.products p
       WHERE p.business_id = p_business_id),
      '[]'::jsonb
    ),
    'categories',
    COALESCE(
      (SELECT jsonb_agg(to_jsonb(c))
       FROM public.categories c
       WHERE c.business_id = p_business_id),
      '[]'::jsonb
    ),
    'coupons',
    COALESCE(
      (SELECT jsonb_agg(to_jsonb(cp))
       FROM public.coupons cp
       WHERE cp.business_id = p_business_id),
      '[]'::jsonb
    )
  ) INTO v_data;

  INSERT INTO public.snapshots
    (business_id, created_by, label, type, product_count, category_count, coupon_count, data)
  VALUES (
    p_business_id,
    CASE WHEN p_type = 'manual' THEN auth.uid() ELSE NULL END,
    COALESCE(p_label, 'Snapshot du ' || to_char(now(), 'DD/MM/YYYY à HH24:MI')),
    p_type,
    v_product_count,
    v_category_count,
    v_coupon_count,
    v_data
  )
  RETURNING id INTO v_id;

  -- Prune: keep the 50 most recent snapshots per business (excluding pre_restore)
  DELETE FROM public.snapshots
  WHERE business_id = p_business_id
    AND type != 'pre_restore'
    AND id NOT IN (
      SELECT id FROM public.snapshots
      WHERE business_id = p_business_id
        AND type != 'pre_restore'
      ORDER BY created_at DESC
      LIMIT 50
    );

  -- Log the action (only for manual snapshots)
  IF p_type = 'manual' THEN
    INSERT INTO public.activity_logs (business_id, user_id, action, metadata)
    VALUES (
      p_business_id,
      auth.uid(),
      'snapshot.created',
      jsonb_build_object(
        'snapshot_id',     v_id,
        'snapshot_label',  p_label,
        'product_count',   v_product_count,
        'category_count',  v_category_count,
        'coupon_count',    v_coupon_count
      )
    );
  END IF;

  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.toggle_user_block(p_business_id uuid, p_user_id uuid, p_blocked boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  -- Vérifier que l'appelant est owner du business
  IF NOT EXISTS (
    SELECT 1 FROM business_members
    WHERE business_id = p_business_id
      AND user_id     = auth.uid()
      AND role        = 'owner'
  ) THEN
    RAISE EXCEPTION 'Accès refusé';
  END IF;

  -- Impossible de bloquer un owner
  IF EXISTS (
    SELECT 1 FROM business_members
    WHERE business_id = p_business_id
      AND user_id     = p_user_id
      AND role        = 'owner'
  ) THEN
    RAISE EXCEPTION 'Impossible de bloquer un propriétaire';
  END IF;

  -- Le blocage vaut pour tout ELM : seulement pour un membre de cet établissement
  IF NOT EXISTS (
    SELECT 1 FROM business_members
    WHERE business_id = p_business_id
      AND user_id     = p_user_id
  ) THEN
    RAISE EXCEPTION 'Cette personne ne fait pas partie de votre équipe';
  END IF;

  UPDATE public.users SET is_blocked = p_blocked WHERE id = p_user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_db_health()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_connections INT;
  v_blocked     INT;
  v_db_size     BIGINT;
  v_cache_hit   NUMERIC;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    PERFORM public._assert_superadmin();
  END IF;

  SELECT COUNT(*) INTO v_connections
  FROM pg_stat_activity WHERE state = 'active' AND pid <> pg_backend_pid();

  SELECT COUNT(*) INTO v_blocked
  FROM pg_locks WHERE NOT granted;

  SELECT pg_database_size(current_database()) INTO v_db_size;

  SELECT ROUND(
    SUM(heap_blks_hit)::NUMERIC /
    NULLIF(SUM(heap_blks_hit) + SUM(heap_blks_read), 0) * 100, 1
  ) INTO v_cache_hit
  FROM pg_statio_user_tables;

  RETURN jsonb_build_object(
    'active_connections', v_connections,
    'blocked_locks',      v_blocked,
    'db_size_bytes',      v_db_size,
    'cache_hit_ratio',    COALESCE(v_cache_hit, 0)
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION
  public.get_whatsapp_conversations(uuid, text, boolean, integer, integer),
  public.get_trial_balance(uuid, date, date),
  public.get_service_order_counts(uuid, text, text),
  public.open_cash_session(uuid, numeric),
  public.update_pending_order(uuid, jsonb, numeric, boolean, text, text, text, numeric, boolean),
  public.seed_demo_data(uuid, text),
  public.create_snapshot(uuid, text, text),
  public.toggle_user_block(uuid, uuid, boolean),
  public.get_db_health()
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.get_whatsapp_conversations(uuid, text, boolean, integer, integer),
  public.get_trial_balance(uuid, date, date),
  public.get_service_order_counts(uuid, text, text),
  public.open_cash_session(uuid, numeric),
  public.update_pending_order(uuid, jsonb, numeric, boolean, text, text, text, numeric, boolean),
  public.seed_demo_data(uuid, text),
  public.create_snapshot(uuid, text, text),
  public.toggle_user_block(uuid, uuid, boolean),
  public.get_db_health()
TO authenticated, service_role;

-- 2. Stock : plus sans connexion ---------------------------------------------

REVOKE EXECUTE ON FUNCTION
  public.add_stock_entry(uuid, uuid, numeric, integer, numeric, text, text, numeric, text, uuid),
  public.update_stock_entry(uuid, numeric, integer, numeric, text, text, numeric, text),
  public.adjust_stock(uuid, numeric, numeric, text),
  public.receive_purchase_order(uuid),
  public.create_inventory_session(uuid, text, uuid, text),
  public.set_inventory_count(uuid, uuid, numeric, text),
  public.validate_inventory_session(uuid),
  public.cancel_inventory_session(uuid)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.add_stock_entry(uuid, uuid, numeric, integer, numeric, text, text, numeric, text, uuid),
  public.update_stock_entry(uuid, numeric, integer, numeric, text, text, numeric, text),
  public.adjust_stock(uuid, numeric, numeric, text),
  public.receive_purchase_order(uuid),
  public.create_inventory_session(uuid, text, uuid, text),
  public.set_inventory_count(uuid, uuid, numeric, text),
  public.validate_inventory_session(uuid),
  public.cancel_inventory_session(uuid)
TO authenticated, service_role;

-- 3. Serveur seulement -------------------------------------------------------

REVOKE EXECUTE ON FUNCTION
  public.decrement_stock(uuid, numeric, uuid),
  public.increment_coupon_uses(uuid),
  public.increment_coupon_uses(uuid, uuid),
  public._release_order_coupons(uuid, jsonb),
  public.update_payment_transaction_status(text, text, text, jsonb, text),
  public.sync_accounting(uuid),
  public.auto_snapshot_all_businesses(),
  public.cleanup_activity_logs(integer),
  public.cleanup_monitoring_vitals(),
  public.cleanup_whatsapp_sessions(),
  public.evaluate_monitoring_alerts(),
  public.get_slow_queries(integer),
  public.get_whatsapp_health_summary(),
  public.invoke_workflow_processor()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.decrement_stock(uuid, numeric, uuid),
  public.increment_coupon_uses(uuid),
  public.increment_coupon_uses(uuid, uuid),
  public._release_order_coupons(uuid, jsonb),
  public.update_payment_transaction_status(text, text, text, jsonb, text),
  public.sync_accounting(uuid),
  public.auto_snapshot_all_businesses(),
  public.cleanup_activity_logs(integer),
  public.cleanup_monitoring_vitals(),
  public.cleanup_whatsapp_sessions(),
  public.evaluate_monitoring_alerts(),
  public.get_slow_queries(integer),
  public.get_whatsapp_health_summary(),
  public.invoke_workflow_processor()
TO service_role;

NOTIFY pgrst, 'reload schema';
