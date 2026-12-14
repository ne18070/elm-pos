-- Migration 219 : argent à remettre par les livreurs
--
-- Espèces encaissées par un compte livreur : il les doit à la boutique jusqu'à ce
-- qu'elle confirme les avoir reçues. Registre livreur_cash_entries :
--   collected : espèces encaissées (trigger sur payments, quel que soit l'écran) ;
--   remitted  : reçues par la boutique (tout ou partie) ;
--   corrected : retirées du compte sans argent reçu (erreur de saisie, dépense), avec motif.
-- Reste à remettre = collected - remitted - corrected. Rien d'antérieur n'est repris.
--
-- Un encaissement fait par la boutique n'est PAS compté : elle confirme avoir l'argent.
-- Mobile money : versé à la boutique, rien à remettre.
--
-- Caisse : les espèces attendues ne comptent plus l'argent encore chez les livreurs, et
-- comptent celui qu'ils remettent pendant la session.
--
-- Dépend de : 033 (caisse), 204 (_member_role, is_my_livreur), 205 (_post_shop_alert), 206 (_my_livreur_id).

CREATE TABLE IF NOT EXISTS public.livreur_cash_entries (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_id uuid          NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  livreur_id  uuid          REFERENCES public.livreurs(id) ON DELETE SET NULL,
  -- Compte du livreur : ses lignes le suivent si sa fiche change (link_livreur_account)
  user_id     uuid          REFERENCES public.users(id) ON DELETE SET NULL,
  kind        text          NOT NULL CHECK (kind IN ('collected', 'remitted', 'corrected')),
  amount      numeric(12,2) NOT NULL CHECK (amount > 0),
  -- La commande peut être supprimée : l'argent, lui, reste dû
  order_id    uuid          REFERENCES public.orders(id) ON DELETE SET NULL,
  order_label text,
  note        text,
  actor_id    uuid          REFERENCES public.users(id) ON DELETE SET NULL,
  actor_name  text,
  created_at  timestamptz   NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS idx_livreur_cash_livreur  ON public.livreur_cash_entries (livreur_id, id DESC);
CREATE INDEX IF NOT EXISTS idx_livreur_cash_business ON public.livreur_cash_entries (business_id, created_at);
CREATE INDEX IF NOT EXISTS idx_livreur_cash_order    ON public.livreur_cash_entries (order_id) WHERE order_id IS NOT NULL;

-- Aucun accès direct : lecture et écriture par les fonctions ci-dessous
ALTER TABLE public.livreur_cash_entries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.livreur_cash_entries FROM anon, authenticated;
GRANT  ALL ON TABLE public.livreur_cash_entries TO service_role;

ALTER TABLE public.cash_sessions ADD COLUMN IF NOT EXISTS livreur_collected numeric(12,2);
ALTER TABLE public.cash_sessions ADD COLUMN IF NOT EXISTS livreur_remitted  numeric(12,2);

-- ── Encaissement en espèces par le livreur de la commande ───────────────────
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
  INSERT INTO livreur_cash_entries (business_id, livreur_id, user_id, kind, amount, order_id, order_label, actor_id, actor_name)
  VALUES (v_order.business_id, v_order.livreur_id, auth.uid(), 'collected', NEW.amount, v_order.id,
          concat_ws(' · ', '#' || upper(left(v_order.id::text, 8)), nullif(btrim(v_order.customer_name), '')),
          auth.uid(), (SELECT full_name FROM users WHERE id = auth.uid()));
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._record_livreur_cash() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_payments_livreur_cash ON public.payments;
CREATE TRIGGER trg_payments_livreur_cash
  AFTER INSERT ON public.payments
  FOR EACH ROW
  WHEN (NEW.method = 'cash')
  EXECUTE FUNCTION public._record_livreur_cash();

-- Compte rattaché à une autre fiche : ce qu'il doit le suit
CREATE OR REPLACE FUNCTION public._livreur_cash_follow_account()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE livreur_cash_entries SET livreur_id = NEW.id
   WHERE business_id = NEW.business_id AND user_id = NEW.user_id AND livreur_id IS DISTINCT FROM NEW.id;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._livreur_cash_follow_account() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreurs_cash_follow_account ON public.livreurs;
CREATE TRIGGER trg_livreurs_cash_follow_account
  AFTER UPDATE OF user_id ON public.livreurs
  FOR EACH ROW
  WHEN (NEW.user_id IS NOT NULL AND NEW.user_id IS DISTINCT FROM OLD.user_id)
  EXECUTE FUNCTION public._livreur_cash_follow_account();

CREATE OR REPLACE FUNCTION public._livreur_cash_balance(p_livreur_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(CASE WHEN kind = 'collected' THEN amount ELSE -amount END), 0)
    FROM livreur_cash_entries WHERE livreur_id = p_livreur_id;
$$;
REVOKE ALL ON FUNCTION public._livreur_cash_balance(uuid) FROM PUBLIC, anon, authenticated;

-- ── Lecture ─────────────────────────────────────────────────────────────────
-- Boutique : livreurs qui ont déjà encaissé des espèces, les plus gros montants d'abord
CREATE OR REPLACE FUNCTION public.livreurs_cash_balances(p_business_id uuid)
RETURNS TABLE (livreur_id uuid, name text, balance numeric)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_order_access(p_business_id);
  RETURN QUERY
  SELECT l.id, l.name, public._livreur_cash_balance(l.id) AS due
    FROM livreurs l
   WHERE l.business_id = p_business_id
     AND EXISTS (SELECT 1 FROM livreur_cash_entries e WHERE e.livreur_id = l.id)
   ORDER BY due DESC, l.name;
END;
$$;
REVOKE ALL ON FUNCTION public.livreurs_cash_balances(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreurs_cash_balances(uuid) TO authenticated, service_role;

-- Compte d'un livreur : par la boutique, ou le sien (p_livreur_id absent). NULL : pas livreur.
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
  END IF;
  SELECT * INTO v_livreur FROM livreurs
   WHERE id = COALESCE(p_livreur_id, public._my_livreur_id(p_business_id)) AND business_id = p_business_id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'livreur_id', v_livreur.id,
    'name',       v_livreur.name,
    'balance',    public._livreur_cash_balance(v_livreur.id),
    'entries',    COALESCE((
      SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id DESC) FROM (
        SELECT e.id, e.kind, e.amount, e.order_id, e.order_label, e.note, e.actor_name, e.created_at
          FROM livreur_cash_entries e WHERE e.livreur_id = v_livreur.id ORDER BY e.id DESC LIMIT 60
      ) x), '[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION public.livreur_cash_statement(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_cash_statement(uuid, uuid) TO authenticated, service_role;

-- ── La boutique a reçu l'argent (ou corrige, avec un motif) ─────────────────
-- p_balance : le montant affiché. S'il a changé entre-temps (nouvel encaissement, double
-- appui, confirmation sur un autre poste), rien n'est enregistré. Renvoie le reste dû.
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
  v_role    text;
  v_entry   bigint;
BEGIN
  -- Verrou : deux confirmations en même temps ne peuvent pas compter double
  SELECT * INTO v_livreur FROM livreurs WHERE id = p_livreur_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Livreur introuvable';
  END IF;
  PERFORM public._assert_order_access(v_livreur.business_id);

  IF v_reason IS NOT NULL THEN
    v_role := public._member_role(v_livreur.business_id);
    IF v_role IS NOT NULL AND v_role NOT IN ('owner', 'admin', 'manager') THEN
      RAISE EXCEPTION 'ACCES_REFUSE: correction réservée aux responsables de la boutique'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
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
  VALUES (v_livreur.business_id, p_livreur_id, v_livreur.user_id,
          CASE WHEN v_reason IS NULL THEN 'remitted' ELSE 'corrected' END, v_amount, v_reason,
          auth.uid(), (SELECT full_name FROM users WHERE id = auth.uid()))
  RETURNING id INTO v_entry;

  -- Le livreur reçoit la confirmation : c'est son reçu
  PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_cash', 'entryId', v_entry));
  RETURN v_balance - v_amount;
END;
$$;
REVOKE ALL ON FUNCTION public.settle_livreur_cash(uuid, numeric, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.settle_livreur_cash(uuid, numeric, numeric, text) TO authenticated, service_role;

-- ── Caisse ──────────────────────────────────────────────────────────────────
-- collected : espèces des livreurs parmi les ventes comptées par la session (mêmes
-- conditions que total_cash) ; remitted : remises pendant la session.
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
     AND CASE WHEN p_kind = 'collected' THEN o.status = 'paid' AND o.created_at >= p_opened_at
              ELSE e.created_at >= p_opened_at END;
$$;
REVOKE ALL ON FUNCTION public._session_livreur_cash(uuid, timestamptz, text) FROM PUBLIC, anon, authenticated;

-- Corps de la migration 033, avec les livreurs
CREATE OR REPLACE FUNCTION public.get_session_live_summary(p_session_id uuid)
RETURNS json
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_session      public.cash_sessions;
  v_result       json;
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

  SELECT json_build_object(
    'total_sales',   COALESCE(SUM(o.total), 0) + v_h_total + v_s_total,
    'total_cash',    COALESCE(SUM(p.amount) FILTER (WHERE p.method = 'cash'),         0) + v_h_cash   + v_s_cash,
    'total_card',    COALESCE(SUM(p.amount) FILTER (WHERE p.method = 'card'),         0) + v_h_card   + v_s_card,
    'total_mobile',  COALESCE(SUM(p.amount) FILTER (WHERE p.method = 'mobile_money'), 0) + v_h_mobile + v_s_mobile,
    'total_orders',  COUNT(DISTINCT o.id),
    'total_refunds', v_refunds,
    'livreur_collected', public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'collected'),
    'livreur_remitted',  public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'remitted')
  )
  INTO v_result
  FROM public.orders o
  JOIN public.payments p ON p.order_id = o.id
  WHERE o.business_id = v_session.business_id
    AND o.status      = 'paid'
    AND o.created_at >= v_session.opened_at;

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.close_cash_session(
  p_session_id  uuid,
  p_actual_cash numeric,
  p_notes       text DEFAULT NULL
)
RETURNS public.cash_sessions
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_session  public.cash_sessions;
  v_sales    numeric(12,2);
  v_cash     numeric(12,2);
  v_card     numeric(12,2);
  v_mobile   numeric(12,2);
  v_orders   integer;
  v_refunds  numeric(12,2);
  v_h_cash   numeric(12,2) := 0;
  v_h_card   numeric(12,2) := 0;
  v_h_mobile numeric(12,2) := 0;
  v_h_total  numeric(12,2) := 0;
  v_s_cash   numeric(12,2) := 0;
  v_s_card   numeric(12,2) := 0;
  v_s_mobile numeric(12,2) := 0;
  v_s_total  numeric(12,2) := 0;
  v_expected numeric(12,2);
  v_l_collected numeric(12,2);
  v_l_remitted  numeric(12,2);
BEGIN
  SELECT * INTO v_session
  FROM public.cash_sessions
  WHERE id = p_session_id AND status = 'open';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session introuvable ou déjà clôturée.';
  END IF;

  -- Ventes boutique / caisse
  SELECT
    COALESCE(SUM(o.total), 0),
    COALESCE(SUM(p.amount) FILTER (WHERE p.method = 'cash'),         0),
    COALESCE(SUM(p.amount) FILTER (WHERE p.method = 'card'),         0),
    COALESCE(SUM(p.amount) FILTER (WHERE p.method = 'mobile_money'), 0),
    COUNT(DISTINCT o.id)
  INTO v_sales, v_cash, v_card, v_mobile, v_orders
  FROM public.orders o
  JOIN public.payments p ON p.order_id = o.id
  WHERE o.business_id = v_session.business_id
    AND o.status      = 'paid'
    AND o.created_at >= v_session.opened_at;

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
  JOIN public.orders o ON o.id = r.order_id
  WHERE o.business_id  = v_session.business_id
    AND r.refunded_at >= v_session.opened_at;

  -- Livreurs (219) : leurs espèces ne sont dans la caisse qu'une fois remises
  v_l_collected := public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'collected');
  v_l_remitted  := public._session_livreur_cash(v_session.business_id, v_session.opened_at, 'remitted');

  v_expected := v_session.opening_amount + v_cash + v_h_cash + v_s_cash - v_refunds - v_l_collected + v_l_remitted;

  UPDATE public.cash_sessions SET
    status        = 'closed',
    closed_by     = auth.uid(),
    closed_at     = now(),
    total_sales   = v_sales  + v_h_total  + v_s_total,
    total_cash    = v_cash   + v_h_cash   + v_s_cash,
    total_card    = v_card   + v_h_card   + v_s_card,
    total_mobile  = v_mobile + v_h_mobile + v_s_mobile,
    total_orders  = v_orders,
    total_refunds = v_refunds,
    livreur_collected = v_l_collected,
    livreur_remitted  = v_l_remitted,
    expected_cash = v_expected,
    actual_cash   = p_actual_cash,
    difference    = p_actual_cash - v_expected,
    notes         = p_notes
  WHERE id = p_session_id
  RETURNING * INTO v_session;

  RETURN v_session;
END;
$$;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO service_role;
NOTIFY pgrst, 'reload schema';
