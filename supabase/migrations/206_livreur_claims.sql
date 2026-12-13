-- ============================================================
-- Migration 206 : ✋ « Je m'en charge » — le livreur lève la main sur une commande
-- ============================================================
--
-- Avant l'attribution, un compte livreur voit les commandes à livrer de la
-- boutique pas encore attribuées, avec une seule action : ✋ (« je m'en charge une
-- fois la commande prête »). Cas d'usage : un client connu du livreur commande et
-- lui demande de la lui apporter personnellement.
--
--   · une commande ne porte qu'une main levée à la fois (le premier) ;
--   · un livreur a au plus 3 commandes EN COURS (mains levées + commandes
--     attribuées) : tant qu'aucune n'est « Payée · Livrée », il ne peut plus lever
--     la main — pour ne pas léser les autres livreurs ni se saturer ;
--   · à l'attribution, la boutique voit ce livreur proposé par défaut ;
--   · attribuée à un autre livreur, la main levée tombe (trigger).
--
-- La liste passe par une RPC (colonnes limitées, sans téléphone du client) : la RLS
-- de orders reste « un livreur ne lit que SES commandes » (migration 204).
--
-- Dépend de : 204 (rôle livreur, livreurs.user_id, _member_role), 205 (_post_shop_alert).

-- ── 1. Colonnes ────────────────────────────────────────────────────────────
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS livreur_claim_id   UUID REFERENCES public.livreurs(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS livreur_claimed_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_orders_livreur_claim
  ON public.orders (livreur_claim_id)
  WHERE livreur_claim_id IS NOT NULL;

-- Plafond des commandes en cours par livreur
CREATE OR REPLACE FUNCTION public._livreur_claim_limit()
RETURNS int LANGUAGE sql IMMUTABLE AS $$ SELECT 3 $$;

-- ── 2. Fiche livreur de l'appelant dans un établissement ─────────────────
-- NULL si l'appelant n'est pas livreur de cet établissement (ou sans fiche active).
CREATE OR REPLACE FUNCTION public._my_livreur_id(p_business_id UUID)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT l.id
    FROM livreurs l
    JOIN business_members bm
      ON bm.business_id = l.business_id AND bm.user_id = l.user_id AND bm.role = 'livreur'
   WHERE l.business_id = p_business_id
     AND l.user_id = auth.uid()
     AND l.is_active
   ORDER BY l.created_at
   LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public._my_livreur_id(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._my_livreur_id(uuid) TO authenticated, service_role;

-- Commandes en cours d'un livreur : main levée ou attribuée, ni annulée ni
-- « Payée · Livrée ». Une main levée sur une commande attribuée à un autre ne
-- compte pas (le trigger l'efface de toute façon).
CREATE OR REPLACE FUNCTION public._livreur_open_count(p_livreur_id UUID)
RETURNS int
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT count(*)::int
    FROM orders o
   WHERE (o.livreur_id = p_livreur_id
          OR (o.livreur_claim_id = p_livreur_id AND o.livreur_id IS NULL))
     AND o.status IN ('pending', 'paid')
     AND NOT (o.status = 'paid' AND o.delivery_status = 'delivered');
$$;

REVOKE ALL ON FUNCTION public._livreur_open_count(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._livreur_open_count(uuid) TO service_role;

-- ── 3. Liste pour le livreur ───────────────────────────────────────────────
-- Commandes à livrer de la boutique, pas encore attribuées, des 7 derniers jours.
CREATE OR REPLACE FUNCTION public.livreur_claimable_orders(p_business_id UUID)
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
  v_me    uuid := public._my_livreur_id(p_business_id);
  v_count int;
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux livreurs de cet établissement'
      USING ERRCODE = 'insufficient_privilege';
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
   ORDER BY o.created_at ASC
   LIMIT 100;
END;
$$;

REVOKE ALL ON FUNCTION public.livreur_claimable_orders(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_claimable_orders(uuid) TO authenticated, service_role;

-- ── 4. Lever / baisser la main ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.claim_order_delivery(p_order_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
  v_me    uuid;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;

  v_me := public._my_livreur_id(v_order.business_id);
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux livreurs de cet établissement'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF v_order.livreur_claim_id = v_me THEN
    RETURN; -- déjà levée : idempotent
  END IF;

  IF v_order.delivery_type IS DISTINCT FROM 'delivery'
     OR v_order.status NOT IN ('pending', 'paid')
     OR v_order.delivery_status NOT IN ('pending', 'picking')
     OR v_order.livreur_id IS NOT NULL THEN
    RAISE EXCEPTION 'COMMANDE_PLUS_DISPONIBLE: cette commande est déjà attribuée ou close';
  END IF;

  IF v_order.livreur_claim_id IS NOT NULL THEN
    RAISE EXCEPTION 'COMMANDE_DEJA_PRISE: un autre livreur s''en charge déjà';
  END IF;

  -- Sérialise les mains levées d'un même livreur (deux taps simultanés)
  PERFORM 1 FROM livreurs WHERE id = v_me FOR UPDATE;
  IF public._livreur_open_count(v_me) >= public._livreur_claim_limit() THEN
    RAISE EXCEPTION 'LIMITE_LIVRAISONS: vous avez déjà % commandes en cours. Terminez-en une (payée et livrée) avant d''en prendre une autre.',
      public._livreur_claim_limit();
  END IF;

  UPDATE orders
     SET livreur_claim_id   = v_me,
         livreur_claimed_at = NOW(),
         updated_at         = NOW()
   WHERE id = p_order_id;

  PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_claim', 'orderId', p_order_id));
END;
$$;

REVOKE ALL ON FUNCTION public.claim_order_delivery(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_order_delivery(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.release_order_claim(p_order_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
  v_me    uuid;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  v_me := public._my_livreur_id(v_order.business_id);
  IF v_me IS NULL OR v_order.livreur_claim_id IS DISTINCT FROM v_me THEN
    RETURN;
  END IF;
  IF v_order.livreur_id IS NOT NULL THEN
    RAISE EXCEPTION 'COMMANDE_PLUS_DISPONIBLE: la commande vous est déjà attribuée, voyez avec la boutique';
  END IF;
  UPDATE orders
     SET livreur_claim_id = NULL, livreur_claimed_at = NULL, updated_at = NOW()
   WHERE id = p_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.release_order_claim(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.release_order_claim(uuid) TO authenticated, service_role;

-- ── 5. Attribuée à un autre : la main levée tombe ─────────────────────────
CREATE OR REPLACE FUNCTION public._orders_clear_livreur_claim()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.livreur_id IS NOT NULL
     AND NEW.livreur_claim_id IS NOT NULL
     AND NEW.livreur_id <> NEW.livreur_claim_id THEN
    NEW.livreur_claim_id   := NULL;
    NEW.livreur_claimed_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_orders_clear_livreur_claim ON public.orders;
CREATE TRIGGER trg_orders_clear_livreur_claim
  BEFORE UPDATE OF livreur_id ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public._orders_clear_livreur_claim();

-- ── 6. Retirer le livreur d'une commande préparée : elle reste « Préparée » ─
-- (migration 204 la ramenait « à préparer » ; depuis, Préparer vient avant Attribuer)
CREATE OR REPLACE FUNCTION public.assign_order_livreur(p_order_id UUID, p_livreur_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;

  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Cette commande est déjà livrée ou close';
  END IF;

  IF p_livreur_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM livreurs WHERE id = p_livreur_id AND business_id = v_order.business_id AND is_active
  ) THEN
    RAISE EXCEPTION 'Livreur introuvable ou désactivé';
  END IF;

  UPDATE orders
     SET livreur_id      = p_livreur_id,
         delivery_status = CASE
                             WHEN p_livreur_id IS NULL AND delivery_status IN ('assigned', 'out_for_delivery')
                               THEN 'picking'
                             WHEN p_livreur_id IS NOT NULL AND delivery_status IN ('pending', 'picking')
                               THEN 'assigned'
                             ELSE delivery_status
                           END,
         out_for_delivery_at = CASE WHEN p_livreur_id IS NULL THEN NULL ELSE out_for_delivery_at END,
         updated_at      = NOW()
   WHERE id = p_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_order_livreur(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_order_livreur(uuid, uuid) TO authenticated, service_role;
