-- ============================================================================
-- Migration 213 : code de livraison (preuve de remise)
--
-- Chaque commande en ligne à livrer reçoit un code à 4 chiffres, montré au CLIENT
-- seulement (get_boutique_order, notification « Commande en route »). Il le donne
-- au livreur une fois la commande en main ; « Livrée » est alors prouvée. Sans le
-- code, la commande peut quand même être livrée, avec un motif : on ne bloque pas
-- un livreur devant une porte, mais c'est écrit dans le dossier.
--
--   handover_check : code      = validée par le code du client
--                    no_code   = livrée sans le code, motif dans handover_note
--                    unchecked = code jamais demandé (ancienne version de l'app,
--                                livraison groupée, modification directe)
--
-- confirm_order_delivery ne change pas : les anciennes versions continuent de
-- marcher. Les commandes déjà passées n'ont pas de code : rien ne change pour elles.
-- « Code de livraison », jamais « code de remise » : le client lirait « réduction ».
-- ============================================================================

-- ── 1. Codes ────────────────────────────────────────────────────────────────
-- Table à part, sans policy : sur orders, la boutique et le livreur le liraient.
CREATE TABLE IF NOT EXISTS public.order_delivery_codes (
  order_id       uuid        PRIMARY KEY REFERENCES public.orders(id) ON DELETE CASCADE,
  code           text        NOT NULL CHECK (code ~ '^[0-9]{4}$'),
  wrong_attempts smallint    NOT NULL DEFAULT 0,
  outcome        text        CHECK (outcome IN ('code', 'no_code', 'unchecked')),
  note           text,
  created_at     timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.order_delivery_codes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.order_delivery_codes FROM PUBLIC, anon, authenticated;
GRANT  ALL ON TABLE public.order_delivery_codes TO service_role;

-- Résultat lisible par la boutique (le code, lui, ne l'est jamais)
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS handover_check text;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS handover_note  text;

CREATE OR REPLACE FUNCTION public._create_delivery_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- gen_random_uuid : aléa cryptographique, random() serait prévisible
  INSERT INTO order_delivery_codes (order_id, code)
  VALUES (NEW.id, lpad((('x' || substr(md5(gen_random_uuid()::text), 1, 7))::bit(28)::int % 10000)::text, 4, '0'))
  ON CONFLICT (order_id) DO NOTHING;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- Sans code, la commande se livre comme avant : ne jamais bloquer la vente
  RAISE WARNING 'Code de livraison non créé : %', SQLERRM;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._create_delivery_code() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_delivery_code ON public.orders;
CREATE TRIGGER trg_orders_delivery_code
  AFTER INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.source = 'boutique' AND NEW.delivery_type = 'delivery')
  EXECUTE FUNCTION public._create_delivery_code();

-- ── 2. Journal de support (migration 210) : deux événements de plus ─────────
ALTER TABLE public.support_events DROP CONSTRAINT IF EXISTS support_events_event_check;
ALTER TABLE public.support_events ADD  CONSTRAINT support_events_event_check CHECK (event IN
  ('changed', 'deleted', 'payment_changed', 'payment_deleted', 'note', 'handover', 'handover_wrong_code'));

-- Toute livraison d'une commande qui a un code laisse une trace, quel que soit le
-- chemin (nouvelle ou ancienne version, web, UPDATE direct). Le résultat vient de
-- order_delivery_codes, que la boutique ne peut pas écrire.
CREATE OR REPLACE FUNCTION public._record_handover()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code order_delivery_codes%ROWTYPE;
BEGIN
  UPDATE order_delivery_codes SET outcome = COALESCE(outcome, 'unchecked')
   WHERE order_id = NEW.id RETURNING * INTO v_code;
  IF FOUND THEN
    NEW.handover_check := v_code.outcome;
    NEW.handover_note  := v_code.note;
    PERFORM public._support_log(NEW.business_id, 'order', NEW.id, 'handover',
      jsonb_strip_nulls(jsonb_build_object(
        'check', v_code.outcome, 'reason', v_code.note, 'wrong_attempts', nullif(v_code.wrong_attempts, 0))));
  END IF;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Preuve de livraison non enregistrée : %', SQLERRM;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._record_handover() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_record_handover ON public.orders;
CREATE TRIGGER trg_orders_record_handover
  BEFORE UPDATE OF delivery_status ON public.orders
  FOR EACH ROW
  WHEN (NEW.delivery_status = 'delivered' AND OLD.delivery_status IS DISTINCT FROM NEW.delivery_status)
  EXECUTE FUNCTION public._record_handover();

-- ── 3. « Livrée » avec le code ──────────────────────────────────────────────
-- Renvoie { ok: true } ou { ok: false, error: code_required | wrong_code,
-- attempts_left }. Un code faux est RENVOYÉ, pas levé : une exception annulerait
-- le compteur d'essais. À 0 essai restant, seule la livraison motivée reste.
CREATE OR REPLACE FUNCTION public.confirm_order_handover(
  p_order_id       uuid,
  p_code           text DEFAULT NULL,
  p_no_code_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  c_max    CONSTANT integer := 5;
  v_order  orders%ROWTYPE;
  v_code   order_delivery_codes%ROWTYPE;
  v_given  text := regexp_replace(COALESCE(p_code, ''), '\D', '', 'g');
  v_reason text := nullif(left(btrim(COALESCE(p_no_code_reason, '')), 120), '');
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable ou déjà livrée';
  END IF;

  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  -- Réponse perdue (réseau) puis second essai par la même personne : déjà fait
  IF v_order.delivery_status = 'delivered' AND v_order.delivered_by = auth.uid() THEN
    RETURN jsonb_build_object('ok', true);
  END IF;
  -- Inutile de demander le code d'une commande qui sera refusée juste après
  IF v_order.status NOT IN ('paid', 'pending') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Commande introuvable ou déjà livrée';
  END IF;
  IF v_order.source = 'boutique' AND v_order.delivery_type = 'delivery' AND v_order.status <> 'paid' THEN
    RAISE EXCEPTION 'ENCAISSER_AVANT_LIVRAISON: encaissez la commande avant de la marquer livrée';
  END IF;

  SELECT * INTO v_code FROM order_delivery_codes WHERE order_id = p_order_id FOR UPDATE;
  IF FOUND THEN
    IF v_reason IS NOT NULL THEN
      UPDATE order_delivery_codes SET outcome = 'no_code', note = v_reason WHERE order_id = p_order_id;
    ELSIF v_given = '' OR v_code.wrong_attempts >= c_max THEN
      RETURN jsonb_build_object('ok', false, 'error', 'code_required',
                                'attempts_left', greatest(c_max - v_code.wrong_attempts, 0));
    ELSIF v_given = v_code.code THEN
      UPDATE order_delivery_codes SET outcome = 'code', note = NULL WHERE order_id = p_order_id;
    ELSE
      UPDATE order_delivery_codes SET wrong_attempts = wrong_attempts + 1 WHERE order_id = p_order_id;
      PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'handover_wrong_code',
        jsonb_build_object('attempt', v_code.wrong_attempts + 1));
      RETURN jsonb_build_object('ok', false, 'error', 'wrong_code',
                                'attempts_left', c_max - v_code.wrong_attempts - 1);
    END IF;
  END IF;

  PERFORM public.confirm_order_delivery(p_order_id, auth.uid());
  RETURN jsonb_build_object('ok', true);
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_order_handover(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_order_handover(uuid, text, text) TO authenticated, service_role;

-- ── 4. Lecture par le client (corps 212 + delivery_code) ────────────────────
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
         o.notes, o.created_at
  INTO v_order
  FROM orders o
  WHERE o.payment_token = p_token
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
    'delivery_code',    v_code
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_boutique_order(UUID) TO anon, authenticated, service_role;
