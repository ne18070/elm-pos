-- ============================================================================
-- Migration 229 : les frais de livraison reviennent au livreur (réglage par livreur)
--
-- livreurs.keeps_delivery_fee, désactivé par défaut : sans lui, rien ne change. Une même boutique
-- peut avoir des livreurs salariés et des livreurs payés à la course. Modifiable par les
-- responsables seulement (policy « livreurs: manager write »), jamais par le livreur.
-- Activé, à chaque commande livrée les frais de livraison sont retirés de ce que le livreur
-- doit remettre (registre 219) :
--   fee  : frais gardés par le livreur, une ligne par commande, écrite à « Livrée » ;
--   paid : payé au livreur par la boutique, en espèces de la caisse ou en mobile money.
-- Reste à remettre = encaissé - remis - corrigé - frais + payé. Négatif : la boutique doit de
-- l'argent au livreur (commande payée d'avance, ou encaissée par la boutique) ; c'est déduit de
-- ses prochaines espèces, ou payé avec pay_livreur.
--
-- Commande de 500 dont 200 de livraison : encaissée en espèces par le livreur, il doit 300 ;
-- payée d'avance, la boutique lui doit 200.
--
-- Non rétroactif : le réglage compte au moment de « Livrée ». Livraison gratuite ou non aboutie :
-- rien. Commande remboursée ou annulée après la livraison : les frais restent au livreur.
--
-- Caisse : livreur_remitted = remis par les livreurs MOINS payé en espèces aux livreurs. Le calcul
-- des espèces attendues (222) ne change pas.
--
-- Comptabilité (sync_livreurs_accounting, au clic sur « Synchroniser ») : 571 = tiroir + ce que
-- doivent les livreurs.
--   frais gardés          : débit 612 Transports sur ventes / crédit 571, au jour de la livraison ;
--   payé en espèces       : aucune écriture (le tiroir baisse, la dette du livreur remonte) ;
--   payé en mobile money  : débit 571 / crédit 576.
--
-- À appliquer APRÈS la 224, et AVANT de déployer le web et l'appli. Rejouable.
-- ============================================================================

ALTER TABLE public.livreurs
  ADD COLUMN IF NOT EXISTS keeps_delivery_fee boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN public.livreurs.keeps_delivery_fee IS
  'Les frais de livraison des commandes qu''il livre lui reviennent (migration 229)';

-- Première version de cette migration : réglage par boutique. Repris sur ses livreurs, puis retiré.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'businesses'
                AND column_name = 'livreur_keeps_delivery_fee') THEN
    EXECUTE 'UPDATE public.livreurs l SET keeps_delivery_fee = true
               FROM public.businesses b WHERE b.id = l.business_id AND b.livreur_keeps_delivery_fee';
    EXECUTE 'ALTER TABLE public.businesses DROP COLUMN livreur_keeps_delivery_fee';
  END IF;
END;
$$;

ALTER TABLE public.livreur_cash_entries DROP CONSTRAINT IF EXISTS livreur_cash_entries_kind_check;
ALTER TABLE public.livreur_cash_entries ADD CONSTRAINT livreur_cash_entries_kind_check
  CHECK (kind IN ('collected', 'remitted', 'corrected', 'declared', 'fee', 'paid'));
ALTER TABLE public.livreur_cash_entries
  -- Mode d'un paiement au livreur (kind 'paid')
  ADD COLUMN IF NOT EXISTS method text CHECK (method IN ('cash', 'mobile_money')),
  -- Identifiant de l'écriture comptable (journal_entries.source_id est un uuid)
  ADD COLUMN IF NOT EXISTS uid    uuid NOT NULL DEFAULT gen_random_uuid();
-- Une seule fois par commande
CREATE UNIQUE INDEX IF NOT EXISTS uq_livreur_cash_fee_order
  ON public.livreur_cash_entries (order_id) WHERE kind = 'fee';

-- ── Effet d'une ligne sur ce que le livreur doit ────────────────────────────
CREATE OR REPLACE FUNCTION public._livreur_cash_signed(p_kind text, p_amount numeric)
RETURNS numeric
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT CASE WHEN p_kind IN ('collected', 'paid') THEN p_amount WHEN p_kind = 'declared' THEN 0 ELSE -p_amount END;
$$;
REVOKE ALL ON FUNCTION public._livreur_cash_signed(text, numeric) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._livreur_cash_balance(p_livreur_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(public._livreur_cash_signed(kind, amount)), 0)
    FROM livreur_cash_entries WHERE livreur_id = p_livreur_id;
$$;

-- Compte à inscrire sur une nouvelle ligne : celui de la fiche, sinon le dernier qui l'a eue
-- (règle de settle_livreur_cash, 220). NULL : la fiche n'a jamais eu de compte.
CREATE OR REPLACE FUNCTION public._livreur_cash_user(p_livreur_id uuid)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE((SELECT user_id FROM livreurs WHERE id = p_livreur_id),
                  (SELECT e.user_id FROM livreur_cash_entries e
                    WHERE e.livreur_id = p_livreur_id AND e.user_id IS NOT NULL
                    ORDER BY e.id DESC LIMIT 1));
$$;
REVOKE ALL ON FUNCTION public._livreur_cash_user(uuid) FROM PUBLIC, anon, authenticated;

-- ── Commande livrée : les frais reviennent au livreur ───────────────────────
CREATE OR REPLACE FUNCTION public._record_livreur_fee()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- La note sert aux anciennes versions de l'appli, qui affichent « Corrigé · <note> »
  INSERT INTO livreur_cash_entries (business_id, livreur_id, user_id, kind, amount, order_id, order_label, note,
                                    actor_id, actor_name)
  SELECT NEW.business_id, NEW.livreur_id, public._livreur_cash_user(NEW.livreur_id), 'fee', NEW.delivery_fee, NEW.id,
         concat_ws(' · ', '#' || upper(left(NEW.id::text, 8)), nullif(btrim(NEW.customer_name), '')),
         'Frais de livraison gardés', u.id, u.full_name
    FROM livreurs l
    LEFT JOIN users u ON u.id = auth.uid()
   WHERE l.id = NEW.livreur_id AND l.keeps_delivery_fee
  ON CONFLICT DO NOTHING;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._record_livreur_fee() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_livreur_fee ON public.orders;
CREATE TRIGGER trg_orders_livreur_fee
  AFTER UPDATE OF delivery_status ON public.orders
  FOR EACH ROW
  WHEN (NEW.delivery_status = 'delivered' AND OLD.delivery_status IS DISTINCT FROM 'delivered'
        AND NEW.delivery_type = 'delivery' AND NEW.livreur_id IS NOT NULL AND NEW.delivery_fee > 0)
  EXECUTE FUNCTION public._record_livreur_fee();

-- ── La boutique paie le livreur ─────────────────────────────────────────────
-- Même garde-fou que settle_livreur_cash : p_balance est le montant affiché (négatif), rien n'est
-- enregistré s'il a changé entre-temps. Renvoie le nouveau solde.
CREATE OR REPLACE FUNCTION public.pay_livreur(
  p_livreur_id uuid,
  p_amount     numeric,
  p_balance    numeric,
  p_method     text
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_livreur livreurs%ROWTYPE;
  v_amount  numeric := round(p_amount, 2);
  v_balance numeric;
  v_entry   bigint;
BEGIN
  SELECT * INTO v_livreur FROM livreurs WHERE id = p_livreur_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Livreur introuvable';
  END IF;
  PERFORM public._assert_order_access(v_livreur.business_id);
  IF p_method IS NULL OR p_method NOT IN ('cash', 'mobile_money') THEN
    RAISE EXCEPTION 'Choisissez espèces ou mobile money.';
  END IF;

  v_balance := public._livreur_cash_balance(p_livreur_id);
  IF p_balance IS NULL OR abs(p_balance - v_balance) > 0.01 THEN
    RAISE EXCEPTION 'Le montant à payer vient de changer. Actualisez puis recommencez.';
  END IF;
  -- NOT BETWEEN refuse aussi NaN
  IF v_amount IS NULL OR v_amount NOT BETWEEN 0.01 AND -v_balance THEN
    RAISE EXCEPTION 'Indiquez un montant entre 1 et ce que vous devez au livreur.';
  END IF;

  INSERT INTO livreur_cash_entries (business_id, livreur_id, user_id, kind, method, amount, note, actor_id, actor_name)
  VALUES (v_livreur.business_id, p_livreur_id, public._livreur_cash_user(p_livreur_id), 'paid', p_method, v_amount,
          'Payé au livreur', auth.uid(), (SELECT full_name FROM users WHERE id = auth.uid()))
  RETURNING id INTO v_entry;

  -- Le livreur est prévenu : c'est son reçu
  PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_cash', 'entryId', v_entry));
  RETURN v_balance + v_amount;
END;
$$;
REVOKE ALL ON FUNCTION public.pay_livreur(uuid, numeric, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.pay_livreur(uuid, numeric, numeric, text) TO authenticated, service_role;

-- ── Comptes et fiches (corps 220) ───────────────────────────────────────────
-- Une fiche sans compte gagne maintenant des frais : lui rattacher un compte est permis, c'est le
-- même livreur. Reste refusé : la fiche d'un autre compte (ou d'un compte supprimé) non soldée.
CREATE OR REPLACE FUNCTION public._livreur_cash_keep_debtor()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (SELECT COALESCE(SUM(public._livreur_cash_signed(kind, amount)), 0)
        FROM livreur_cash_entries
       WHERE livreur_id = NEW.id AND user_id IS DISTINCT FROM NEW.user_id) <> 0
     AND EXISTS (SELECT 1 FROM livreur_cash_entries
                  WHERE livreur_id = NEW.id
                    AND (user_id <> NEW.user_id OR (user_id IS NULL AND kind IN ('collected', 'declared')))) THEN
    RAISE EXCEPTION 'Le compte de ce livreur n''est pas soldé. Réglez-le avant d''en rattacher un autre.';
  END IF;
  RETURN NEW;
END;
$$;

-- Le compte emporte ses lignes, et reprend celles de la fiche gagnées sans compte
CREATE OR REPLACE FUNCTION public._livreur_cash_follow_account()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE livreur_cash_entries SET livreur_id = NEW.id, user_id = NEW.user_id
   WHERE business_id = NEW.business_id
     AND ((user_id = NEW.user_id AND livreur_id IS DISTINCT FROM NEW.id)
       OR (user_id IS NULL AND livreur_id = NEW.id));
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public._livreur_cash_block_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_balance numeric := public._livreur_cash_balance(OLD.id);
BEGIN
  IF v_balance <> 0 AND EXISTS (SELECT 1 FROM businesses WHERE id = OLD.business_id) THEN
    IF v_balance > 0 THEN
      RAISE EXCEPTION 'Ce livreur a encore de l''argent à vous remettre. Réglez son compte avant de le supprimer.';
    END IF;
    RAISE EXCEPTION 'Vous devez encore de l''argent à ce livreur. Payez-le avant de le supprimer.';
  END IF;
  RETURN OLD;
END;
$$;

-- ── Lecture (corps 220, + method, + keeps_delivery_fee) ─────────────────────
-- Livreurs actifs même sans mouvement : le réglage se fait depuis cette liste dans l'appli
DROP FUNCTION IF EXISTS public.livreurs_cash_balances(uuid);
CREATE FUNCTION public.livreurs_cash_balances(p_business_id uuid)
RETURNS TABLE (livreur_id uuid, name text, balance numeric, declared_7d numeric, keeps_delivery_fee boolean)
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
                      AND d.created_at > now() - INTERVAL '7 days'), 0),
         l.keeps_delivery_fee
    FROM livreurs l
   WHERE l.business_id = p_business_id
     AND (l.is_active OR EXISTS (SELECT 1 FROM livreur_cash_entries e WHERE e.livreur_id = l.id))
   ORDER BY due DESC, l.name;
END;
$$;
REVOKE ALL ON FUNCTION public.livreurs_cash_balances(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreurs_cash_balances(uuid) TO authenticated, service_role;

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
    'keeps_delivery_fee', v_livreur.keeps_delivery_fee,
    'entries',    COALESCE((
      SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id DESC) FROM (
        SELECT e.id, e.kind, e.method, e.amount, e.order_id, e.order_label, e.note, e.actor_name, e.created_at,
               (e.kind = 'declared' AND e.requalified_at IS NULL AND e.payment_id IS NOT NULL) AS requalifiable
          FROM livreur_cash_entries e WHERE e.livreur_id = v_livreur.id ORDER BY e.id DESC LIMIT 60
      ) x), '[]'::jsonb));
END;
$$;

-- ── Caisse (corps 220) ──────────────────────────────────────────────────────
-- remitted : remis par les livreurs, moins ce qui leur est payé en espèces (peut être négatif)
CREATE OR REPLACE FUNCTION public._session_livreur_cash(p_business_id uuid, p_opened_at timestamptz, p_kind text)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(CASE WHEN e.kind = 'paid' THEN -e.amount ELSE e.amount END), 0)
    FROM livreur_cash_entries e
    LEFT JOIN orders o ON o.id = e.order_id
   WHERE e.business_id = p_business_id
     AND (e.kind = p_kind OR (p_kind = 'remitted' AND e.kind = 'paid' AND e.method = 'cash'))
     AND CASE WHEN p_kind = 'collected' THEN o.status IN ('paid', 'refunded') AND o.created_at >= p_opened_at
              ELSE e.created_at >= p_opened_at END;
$$;

-- ── Comptabilité ────────────────────────────────────────────────────────────
ALTER TABLE public.journal_entries DROP CONSTRAINT IF EXISTS journal_entries_source_check;
ALTER TABLE public.journal_entries ADD CONSTRAINT journal_entries_source_check
  CHECK (source IN (
    'manual', 'order', 'stock', 'refund', 'adjustment',
    'hotel', 'voiture', 'honoraires', 'service_order', 'rental', 'livreur'
  ));

-- Écritures : source 'livreur', source_id = livreur_cash_entries.uid
CREATE OR REPLACE FUNCTION public.sync_livreurs_accounting(p_business_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  PERFORM public._assert_order_access(p_business_id);
  PERFORM pg_advisory_xact_lock(hashtext('sync_livreurs_accounting'), hashtext(p_business_id::text));

  WITH todo AS (
    SELECT e.uid, e.kind, e.amount, e.created_at::date AS entry_date, split_part(e.order_label, ' · ', 1) AS ref,
           e.order_label, COALESCE(l.name, 'livreur') AS livreur
      FROM livreur_cash_entries e
      LEFT JOIN livreurs l ON l.id = e.livreur_id
     WHERE e.business_id = p_business_id
       AND (e.kind = 'fee' OR (e.kind = 'paid' AND e.method = 'mobile_money'))
       AND NOT EXISTS (SELECT 1 FROM journal_entries je
                        WHERE je.business_id = p_business_id AND je.source = 'livreur' AND je.source_id = e.uid)
  ), entries AS (
    INSERT INTO journal_entries (business_id, entry_date, reference, description, source, source_id, created_by)
    SELECT p_business_id, entry_date, nullif(ref, ''),
           CASE WHEN kind = 'fee' THEN 'Frais de livraison gardés par ' || livreur || COALESCE(' – ' || order_label, '')
                ELSE 'Payé en mobile money à ' || livreur || ' (livreur)' END,
           'livreur', uid, auth.uid()
      FROM todo
    RETURNING id, source_id
  ), lines AS (
    INSERT INTO journal_lines (entry_id, account_code, account_name, debit, credit)
    SELECT en.id, x.code, x.name, GREATEST(x.amount, 0), GREATEST(-x.amount, 0)
      FROM entries en
      JOIN todo t ON t.uid = en.source_id
      CROSS JOIN LATERAL (VALUES
        ('fee',  '612', 'Transports sur ventes',  t.amount),
        ('fee',  '571', 'Caisse',                -t.amount),
        ('paid', '571', 'Caisse',                 t.amount),
        ('paid', '576', 'Mobile Money',          -t.amount)) AS x(kind, code, name, amount)
     WHERE x.kind = t.kind
  )
  SELECT COUNT(*) INTO v_count FROM entries;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.sync_livreurs_accounting(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sync_livreurs_accounting(uuid) TO authenticated, service_role;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO service_role;
NOTIFY pgrst, 'reload schema';
