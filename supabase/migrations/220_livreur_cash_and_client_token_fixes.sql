-- Migration 220 : corrections de la revue des migrations 212 à 219
--
--  1. Jeton client des commandes en ligne retiré de `orders` (table privée) : avec lui, la
--     boutique ou le livreur lisaient le code de livraison (213) et pouvaient déposer un avis
--     à la place du client (192). Rien ne change pour le client ni pour les anciennes versions.
--  2. Argent des livreurs (219) : encaissements déclarés hors espèces visibles et requalifiables,
--     dette jamais transmise à un autre compte ni effacée avec la fiche, compte visible même
--     si la fiche est désactivée.
--  3. Caisse : un remboursement n'est plus déduit deux fois, une vente réglée en plusieurs
--     paiements n'est plus comptée plusieurs fois, accès réservé à l'équipe de la boutique.
--  4. Comptabilité : l'écriture d'une commande en attente est refaite si son montant change.
--  5. partner_alert_states : delivery_failed_at (alerte « Non livrée » traitée par une relance).
--
-- Dépend de : 113, 183, 192, 199, 203, 209, 218, 219.

-- ════════════════════════════════════════════════════════════════════════════
-- 1. Jeton client d'une commande en ligne
-- ════════════════════════════════════════════════════════════════════════════
-- Aucune policy : ni la boutique, ni le livreur, ni un client ne lisent cette table. Les
-- fonctions ci-dessous (SECURITY DEFINER) et les routes serveur y retrouvent la commande.
CREATE TABLE IF NOT EXISTS public.order_client_tokens (
  order_id uuid PRIMARY KEY,
  token    uuid NOT NULL UNIQUE
);
ALTER TABLE public.order_client_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.order_client_tokens FROM PUBLIC, anon, authenticated;
GRANT  ALL ON TABLE public.order_client_tokens TO service_role;

-- orders.payment_token reste (create_boutique_order l'écrit) mais n'est jamais gardé :
-- déplacé AVANT l'écriture de la ligne, il ne passe pas non plus par le temps réel.
CREATE OR REPLACE FUNCTION public._hide_order_client_token()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO order_client_tokens (order_id, token) VALUES (NEW.id, NEW.payment_token)
  ON CONFLICT (order_id) DO UPDATE SET token = EXCLUDED.token;
  NEW.payment_token := NULL;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._hide_order_client_token() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_hide_client_token ON public.orders;
CREATE TRIGGER trg_orders_hide_client_token
  BEFORE INSERT OR UPDATE OF payment_token ON public.orders
  FOR EACH ROW
  WHEN (NEW.payment_token IS NOT NULL)
  EXECUTE FUNCTION public._hide_order_client_token();

-- Commandes existantes, sans déclencher notifications ni journaux (triggers coupés le temps
-- du déplacement). Tout ou rien.
DO $$
BEGIN
  INSERT INTO public.order_client_tokens (order_id, token)
  SELECT id, payment_token FROM public.orders WHERE payment_token IS NOT NULL
  ON CONFLICT DO NOTHING;

  ALTER TABLE public.orders DISABLE TRIGGER USER;
  UPDATE public.orders SET payment_token = NULL WHERE payment_token IS NOT NULL;
  ALTER TABLE public.orders ENABLE TRIGGER USER;

  -- Différée : le jeton est rangé juste avant la ligne de sa commande
  ALTER TABLE public.order_client_tokens DROP CONSTRAINT IF EXISTS order_client_tokens_order_id_fkey;
  ALTER TABLE public.order_client_tokens ADD CONSTRAINT order_client_tokens_order_id_fkey
    FOREIGN KEY (order_id) REFERENCES public.orders(id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED;
END;
$$;

COMMENT ON COLUMN public.orders.payment_token IS
  'Toujours NULL : le jeton du client est dans order_client_tokens (migration 220)';

-- Commande d'un jeton. NULL : inconnu.
CREATE OR REPLACE FUNCTION public._order_id_by_token(p_token uuid)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT order_id FROM order_client_tokens WHERE token = p_token;
$$;
REVOKE ALL ON FUNCTION public._order_id_by_token(uuid) FROM PUBLIC, anon, authenticated;

-- Corps inchangés (218, 183, 192, 199, 203), seule la recherche par jeton change.
-- CREATE OR REPLACE garde les droits déjà accordés.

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
  v_code   TEXT;
BEGIN
  SELECT o.id, o.status, o.subtotal, o.delivery_fee, o.total,
         o.customer_name, o.customer_phone, o.delivery_address,
         o.delivery_type, o.delivery_status, o.source,
         o.notes, o.created_at,
         o.delivery_fee_open AND o.delivery_fee_set_at IS NULL AS fee_pending,
         o.delivery_failed_at, o.delivery_failed_reason, o.delivery_arriving_at
  INTO v_order
  FROM orders o
  WHERE o.id = public._order_id_by_token(p_token)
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

  -- Code à donner au livreur : seulement tant que la livraison est attendue
  IF v_order.status IN ('pending', 'paid') AND v_order.delivery_status IS DISTINCT FROM 'delivered' THEN
    SELECT c.code INTO v_code FROM order_delivery_codes c WHERE c.order_id = v_order.id;
  END IF;

  RETURN jsonb_build_object(
    'id',               v_order.id,
    'status',           v_order.status,
    'subtotal',         v_order.subtotal,
    'delivery_fee',     v_order.delivery_fee,
    'delivery_fee_pending', v_order.fee_pending AND v_order.status = 'pending',
    'total',            v_order.total,
    'customer_name',    v_order.customer_name,
    'customer_phone',   v_order.customer_phone,
    'delivery_address', v_order.delivery_address,
    'delivery_type',    v_order.delivery_type,
    'delivery_status',  v_order.delivery_status,
    'notes',            v_order.notes,
    'created_at',       v_order.created_at,
    'items',            COALESCE(v_items, '[]'::JSONB),
    'review_rating',    v_rating,
    'delivery_code',    v_code,
    -- Dernière tentative sans succès, tant que la livraison n'est pas repartie (218)
    'delivery_failed_reason', CASE WHEN v_order.status IN ('pending', 'paid') AND v_order.delivery_failed_at IS NOT NULL
                                   THEN v_order.delivery_failed_reason END,
    'delivery_arriving', v_order.status IN ('pending', 'paid') AND v_order.delivery_status = 'out_for_delivery'
                         AND v_order.delivery_arriving_at IS NOT NULL
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.register_order_push_device(
  p_order_token uuid,
  p_fcm_token   text,
  p_platform    text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order uuid;
BEGIN
  IF p_platform NOT IN ('android', 'ios') OR length(coalesce(p_fcm_token, '')) < 20 THEN
    RAISE EXCEPTION 'Appareil invalide';
  END IF;
  -- Connaître le jeton public de la commande (reçu à sa création) = y avoir droit
  SELECT id INTO v_order FROM orders
   WHERE id = public._order_id_by_token(p_order_token) AND source = 'boutique'
   LIMIT 1;
  IF v_order IS NULL THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;

  INSERT INTO client_order_push_devices (order_id, fcm_token, platform)
  VALUES (v_order, p_fcm_token, p_platform)
  ON CONFLICT (order_id, fcm_token)
  DO UPDATE SET last_seen_at = now(), platform = EXCLUDED.platform;
END;
$$;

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
  WHERE o.id = public._order_id_by_token(p_token) AND o.source = 'boutique'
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

CREATE OR REPLACE FUNCTION public.client_app_save_item(
  p_secret text,
  p_kind   text,
  p_token  text,
  p_meta   jsonb DEFAULT '{}'::jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_token   text := trim(coalesce(p_token, ''));
  v_meta    jsonb := coalesce(p_meta, '{}'::jsonb);
  v_uuid    boolean := v_token ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_exists  boolean;
BEGIN
  IF jsonb_typeof(v_meta) <> 'object' OR pg_column_size(v_meta) > 4000 THEN
    RAISE EXCEPTION 'Données d''affichage invalides';
  END IF;
  -- Cast en uuid seulement après le test du format (AND n'est pas forcément
  -- évalué de gauche à droite en SQL). CASE calculé à part : dans un IF,
  -- PL/pgSQL couperait la condition au premier THEN (celui du CASE).
  v_exists := CASE
    WHEN p_kind = 'tracking' THEN EXISTS (
      SELECT 1 FROM client_tracking_tokens WHERE token = v_token)
    WHEN NOT v_uuid THEN false
    WHEN p_kind = 'order' THEN EXISTS (
      SELECT 1 FROM orders WHERE id = public._order_id_by_token(v_token::uuid) AND source = 'boutique')
    WHEN p_kind = 'appointment' THEN EXISTS (
      SELECT 1 FROM appointments WHERE token = v_token::uuid)
    ELSE false
  END;
  IF NOT v_exists THEN
    RAISE EXCEPTION 'Élément introuvable';
  END IF;

  INSERT INTO client_account_items (account_id, kind, token, meta)
  VALUES (v_account, p_kind, v_token, v_meta)
  ON CONFLICT (account_id, kind, token) DO UPDATE SET meta = EXCLUDED.meta;

  -- Au plus 300 éléments par compte : les plus anciens partent
  DELETE FROM client_account_items i
   WHERE i.account_id = v_account
     AND (i.kind, i.token) IN (
       SELECT kind, token FROM client_account_items
        WHERE account_id = v_account
        ORDER BY created_at DESC
       OFFSET 300
     );
END;
$$;

CREATE OR REPLACE FUNCTION public.client_app_link_after_request(
  p_secret text,
  p_kind   text,
  p_token  text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device   uuid := public._client_app_device_id(p_secret);
  v_account  client_accounts;
  v_token    text := trim(coalesce(p_token, ''));
  v_uuid     boolean := v_token ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_business uuid;
  v_ref      uuid;
  v_phone    text;
  v_created  timestamptz;
  v_link     client_app_links;
  v_max_age  interval;
BEGIN
  IF p_kind NOT IN ('order', 'service', 'appointment', 'tracking') THEN
    RAISE EXCEPTION 'Type invalide';
  END IF;

  SELECT a.* INTO v_account
    FROM client_app_devices d JOIN client_accounts a ON a.id = d.account_id
   WHERE d.id = v_device;

  IF v_account.verified_phone IS NULL
     OR v_account.phone_verified_at < now() - INTERVAL '180 days' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'not_verified');
  END IF;
  IF v_account.sms_recovered_at > now() - INTERVAL '14 days' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'under_watch');
  END IF;

  -- Jeton → boutique, numéro, date de création. Cast en uuid seulement après
  -- le test du format (instructions séparées : ordre garanti)
  IF p_kind IN ('service', 'tracking') THEN
    SELECT so.id, so.business_id, so.client_phone, so.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM client_tracking_tokens t JOIN service_orders so ON so.id = t.service_order_id
     WHERE t.token = v_token
       -- Lien expiré : /track le refuse, il ne lie pas non plus
       AND t.expires_at > now();
  ELSIF NOT v_uuid THEN
    v_ref := NULL;
  ELSIF p_kind = 'order' THEN
    SELECT o.id, o.business_id, o.customer_phone, o.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM orders o
     WHERE o.id = public._order_id_by_token(v_token::uuid) AND o.source = 'boutique';
  ELSE
    SELECT ap.id, ap.business_id, ap.client_phone, ap.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM appointments ap
     WHERE ap.token = v_token::uuid;
  END IF;

  IF v_ref IS NULL THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'not_found');
  END IF;
  -- Calculé à part : dans un IF, la condition s'arrête au premier THEN
  v_max_age := CASE WHEN p_kind = 'tracking' THEN INTERVAL '30 days' ELSE INTERVAL '1 hour' END;
  IF v_created < now() - v_max_age THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'too_old');
  END IF;
  v_phone := public.normalize_phone(v_phone);
  IF v_phone IS DISTINCT FROM v_account.verified_phone THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'phone_mismatch');
  END IF;

  SELECT * INTO v_link FROM client_app_links
   WHERE account_id = v_account.id
     AND business_id = v_business
     AND phone_normalized = v_phone
   FOR UPDATE;
  IF v_link.id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'linked', v_link.unlinked_at IS NULL,
      'reason', CASE WHEN v_link.unlinked_at IS NULL THEN 'already_linked' ELSE 'unlinked_by_client' END,
      'link_id', v_link.id
    );
  END IF;

  INSERT INTO client_app_links (account_id, device_id, business_id, phone_normalized, linked_by)
  VALUES (v_account.id, v_device, v_business, v_phone, NULL)
  ON CONFLICT (account_id, business_id, phone_normalized) DO NOTHING
  RETURNING * INTO v_link;
  IF v_link.id IS NULL THEN
    -- Créée entre-temps (double appel) : déjà liée
    RETURN jsonb_build_object('linked', true, 'reason', 'already_linked');
  END IF;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_business, NULL, 'client_app.linked', 'client_app_link', v_link.id,
          jsonb_build_object('client_name', v_account.display_name, 'phone', v_phone,
                             'method', 'verified_' || p_kind, 'ref_id', v_ref,
                             'source', 'elm_boutique_app'));

  RETURN jsonb_build_object(
    'linked', true,
    'new', true,
    'link_id', v_link.id,
    'business_name', (SELECT name FROM businesses WHERE id = v_business)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.client_app_purchases(p_secret text, p_limit integer DEFAULT 50)
RETURNS jsonb
LANGUAGE plpgsql
-- Pas STABLE : _client_app_device_id met à jour last_seen_at
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_account uuid := public._client_app_account_id(p_secret);
  v_limit   integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_rows    jsonb;
  v_more    boolean;
BEGIN
  WITH covered AS (
    SELECT DISTINCT ON (o.id)
           o.id, o.business_id, o.created_at, o.status, o.total, o.source,
           o.delivery_type, o.delivery_status,
           (SELECT t.token FROM order_client_tokens t WHERE t.order_id = o.id) AS client_token
      FROM client_app_links l
      JOIN orders o
        ON o.business_id = l.business_id
       AND public.normalize_phone(o.customer_phone) = l.phone_normalized
     WHERE l.account_id = v_account
       AND l.unlinked_at IS NULL
       AND public._client_app_link_covers_order(o.status, o.source, o.delivery_status,
                                                o.created_at, o.delivered_at, l.created_at)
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
           'tracking_token',  CASE WHEN r.source = 'boutique' THEN r.client_token END,
           'items',           coalesce(items.list, '[]'::jsonb),
           'item_count',      coalesce(items.n, 0)
         ) ORDER BY r.created_at DESC) FILTER (WHERE r.rn <= v_limit), '[]'::jsonb),
         count(*) > v_limit
    INTO v_rows, v_more
    FROM ranked r
    JOIN businesses b ON b.id = r.business_id
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
               'name', oi.name, 'quantity', oi.quantity, 'total', oi.total,
               'product_id', oi.product_id, 'variant_id', oi.variant_id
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

-- ════════════════════════════════════════════════════════════════════════════
-- 2. Argent des livreurs
-- ════════════════════════════════════════════════════════════════════════════
-- declared : encaissé par le livreur mais déclaré hors espèces (mobile money, carte). Ne compte
-- pas dans le solde ; la boutique le vérifie et peut le requalifier en espèces.
ALTER TABLE public.livreur_cash_entries DROP CONSTRAINT IF EXISTS livreur_cash_entries_kind_check;
ALTER TABLE public.livreur_cash_entries ADD CONSTRAINT livreur_cash_entries_kind_check
  CHECK (kind IN ('collected', 'remitted', 'corrected', 'declared'));
ALTER TABLE public.livreur_cash_entries
  ADD COLUMN IF NOT EXISTS payment_id     uuid REFERENCES public.payments(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS requalified_at timestamptz;
CREATE INDEX IF NOT EXISTS idx_livreur_cash_payment
  ON public.livreur_cash_entries (payment_id) WHERE payment_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public._livreur_cash_balance(p_livreur_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(CASE kind WHEN 'collected' THEN amount WHEN 'declared' THEN 0 ELSE -amount END), 0)
    FROM livreur_cash_entries WHERE livreur_id = p_livreur_id;
$$;

-- Corps 219, avec les paiements hors espèces
CREATE OR REPLACE FUNCTION public._record_livreur_cash()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT * INTO v_order FROM orders WHERE id = NEW.order_id;
  IF v_order.livreur_id IS NULL OR public.is_my_livreur(v_order.livreur_id) IS NOT TRUE THEN
    RETURN NULL;
  END IF;
  INSERT INTO livreur_cash_entries (business_id, livreur_id, user_id, kind, amount, order_id, order_label, payment_id,
                                    note, actor_id, actor_name)
  VALUES (v_order.business_id, v_order.livreur_id, auth.uid(),
          CASE WHEN NEW.method = 'cash' THEN 'collected' ELSE 'declared' END, NEW.amount, v_order.id,
          concat_ws(' · ', '#' || upper(left(v_order.id::text, 8)), nullif(btrim(v_order.customer_name), '')), NEW.id,
          CASE NEW.method WHEN 'cash' THEN NULL WHEN 'mobile_money' THEN 'Mobile money' WHEN 'card' THEN 'Carte'
                          ELSE 'Autre paiement' END,
          auth.uid(), (SELECT full_name FROM users WHERE id = auth.uid()));
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_payments_livreur_cash ON public.payments;
CREATE TRIGGER trg_payments_livreur_cash
  AFTER INSERT ON public.payments
  FOR EACH ROW
  EXECUTE FUNCTION public._record_livreur_cash();

-- ── La dette reste à celui qui a encaissé ───────────────────────────────────
-- Remises confirmées sur une fiche sans compte (219) : elles suivent le livreur concerné
UPDATE public.livreur_cash_entries e
   SET user_id = (SELECT p.user_id FROM public.livreur_cash_entries p
                   WHERE p.livreur_id = e.livreur_id AND p.user_id IS NOT NULL AND p.id < e.id
                   ORDER BY p.id DESC LIMIT 1)
 WHERE e.user_id IS NULL AND e.livreur_id IS NOT NULL;

-- Une fiche dont l'ancien compte doit encore de l'argent ne passe pas à un autre compte :
-- le nouveau livreur hériterait de sa dette.
CREATE OR REPLACE FUNCTION public._livreur_cash_keep_debtor()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (SELECT COALESCE(SUM(CASE kind WHEN 'collected' THEN amount WHEN 'declared' THEN 0 ELSE -amount END), 0)
        FROM livreur_cash_entries
       WHERE livreur_id = NEW.id AND user_id IS DISTINCT FROM NEW.user_id) <> 0 THEN
    RAISE EXCEPTION 'Ce livreur doit encore de l''argent. Réglez son compte avant d''en rattacher un autre.';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._livreur_cash_keep_debtor() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreurs_cash_keep_debtor ON public.livreurs;
CREATE TRIGGER trg_livreurs_cash_keep_debtor
  BEFORE UPDATE OF user_id ON public.livreurs
  FOR EACH ROW
  WHEN (NEW.user_id IS NOT NULL AND NEW.user_id IS DISTINCT FROM OLD.user_id)
  EXECUTE FUNCTION public._livreur_cash_keep_debtor();

-- Nouvelle fiche créée pour un compte (rôle livreur redonné) : ce qu'il doit le suit aussi
DROP TRIGGER IF EXISTS trg_livreurs_cash_follow_new ON public.livreurs;
CREATE TRIGGER trg_livreurs_cash_follow_new
  AFTER INSERT ON public.livreurs
  FOR EACH ROW
  WHEN (NEW.user_id IS NOT NULL)
  EXECUTE FUNCTION public._livreur_cash_follow_account();

-- Supprimer la fiche effacerait la dette des écrans. Boutique supprimée : rien à garder.
CREATE OR REPLACE FUNCTION public._livreur_cash_block_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public._livreur_cash_balance(OLD.id) > 0
     AND EXISTS (SELECT 1 FROM businesses WHERE id = OLD.business_id) THEN
    RAISE EXCEPTION 'Ce livreur a encore de l''argent à vous remettre. Réglez son compte avant de le supprimer.';
  END IF;
  RETURN OLD;
END;
$$;
REVOKE ALL ON FUNCTION public._livreur_cash_block_delete() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreurs_cash_block_delete ON public.livreurs;
CREATE TRIGGER trg_livreurs_cash_block_delete
  BEFORE DELETE ON public.livreurs
  FOR EACH ROW EXECUTE FUNCTION public._livreur_cash_block_delete();

-- ── Lecture ─────────────────────────────────────────────────────────────────
-- declared_7d : hors espèces déclaré ces 7 derniers jours, à vérifier par la boutique
DROP FUNCTION IF EXISTS public.livreurs_cash_balances(uuid);
CREATE FUNCTION public.livreurs_cash_balances(p_business_id uuid)
RETURNS TABLE (livreur_id uuid, name text, balance numeric, declared_7d numeric)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_order_access(p_business_id);
  RETURN QUERY
  SELECT l.id, l.name, public._livreur_cash_balance(l.id) AS due,
         COALESCE((SELECT SUM(d.amount) FROM livreur_cash_entries d
                    WHERE d.livreur_id = l.id AND d.kind = 'declared' AND d.requalified_at IS NULL
                      AND d.created_at > now() - INTERVAL '7 days'), 0)
    FROM livreurs l
   WHERE l.business_id = p_business_id
     AND EXISTS (SELECT 1 FROM livreur_cash_entries e WHERE e.livreur_id = l.id)
   ORDER BY due DESC, l.name;
END;
$$;
REVOKE ALL ON FUNCTION public.livreurs_cash_balances(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreurs_cash_balances(uuid) TO authenticated, service_role;

-- Corps 219. Le livreur voit son compte même si sa fiche est désactivée (il doit toujours
-- l'argent). requalifiable : paiement déclaré hors espèces que la boutique peut corriger.
CREATE OR REPLACE FUNCTION public.livreur_cash_statement(p_business_id uuid, p_livreur_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_livreur livreurs%ROWTYPE;
BEGIN
  IF p_livreur_id IS NOT NULL THEN
    PERFORM public._assert_order_access(p_business_id);
    SELECT * INTO v_livreur FROM livreurs WHERE id = p_livreur_id AND business_id = p_business_id;
  ELSE
    SELECT * INTO v_livreur FROM livreurs
     WHERE business_id = p_business_id AND user_id = auth.uid() AND public.is_my_livreur(id);
  END IF;
  IF v_livreur.id IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'livreur_id', v_livreur.id,
    'name',       v_livreur.name,
    'balance',    public._livreur_cash_balance(v_livreur.id),
    'entries',    COALESCE((
      SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id DESC) FROM (
        SELECT e.id, e.kind, e.amount, e.order_id, e.order_label, e.note, e.actor_name, e.created_at,
               (e.kind = 'declared' AND e.requalified_at IS NULL AND e.payment_id IS NOT NULL) AS requalifiable
          FROM livreur_cash_entries e WHERE e.livreur_id = v_livreur.id ORDER BY e.id DESC LIMIT 60
      ) x), '[]'::jsonb));
END;
$$;

-- Corrections sans argent reçu : responsables seulement (service_role et superadmin passent)
CREATE OR REPLACE FUNCTION public._assert_livreur_cash_manager(p_business_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text := public._member_role(p_business_id);
BEGIN
  PERFORM public._assert_order_access(p_business_id);
  IF v_role IS NOT NULL AND v_role NOT IN ('owner', 'admin', 'manager') THEN
    RAISE EXCEPTION 'ACCES_REFUSE: correction réservée aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_livreur_cash_manager(uuid) FROM PUBLIC, anon, authenticated;

-- Corps 219 ; la remise est inscrite au compte de celui qui doit l'argent, même si la fiche
-- n'a plus de compte : sans lui, elle ne le suivait pas sur une autre fiche.
CREATE OR REPLACE FUNCTION public.settle_livreur_cash(
  p_livreur_id        uuid,
  p_amount            numeric,
  p_balance           numeric,
  p_correction_reason text DEFAULT NULL
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_livreur livreurs%ROWTYPE;
  v_reason  text := nullif(left(btrim(COALESCE(p_correction_reason, '')), 160), '');
  v_amount  numeric := round(p_amount, 2);
  v_balance numeric;
  v_entry   bigint;
BEGIN
  -- Verrou : deux confirmations en même temps ne peuvent pas compter double
  SELECT * INTO v_livreur FROM livreurs WHERE id = p_livreur_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Livreur introuvable';
  END IF;
  PERFORM public._assert_order_access(v_livreur.business_id);
  IF v_reason IS NOT NULL THEN
    PERFORM public._assert_livreur_cash_manager(v_livreur.business_id);
  END IF;

  v_balance := public._livreur_cash_balance(p_livreur_id);
  IF p_balance IS NULL OR abs(p_balance - v_balance) > 0.01 THEN
    RAISE EXCEPTION 'Le montant à remettre vient de changer. Actualisez puis recommencez.';
  END IF;
  -- NOT BETWEEN refuse aussi NaN
  IF v_amount IS NULL OR v_amount NOT BETWEEN 0.01 AND v_balance THEN
    RAISE EXCEPTION 'Indiquez un montant entre 1 et ce que le livreur doit remettre.';
  END IF;

  INSERT INTO livreur_cash_entries (business_id, livreur_id, user_id, kind, amount, note, actor_id, actor_name)
  VALUES (v_livreur.business_id, p_livreur_id,
          COALESCE(v_livreur.user_id, (SELECT e.user_id FROM livreur_cash_entries e
                                        WHERE e.livreur_id = p_livreur_id AND e.user_id IS NOT NULL
                                        ORDER BY e.id DESC LIMIT 1)),
          CASE WHEN v_reason IS NULL THEN 'remitted' ELSE 'corrected' END, v_amount, v_reason,
          auth.uid(), (SELECT full_name FROM users WHERE id = auth.uid()))
  RETURNING id INTO v_entry;

  -- Le livreur reçoit la confirmation : c'est son reçu
  PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_cash', 'entryId', v_entry));
  RETURN v_balance - v_amount;
END;
$$;

-- « C'était des espèces » : le paiement déclaré hors espèces devient un encaissement en
-- espèces, dû par le livreur. Le paiement de la commande est corrigé aussi (caisse, comptabilité).
CREATE OR REPLACE FUNCTION public.requalify_livreur_payment(p_entry_id bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_entry livreur_cash_entries%ROWTYPE;
  v_new   bigint;
BEGIN
  SELECT * INTO v_entry FROM livreur_cash_entries WHERE id = p_entry_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Paiement introuvable';
  END IF;
  PERFORM public._assert_livreur_cash_manager(v_entry.business_id);
  IF v_entry.kind <> 'declared' OR v_entry.requalified_at IS NOT NULL OR v_entry.livreur_id IS NULL THEN
    RAISE EXCEPTION 'Ce paiement a déjà été corrigé. Actualisez.';
  END IF;

  UPDATE payments SET method = 'cash' WHERE id = v_entry.payment_id AND method <> 'cash';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ce paiement n''existe plus ou a déjà été corrigé.';
  END IF;
  UPDATE livreur_cash_entries SET requalified_at = clock_timestamp() WHERE id = p_entry_id;
  INSERT INTO livreur_cash_entries (business_id, livreur_id, user_id, kind, amount, order_id, order_label, payment_id,
                                    note, actor_id, actor_name)
  VALUES (v_entry.business_id, v_entry.livreur_id, v_entry.user_id, 'collected', v_entry.amount, v_entry.order_id,
          v_entry.order_label, v_entry.payment_id, 'corrigé par la boutique, déclaré en ' || lower(v_entry.note),
          auth.uid(), (SELECT full_name FROM users WHERE id = auth.uid()))
  RETURNING id INTO v_new;

  PERFORM public._reset_order_journal_entry(v_entry.business_id, v_entry.order_id);
  PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_cash', 'entryId', v_new));
END;
$$;
REVOKE ALL ON FUNCTION public.requalify_livreur_payment(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.requalify_livreur_payment(bigint) TO authenticated, service_role;

-- ════════════════════════════════════════════════════════════════════════════
-- 3. Caisse
-- ════════════════════════════════════════════════════════════════════════════
-- Espèces d'une commande remboursée : elles sont entrées en caisse, puis ressorties par
-- total_refunds. Les exclure ET déduire le remboursement enlevait l'argent deux fois.
CREATE OR REPLACE FUNCTION public._session_livreur_cash(p_business_id uuid, p_opened_at timestamptz, p_kind text)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(e.amount), 0)
    FROM livreur_cash_entries e
    LEFT JOIN orders o ON o.id = e.order_id
   WHERE e.business_id = p_business_id
     AND e.kind = p_kind
     AND CASE WHEN p_kind = 'collected' THEN o.status IN ('paid', 'refunded') AND o.created_at >= p_opened_at
              ELSE e.created_at >= p_opened_at END;
$$;

-- Ventes de la session, une seule fois par commande même réglée en plusieurs paiements.
-- cash comprend les commandes remboursées (voir ci-dessus).
CREATE OR REPLACE FUNCTION public._session_sales(
  p_business_id uuid, p_opened_at timestamptz,
  OUT sales numeric, OUT orders_count integer, OUT cash numeric, OUT card numeric, OUT mobile numeric
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(o.total) FILTER (WHERE o.status = 'paid'), 0),
         (COUNT(*) FILTER (WHERE o.status = 'paid'))::integer,
         COALESCE(SUM(p.cash), 0),
         COALESCE(SUM(p.card)   FILTER (WHERE o.status = 'paid'), 0),
         COALESCE(SUM(p.mobile) FILTER (WHERE o.status = 'paid'), 0)
    FROM orders o
    JOIN LATERAL (
      SELECT COUNT(*) AS n,
             SUM(amount) FILTER (WHERE method = 'cash')         AS cash,
             SUM(amount) FILTER (WHERE method = 'card')         AS card,
             SUM(amount) FILTER (WHERE method = 'mobile_money') AS mobile
        FROM payments WHERE order_id = o.id
    ) p ON p.n > 0
   WHERE o.business_id = p_business_id
     AND o.status IN ('paid', 'refunded')
     AND o.created_at >= p_opened_at;
$$;
REVOKE ALL ON FUNCTION public._session_sales(uuid, timestamptz) FROM PUBLIC, anon, authenticated;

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
  v_s_cash       numeric(12,2) := 0;
  v_s_card       numeric(12,2) := 0;
  v_s_mobile     numeric(12,2) := 0;
  v_s_total      numeric(12,2) := 0;
  v_refunds      numeric(12,2) := 0;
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

  -- Paiements OT (service orders)
  SELECT
    COALESCE(SUM(paid_amount) FILTER (WHERE payment_method = 'cash'),         0),
    COALESCE(SUM(paid_amount) FILTER (WHERE payment_method = 'card'),         0),
    COALESCE(SUM(paid_amount) FILTER (WHERE payment_method = 'mobile_money'), 0),
    COALESCE(SUM(paid_amount), 0)
  INTO v_s_cash, v_s_card, v_s_mobile, v_s_total
  FROM public.service_orders
  WHERE business_id = v_session.business_id
    AND status      = 'paye'
    AND paid_at    >= v_session.opened_at;

  -- Remboursements (boutique uniquement pour l'instant)
  SELECT COALESCE(SUM(r.amount), 0)
  INTO v_refunds
  FROM public.refunds r
  JOIN public.orders ord ON ord.id = r.order_id
  WHERE ord.business_id = v_session.business_id
    AND r.refunded_at  >= v_session.opened_at;

  RETURN json_build_object(
    'total_sales',   v_sales.sales  + v_h_total  + v_s_total,
    'total_cash',    v_sales.cash   + v_h_cash   + v_s_cash,
    'total_card',    v_sales.card   + v_h_card   + v_s_card,
    'total_mobile',  v_sales.mobile + v_h_mobile + v_s_mobile,
    'total_orders',  v_sales.orders_count,
    'total_refunds', v_refunds,
    'livreur_collected', public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'collected'),
    'livreur_remitted',  public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'remitted')
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.close_cash_session(
  p_session_id  uuid,
  p_actual_cash numeric,
  p_notes       text DEFAULT NULL
)
RETURNS public.cash_sessions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_session  public.cash_sessions;
  v_s        jsonb;
  v_expected numeric(12,2);
BEGIN
  -- Verrou : de deux clôtures simultanées, la seconde trouve la session fermée
  SELECT * INTO v_session
  FROM public.cash_sessions
  WHERE id = p_session_id AND status = 'open'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session introuvable ou déjà clôturée.';
  END IF;

  -- Mêmes chiffres que l'écran ; vérifie aussi l'accès à la boutique
  v_s := public.get_session_live_summary(p_session_id)::jsonb;

  -- Livreurs (219) : leurs espèces ne sont dans la caisse qu'une fois remises
  v_expected := v_session.opening_amount + (v_s->>'total_cash')::numeric - (v_s->>'total_refunds')::numeric
                - (v_s->>'livreur_collected')::numeric + (v_s->>'livreur_remitted')::numeric;

  UPDATE public.cash_sessions SET
    status        = 'closed',
    closed_by     = auth.uid(),
    closed_at     = now(),
    total_sales   = (v_s->>'total_sales')::numeric,
    total_cash    = (v_s->>'total_cash')::numeric,
    total_card    = (v_s->>'total_card')::numeric,
    total_mobile  = (v_s->>'total_mobile')::numeric,
    total_orders  = (v_s->>'total_orders')::integer,
    total_refunds = (v_s->>'total_refunds')::numeric,
    livreur_collected = (v_s->>'livreur_collected')::numeric,
    livreur_remitted  = (v_s->>'livreur_remitted')::numeric,
    expected_cash = v_expected,
    actual_cash   = p_actual_cash,
    difference    = p_actual_cash - v_expected,
    notes         = p_notes
  WHERE id = p_session_id
  RETURNING * INTO v_session;

  RETURN v_session;
END;
$$;

REVOKE ALL ON FUNCTION public.get_session_live_summary(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_session_live_summary(uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.close_cash_session(uuid, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_cash_session(uuid, numeric, text) TO authenticated, service_role;

-- Sessions : lues par l'équipe (pas les livreurs), écrites seulement par les fonctions
DROP POLICY IF EXISTS "cs_member_all" ON public.cash_sessions;
DROP POLICY IF EXISTS "cs_team_read"  ON public.cash_sessions;
CREATE POLICY "cs_team_read" ON public.cash_sessions
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE id = auth.uid() AND business_id = cash_sessions.business_id
    )
    AND public._member_role(business_id) IS DISTINCT FROM 'livreur'
  );

-- Ouverture : même contrôle, quelle que soit la version d'open_cash_session en place
CREATE OR REPLACE FUNCTION public._cash_session_check_access()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Ni utilisateur ni rôle d'API : éditeur SQL
  IF auth.uid() IS NOT NULL OR auth.role() IS NOT NULL THEN
    PERFORM public._assert_order_access(NEW.business_id);
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._cash_session_check_access() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_cash_sessions_check_access ON public.cash_sessions;
CREATE TRIGGER trg_cash_sessions_check_access
  BEFORE INSERT ON public.cash_sessions
  FOR EACH ROW EXECUTE FUNCTION public._cash_session_check_access();

-- ════════════════════════════════════════════════════════════════════════════
-- 4. Comptabilité : montant changé après « Synchroniser »
-- ════════════════════════════════════════════════════════════════════════════
-- L'écriture automatique est retirée, la prochaine synchronisation la refait au bon montant
-- (syncAccounting ignore les commandes qui ont déjà une écriture). Lignes : cascade.
CREATE OR REPLACE FUNCTION public._reset_order_journal_entry(p_business_id uuid, p_order_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  DELETE FROM journal_entries
   WHERE business_id = p_business_id AND source = 'order' AND source_id = p_order_id;
$$;
REVOKE ALL ON FUNCTION public._reset_order_journal_entry(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._orders_reset_journal_entry()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._reset_order_journal_entry(NEW.business_id, NEW.id);
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._orders_reset_journal_entry() FROM PUBLIC, anon, authenticated;

-- En attente seulement : frais fixés par la boutique (217), articles modifiés
DROP TRIGGER IF EXISTS trg_orders_reset_journal_entry ON public.orders;
CREATE TRIGGER trg_orders_reset_journal_entry
  AFTER UPDATE OF total, delivery_fee ON public.orders
  FOR EACH ROW
  WHEN (NEW.status = 'pending'
        AND (NEW.total IS DISTINCT FROM OLD.total OR NEW.delivery_fee IS DISTINCT FROM OLD.delivery_fee))
  EXECUTE FUNCTION public._orders_reset_journal_entry();

-- Frais déjà fixés après une synchronisation (depuis 217)
DELETE FROM public.journal_entries je
 USING public.orders o
 WHERE je.source = 'order' AND je.source_id = o.id AND je.business_id = o.business_id
   AND o.delivery_fee_set_at > je.created_at;

-- ════════════════════════════════════════════════════════════════════════════
-- 5. État des alertes : livraison non aboutie
-- ════════════════════════════════════════════════════════════════════════════
-- Corps 209 + delivery_failed_at : NULL dès que la boutique relance ou change de livreur
DROP FUNCTION IF EXISTS public.partner_alert_states(uuid[], uuid[]);
CREATE OR REPLACE FUNCTION public.partner_alert_states(
  p_order_ids       uuid[] DEFAULT '{}',
  p_appointment_ids uuid[] DEFAULT '{}'
)
RETURNS TABLE (
  kind            text,   -- 'order' | 'appointment'
  id              uuid,
  status          text,
  delivery_type   text,
  delivery_status text,
  livreur_id      uuid,
  delivery_failed_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN;
  END IF;
  -- Une barre de notifications n'en garde pas tant : au-delà, ce n'est pas l'appli
  IF COALESCE(cardinality(p_order_ids), 0) > 200 OR COALESCE(cardinality(p_appointment_ids), 0) > 200 THEN
    RAISE EXCEPTION 'TROP_D_ALERTES: 200 identifiants au plus par liste'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  RETURN QUERY
  SELECT 'order'::text, o.id, o.status::text, o.delivery_type::text, o.delivery_status::text, o.livreur_id,
         o.delivery_failed_at
    FROM orders o
    CROSS JOIN LATERAL (SELECT public._member_role(o.business_id) AS role) m
   WHERE o.id = ANY(COALESCE(p_order_ids, '{}'))
     AND m.role IS NOT NULL
     AND (m.role <> 'livreur' OR public.is_my_livreur(o.livreur_id));

  RETURN QUERY
  SELECT 'appointment'::text, a.id, a.status::text, NULL::text, NULL::text, NULL::uuid, NULL::timestamptz
    FROM appointments a
    CROSS JOIN LATERAL (SELECT public._member_role(a.business_id) AS role) m
   WHERE a.id = ANY(COALESCE(p_appointment_ids, '{}'))
     AND m.role IS NOT NULL
     AND m.role <> 'livreur';
END;
$$;
REVOKE ALL ON FUNCTION public.partner_alert_states(uuid[], uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.partner_alert_states(uuid[], uuid[]) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
