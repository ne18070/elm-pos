-- ============================================================================
-- Migration 222 : caisse, acomptes reçus et acomptes rendus
--
-- Les espèces attendues ne comptaient que les commandes créées ET soldées pendant la
-- session. Un acompte, ou le solde d'une commande d'un autre jour, entrait dans le tiroir
-- sans être attendu (excédent) ; rendu plus tard à l'annulation, il en sortait sans être
-- déduit (déficit).
--
-- Deux montants de plus, sans changer « Ventes espèces » ni « Total ventes » :
--   deposits_cash  espèces reçues pendant la session sur une commande encore en attente,
--                  ou créée avant la session
--   returned_cash  espèces reçues avant la session, rendues parce que la commande a été
--                  annulée pendant la session
-- Attendu = fond + ventes espèces − remboursements − encaissé par les livreurs + remis par
-- eux + deposits_cash − returned_cash (web : expectedCashOf, même calcul).
--
-- À appliquer APRÈS la 220, puis déployer le web. Les sessions déjà clôturées ne changent
-- pas. Rejouable.
-- ============================================================================

-- ── 1. Date d'annulation ──────────────────────────────────────────────────
-- updated_at bouge encore après l'annulation (un livreur qui retire sa main levée) : la
-- commande serait déduite une seconde fois, d'une autre session.
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS cancelled_at timestamptz;
COMMENT ON COLUMN public.orders.cancelled_at IS 'Date d''annulation (trigger trg_orders_cancelled_at), NULL sinon.';

CREATE OR REPLACE FUNCTION public._orders_set_cancelled_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.cancelled_at := CASE WHEN NEW.status = 'cancelled' THEN now() END;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._orders_set_cancelled_at() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_cancelled_at ON public.orders;
CREATE TRIGGER trg_orders_cancelled_at
  BEFORE UPDATE OF status ON public.orders
  FOR EACH ROW
  WHEN (NEW.status IS DISTINCT FROM OLD.status)
  EXECUTE FUNCTION public._orders_set_cancelled_at();

UPDATE public.orders SET cancelled_at = updated_at WHERE status = 'cancelled' AND cancelled_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_orders_cancelled
  ON public.orders (business_id, cancelled_at) WHERE cancelled_at IS NOT NULL;

-- ── 2. Mouvements d'espèces hors ventes de la session ─────────────────────
ALTER TABLE public.cash_sessions ADD COLUMN IF NOT EXISTS deposits_cash numeric(12,2);
ALTER TABLE public.cash_sessions ADD COLUMN IF NOT EXISTS returned_cash numeric(12,2);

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
                  OR (e.payment_id IS NULL AND e.order_id = p.order_id AND e.amount = p.amount)))),
    (SELECT COALESCE(SUM(p.amount), 0)
       FROM orders o
       JOIN payments p ON p.order_id = o.id
      WHERE o.business_id = p_business_id
        AND o.status = 'cancelled'
        AND o.cancelled_at >= p_opened_at
        AND p.method IN ('cash', 'partial')
        AND p.paid_at < p_opened_at);
$$;
REVOKE ALL ON FUNCTION public._session_cash_moves(uuid, timestamptz) FROM PUBLIC, anon, authenticated;

-- ── 3. Suivi et clôture : corps de la 220 + les deux montants ─────────────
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

  -- Acomptes et soldes reçus, argent rendu sur les commandes annulées
  SELECT * INTO v_moves FROM public._session_cash_moves(v_session.business_id, v_session.opened_at);

  RETURN json_build_object(
    'total_sales',   v_sales.sales  + v_h_total  + v_s_total,
    'total_cash',    v_sales.cash   + v_h_cash   + v_s_cash,
    'total_card',    v_sales.card   + v_h_card   + v_s_card,
    'total_mobile',  v_sales.mobile + v_h_mobile + v_s_mobile,
    'total_orders',  v_sales.orders_count,
    'total_refunds', v_refunds,
    'livreur_collected', public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'collected'),
    'livreur_remitted',  public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'remitted'),
    'deposits_cash',     v_moves.deposits,
    'returned_cash',     v_moves.returned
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
                - (v_s->>'livreur_collected')::numeric + (v_s->>'livreur_remitted')::numeric
                + (v_s->>'deposits_cash')::numeric - (v_s->>'returned_cash')::numeric;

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
    deposits_cash = (v_s->>'deposits_cash')::numeric,
    returned_cash = (v_s->>'returned_cash')::numeric,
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
