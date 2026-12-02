-- ============================================================================
-- Migration 183 : notifications des commandes dans l'app ELM Boutique
--
-- Jusqu'ici seuls les ordres de service (service_orders) étaient notifiés. Une
-- commande (public.orders) prévient maintenant le client à chaque étape :
-- paiement reçu / achat enregistré, en préparation, remise ou livrée, annulée.
--
-- Destinataires (envoi par /api/client-push/order-notify, clé service) :
--   1. le téléphone qui a passé la commande en ligne dans l'app
--      (register_order_push_device, autorisé par le jeton public de la commande,
--      comme register_push_device pour les suivis — migration 159) ;
--   2. les appareils liés au comptoir pour (boutique, numéro du client)
--      (client_app_links, migration 178), avec la même couverture que
--      client_app_purchases.
--
-- Déclenchement : trigger sur orders (statut / livraison), appel HTTP par pg_net
-- avec le même secret que les ordres de service (Vault : client_push_notify_url,
-- client_push_webhook_secret). L'URL des commandes est déduite de
-- client_push_notify_url (…/notify → …/order-notify) : aucun secret à ajouter.
--
-- Une étape n'est notifiée qu'une fois par commande (client_order_notifications).
-- ============================================================================

-- ── 1. Téléphones abonnés à une commande passée dans l'app ──────────────────
CREATE TABLE IF NOT EXISTS public.client_order_push_devices (
  order_id     uuid        NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  fcm_token    text        NOT NULL,
  platform     text        NOT NULL CHECK (platform IN ('android', 'ios')),
  created_at   timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (order_id, fcm_token)
);

CREATE INDEX IF NOT EXISTS idx_client_order_push_devices_token
  ON public.client_order_push_devices(fcm_token);

-- Aucune policy : lecture et écriture uniquement par les fonctions ci-dessous
ALTER TABLE public.client_order_push_devices ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_order_push_devices TO authenticated;
GRANT ALL ON TABLE public.client_order_push_devices TO service_role;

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
   WHERE payment_token = p_order_token AND source = 'boutique'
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

GRANT EXECUTE ON FUNCTION public.register_order_push_device(uuid, text, text)
  TO anon, authenticated, service_role;

-- ── 2. Couverture d'une liaison (même règle pour la liste et les notifications)
-- Commandes passées après la liaison, ouvertes au moment de la liaison (à payer,
-- ou payée en ligne pas encore remise), ou remises depuis la liaison.
CREATE OR REPLACE FUNCTION public._client_app_link_covers_order(
  p_status          text,
  p_source          text,
  p_delivery_status text,
  p_created_at      timestamptz,
  p_delivered_at    timestamptz,
  p_linked_at       timestamptz
)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT coalesce(
    p_created_at >= p_linked_at
    OR p_status = 'pending'
    OR (p_status = 'paid' AND p_source = 'boutique' AND p_delivery_status IS DISTINCT FROM 'delivered')
    OR p_delivered_at >= p_linked_at,
    false
  );
$$;

-- ── 3. Appareils liés à notifier pour une commande ──────────────────────────
CREATE OR REPLACE FUNCTION public.client_app_order_push_targets(p_order_id uuid)
RETURNS TABLE (device_id uuid, fcm_token text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT d.id, d.fcm_token
    FROM orders o
    JOIN client_app_links l
      ON l.business_id = o.business_id
     AND l.phone_normalized = public.normalize_phone(o.customer_phone)
    JOIN client_app_devices d ON d.id = l.device_id
   WHERE o.id = p_order_id
     AND d.fcm_token IS NOT NULL
     AND public._client_app_link_covers_order(o.status, o.source, o.delivery_status,
                                              o.created_at, o.delivered_at, l.created_at);
$$;

REVOKE ALL ON FUNCTION public.client_app_order_push_targets(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.client_app_order_push_targets(uuid) TO service_role;

-- ── 4. Une notification par étape et par commande ───────────────────────────
CREATE TABLE IF NOT EXISTS public.client_order_notifications (
  order_id uuid        NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  state    text        NOT NULL,
  sent_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (order_id, state)
);

ALTER TABLE public.client_order_notifications ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.client_order_notifications TO authenticated;
GRANT ALL ON TABLE public.client_order_notifications TO service_role;

-- Vrai si l'étape n'avait pas encore été notifiée (et la marque au passage)
CREATE OR REPLACE FUNCTION public.claim_order_notification(p_order_id uuid, p_state text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO client_order_notifications (order_id, state) VALUES (p_order_id, p_state);
  RETURN true;
EXCEPTION WHEN unique_violation THEN
  RETURN false;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_order_notification(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_order_notification(uuid, text) TO service_role;

-- ── 5. Trigger : changement de statut ou de livraison → notification ────────
CREATE EXTENSION IF NOT EXISTS pg_net;

CREATE OR REPLACE FUNCTION public._notify_client_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  -- Personne à prévenir : on n'appelle pas le serveur
  IF NOT EXISTS (SELECT 1 FROM client_order_push_devices WHERE order_id = NEW.id)
     AND NOT (
       NEW.customer_phone IS NOT NULL AND EXISTS (
         SELECT 1 FROM client_app_links l
          WHERE l.business_id = NEW.business_id
            AND l.phone_normalized = public.normalize_phone(NEW.customer_phone)
       )
     ) THEN
    RETURN NEW;
  END IF;

  BEGIN
    SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
    SELECT decrypted_secret INTO v_secret
      FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
    IF v_url IS NULL OR v_secret IS NULL THEN
      RETURN NEW;
    END IF;
    PERFORM net.http_post(
      url     := regexp_replace(v_url, '/notify/?$', '/order-notify'),
      headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
      body    := jsonb_build_object('orderId', NEW.id)
    );
  EXCEPTION WHEN OTHERS THEN
    -- Une notification ne doit jamais empêcher un encaissement ou une remise
    RAISE WARNING 'Notification de commande ignorée : %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._notify_client_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_client_notify ON public.orders;
CREATE TRIGGER trg_orders_client_notify
  AFTER UPDATE OF status, delivery_status ON public.orders
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status OR OLD.delivery_status IS DISTINCT FROM NEW.delivery_status)
  EXECUTE FUNCTION public._notify_client_order();

-- Vente en caisse enregistrée directement payée : « Achat enregistré »
DROP TRIGGER IF EXISTS trg_orders_client_notify_insert ON public.orders;
CREATE TRIGGER trg_orders_client_notify_insert
  AFTER INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.status = 'paid' AND NEW.customer_phone IS NOT NULL)
  EXECUTE FUNCTION public._notify_client_order();

-- ── 6. client_app_purchases : même couverture + identifiants produit ────────
-- product_id / variant_id : « Commander à nouveau » remplit le panier avec les
-- mêmes articles.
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

GRANT EXECUTE ON FUNCTION public.client_app_purchases(text, integer) TO anon, authenticated, service_role;
