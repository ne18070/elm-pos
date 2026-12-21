-- Migration 251 : « J'ai un problème avec cette commande »
--
-- Un client dont la commande n'arrive pas ne pouvait ni noter la boutique (avis réservés
-- aux commandes remises) ni ouvrir un dossier. Il signale maintenant le problème depuis
-- la commande (preuve : son jeton, migration 220) :
--   1. client : motif + précision (report_order_problem) → la boutique est alertée ;
--   2. boutique : répond sous 24 h (reply_order_problem) → le client est prévenu ;
--   3. client : « C'est réglé » ou « Toujours pas réglé » (confirm_order_problem) ;
--   4. ELM : reprend le dossier (admin_order_problems) quand la boutique n'a pas répondu
--      sous 24 h, quand le client conteste, et tout de suite quand une commande indiquée
--      comme remise n'a pas été reçue.
-- Le délai de 24 h est calculé à la lecture : pas de tâche planifiée.
--
-- Dépend de : 178, 183, 204, 205, 210, 218, 220, 222.

CREATE TABLE IF NOT EXISTS public.order_problems (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  -- Pas de clé étrangère : supprimer la commande ne doit pas effacer le dossier
  order_id      uuid        NOT NULL,
  business_id   uuid        NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  -- late : n'arrive pas ; not_received : indiquée remise, pas reçue ;
  -- wrong_item : abîmé, manquant ou différent ; refund_missing : pas remboursé
  reason        text        NOT NULL CHECK (reason IN ('late', 'not_received', 'wrong_item', 'refund_missing')),
  details       text        CHECK (char_length(details) <= 500),
  -- open : la boutique doit répondre ; answered : au client de dire si c'est réglé ;
  -- solved : réglé selon le client ; closed : tranché par ELM (définitif)
  status        text        NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'answered', 'solved', 'closed')),
  -- Début des 24 h de la boutique (signalement, ou contestation du client)
  waiting_since timestamptz NOT NULL DEFAULT now(),
  escalated_at  timestamptz,
  shop_answer   text        CHECK (shop_answer IN ('resolved', 'redeliver', 'refunded')),
  shop_message  text        CHECK (char_length(shop_message) <= 500),
  answered_at   timestamptz,
  client_reply  text        CHECK (char_length(client_reply) <= 500),
  elm_message   text        CHECK (char_length(elm_message) <= 500),
  closed_at     timestamptz,
  -- clock_timestamp : départage deux signalements d'une même commande
  created_at    timestamptz NOT NULL DEFAULT clock_timestamp()
);

-- Un seul problème en cours par commande
CREATE UNIQUE INDEX IF NOT EXISTS uq_order_problems_active
  ON public.order_problems (order_id) WHERE status IN ('open', 'answered');
CREATE INDEX IF NOT EXISTS idx_order_problems_order    ON public.order_problems (order_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_order_problems_business ON public.order_problems (business_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_order_problems_active   ON public.order_problems (waiting_since)
  WHERE status IN ('open', 'answered');

-- RLS sans policy : lecture et écriture par les fonctions ci-dessous seulement
ALTER TABLE public.order_problems ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.order_problems FROM PUBLIC, anon, authenticated;
GRANT  ALL ON TABLE public.order_problems TO service_role;

ALTER TABLE public.support_events DROP CONSTRAINT IF EXISTS support_events_event_check;
ALTER TABLE public.support_events ADD  CONSTRAINT support_events_event_check CHECK (event IN
  ('changed', 'deleted', 'payment_changed', 'payment_deleted', 'note', 'handover', 'handover_wrong_code',
   'handover_location', 'delivery_failed', 'delivery_relaunched', 'delivery_arriving',
   'problem_reported', 'problem_answered', 'problem_reopened', 'problem_solved', 'problem_closed'));

-- ── Règles ──────────────────────────────────────────────────────────────────

-- Motifs possibles pour cette commande, maintenant ({} : rien à signaler)
CREATE OR REPLACE FUNCTION public._order_problem_reasons(p_order_id uuid)
RETURNS text[]
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o      orders%ROWTYPE;
  v_paid boolean;
BEGIN
  SELECT * INTO o FROM orders WHERE id = p_order_id AND source = 'boutique';
  IF NOT FOUND THEN
    RETURN '{}';
  END IF;
  v_paid := EXISTS (SELECT 1 FROM payments p WHERE p.order_id = o.id AND p.amount > 0);

  IF o.status IN ('cancelled', 'refunded') THEN
    -- 30 jours : un remboursement mobile money ou carte peut prendre du temps
    IF v_paid AND COALESCE(o.cancelled_at,
                           (SELECT max(r.refunded_at) FROM refunds r WHERE r.order_id = o.id),
                           o.updated_at) > now() - INTERVAL '30 days' THEN
      RETURN ARRAY['refund_missing'];
    END IF;
    RETURN '{}';
  END IF;

  IF o.delivery_status = 'delivered' THEN
    IF COALESCE(o.delivered_at, o.updated_at) > now() - INTERVAL '7 days' THEN
      RETURN ARRAY['not_received', 'wrong_item'];
    END IF;
    RETURN '{}';
  END IF;

  -- Pas encore remise : payée, ou à livrer. Pas dans la première heure.
  IF (v_paid OR o.delivery_type = 'delivery') AND o.created_at < now() - INTERVAL '1 hour' THEN
    RETURN ARRAY['late'];
  END IF;
  RETURN '{}';
END;
$$;
REVOKE ALL ON FUNCTION public._order_problem_reasons(uuid) FROM PUBLIC, anon, authenticated;

-- La main est à ELM : contesté ou jamais reçu, tant que le client n'a pas confirmé ;
-- ou boutique silencieuse depuis 24 h.
CREATE OR REPLACE FUNCTION public._order_problem_needs_elm(p public.order_problems)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT p.status IN ('open', 'answered')
     AND (p.escalated_at IS NOT NULL
          OR (p.status = 'open' AND p.waiting_since < now() - INTERVAL '24 hours'));
$$;
REVOKE ALL ON FUNCTION public._order_problem_needs_elm(public.order_problems) FROM PUBLIC, anon, authenticated;

-- Prévient le client par /order-notify. Ne bloque jamais la réponse.
CREATE OR REPLACE FUNCTION public._post_order_problem_notify(p_order_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  SELECT decrypted_secret INTO v_url
    FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
  SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
  IF v_url IS NULL OR v_secret IS NULL THEN
    RETURN;
  END IF;
  PERFORM net.http_post(
    url     := regexp_replace(v_url, '/notify/?$', '/order-notify'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
    body    := jsonb_build_object('orderId', p_order_id, 'event', 'problem')
  );
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Notification de problème ignorée : %', SQLERRM;
END;
$$;
REVOKE ALL ON FUNCTION public._post_order_problem_notify(uuid) FROM PUBLIC, anon, authenticated;

-- ── Client (jeton de la commande) ───────────────────────────────────────────

-- Dernier problème signalé, et motifs encore possibles. NULL : jeton inconnu.
CREATE OR REPLACE FUNCTION public.get_order_problem(p_token uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order   uuid := public._order_id_by_token(p_token);
  v_reasons text[];
  v_last    order_problems%ROWTYPE;
  v_count   integer;
BEGIN
  IF v_order IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT * INTO v_last FROM order_problems WHERE order_id = v_order ORDER BY created_at DESC LIMIT 1;
  SELECT count(*) INTO v_count FROM order_problems WHERE order_id = v_order;
  -- Un seul en cours ; 3 par commande au plus ; plus rien après une décision d'ELM
  v_reasons := CASE WHEN v_count >= 3 OR v_last.status IN ('open', 'answered', 'closed')
                    THEN '{}'::text[] ELSE public._order_problem_reasons(v_order) END;

  RETURN jsonb_build_object(
    'reasons', to_jsonb(v_reasons),
    'problem', CASE WHEN v_last.id IS NOT NULL THEN jsonb_build_object(
      'reason',       v_last.reason,
      'details',      v_last.details,
      'status',       v_last.status,
      'with_elm',     public._order_problem_needs_elm(v_last),
      'reply_by',     v_last.waiting_since + INTERVAL '24 hours',
      'shop_answer',  v_last.shop_answer,
      'shop_message', v_last.shop_message,
      'answered_at',  v_last.answered_at,
      'can_dispute',  v_last.status = 'answered' AND v_last.answered_at > now() - INTERVAL '30 days',
      'elm_message',  v_last.elm_message,
      'created_at',   v_last.created_at) END);
END;
$$;

-- Refus prévisibles RENVOYÉS ({error, message}), comme submit_order_review
CREATE OR REPLACE FUNCTION public.report_order_problem(p_token uuid, p_reason text, p_details text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id       uuid := public._order_id_by_token(p_token);
  v_business uuid;
  v_details  text := nullif(left(btrim(COALESCE(p_details, '')), 500), '');
  v_state    jsonb;
BEGIN
  -- Verrou : double appui, deux téléphones
  SELECT business_id INTO v_business FROM orders WHERE id = v_id FOR UPDATE;
  IF v_business IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_order', 'message', 'Commande introuvable.');
  END IF;

  v_state := public.get_order_problem(p_token);
  -- Réponse perdue (réseau) : déjà enregistré
  IF v_state #>> '{problem,status}' IN ('open', 'answered') THEN
    RETURN v_state;
  END IF;
  IF p_reason IS NULL OR NOT (v_state -> 'reasons') ? p_reason THEN
    RETURN jsonb_build_object('error', 'not_allowed',
      'message', 'Ce problème ne peut pas être signalé pour cette commande. Contactez la boutique.');
  END IF;

  INSERT INTO order_problems (order_id, business_id, reason, details, escalated_at)
  VALUES (v_id, v_business, p_reason, v_details, CASE WHEN p_reason = 'not_received' THEN now() END);

  PERFORM public._support_log(v_business, 'order', v_id, 'problem_reported',
    jsonb_strip_nulls(jsonb_build_object('reason', p_reason, 'text', v_details)));
  IF public._shop_has_alert_targets(v_business) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'order_problem', 'orderId', v_id));
  END IF;
  RETURN public.get_order_problem(p_token);
END;
$$;

-- « C'est réglé » / « Toujours pas réglé » (→ ELM, et la boutique doit répondre de nouveau)
CREATE OR REPLACE FUNCTION public.confirm_order_problem(p_token uuid, p_solved boolean, p_comment text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_comment text := nullif(left(btrim(COALESCE(p_comment, '')), 500), '');
  p         order_problems%ROWTYPE;
BEGIN
  SELECT * INTO p FROM order_problems
   WHERE order_id = public._order_id_by_token(p_token) AND status IN ('open', 'answered')
   FOR UPDATE;
  IF NOT FOUND THEN
    -- Déjà confirmé (double appui) ou tranché par ELM : l'état à jour suffit
    RETURN COALESCE(public.get_order_problem(p_token),
                    jsonb_build_object('error', 'unknown_order', 'message', 'Commande introuvable.'));
  END IF;

  IF COALESCE(p_solved, false) THEN
    UPDATE order_problems SET status = 'solved', closed_at = now() WHERE id = p.id;
    PERFORM public._support_log(p.business_id, 'order', p.order_id, 'problem_solved', '{}'::jsonb);
  ELSIF p.status = 'answered' THEN
    IF p.answered_at < now() - INTERVAL '30 days' THEN
      RETURN jsonb_build_object('error', 'too_late',
        'message', 'La boutique a répondu il y a plus de 30 jours. Contactez-la directement.');
    END IF;
    UPDATE order_problems
       SET status = 'open', client_reply = v_comment, waiting_since = now(),
           escalated_at = COALESCE(escalated_at, now())
     WHERE id = p.id;
    PERFORM public._support_log(p.business_id, 'order', p.order_id, 'problem_reopened',
      jsonb_strip_nulls(jsonb_build_object('text', v_comment)));
    IF public._shop_has_alert_targets(p.business_id) THEN
      PERFORM public._post_shop_alert(jsonb_build_object('kind', 'order_problem', 'orderId', p.order_id));
    END IF;
  END IF;
  RETURN public.get_order_problem(p_token);
END;
$$;

REVOKE ALL ON FUNCTION public.get_order_problem(uuid)                    FROM PUBLIC;
REVOKE ALL ON FUNCTION public.report_order_problem(uuid, text, text)     FROM PUBLIC;
REVOKE ALL ON FUNCTION public.confirm_order_problem(uuid, boolean, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_order_problem(uuid)                    TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.report_order_problem(uuid, text, text)     TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.confirm_order_problem(uuid, boolean, text) TO anon, authenticated, service_role;

-- ── Boutique (propriétaire, administrateur, manager) ────────────────────────

-- Sans commande : problèmes en cours. Avec : le dernier de cette commande, même clos.
-- Autre membre de l'équipe : liste vide (la page Commandes reste utilisable).
CREATE OR REPLACE FUNCTION public.shop_order_problems(p_business_id uuid, p_order_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT COALESCE(public._is_client_app_manager(p_business_id, auth.uid()), false) THEN
    RETURN '[]'::jsonb;
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(to_jsonb(x) ORDER BY (x.status = 'open') DESC, x.waiting_since)
      FROM (
        SELECT DISTINCT ON (p.order_id)
               p.order_id, p.reason, p.details, p.status, p.waiting_since,
               p.waiting_since + INTERVAL '24 hours' AS reply_by,
               public._order_problem_needs_elm(p) AS with_elm,
               p.shop_answer, p.shop_message, p.answered_at, p.client_reply, p.elm_message, p.created_at,
               o.customer_name, o.total
          FROM order_problems p
          LEFT JOIN orders o ON o.id = p.order_id
         WHERE p.business_id = p_business_id
           AND CASE WHEN p_order_id IS NULL THEN p.status IN ('open', 'answered') ELSE p.order_id = p_order_id END
         ORDER BY p.order_id, p.created_at DESC
      ) x), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.reply_order_problem(p_order_id uuid, p_answer text, p_message text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_message text := nullif(btrim(COALESCE(p_message, '')), '');
  p         order_problems%ROWTYPE;
BEGIN
  SELECT * INTO p FROM order_problems
   WHERE order_id = p_order_id ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACCES_REFUSE: problème introuvable' USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM public._assert_client_app_manager(p.business_id);

  IF p.status <> 'open' THEN
    RAISE EXCEPTION 'Ce problème a déjà reçu une réponse, ou il est clos.'
      USING ERRCODE = 'check_violation', HINT = 'problem_not_open';
  END IF;
  IF p_answer IS NULL OR p_answer NOT IN ('resolved', 'redeliver', 'refunded') THEN
    RAISE EXCEPTION 'Choisissez une réponse.';
  END IF;
  IF p_answer = 'resolved' AND char_length(COALESCE(v_message, '')) < 3 THEN
    RAISE EXCEPTION 'Expliquez au client comment le problème a été réglé.';
  END IF;
  IF char_length(v_message) > 500 THEN
    RAISE EXCEPTION 'Message trop long (500 caractères au plus).';
  END IF;

  UPDATE order_problems
     SET status = 'answered', shop_answer = p_answer, shop_message = v_message, answered_at = clock_timestamp()
   WHERE id = p.id;
  PERFORM public._support_log(p.business_id, 'order', p_order_id, 'problem_answered',
    jsonb_strip_nulls(jsonb_build_object('answer', p_answer, 'text', v_message)));
  PERFORM public._post_order_problem_notify(p_order_id);
END;
$$;

-- Alertes affichées (téléphone, navigateur) : celles dont la boutique doit encore
-- répondre, toutes les boutiques du compte. Absente = traitée.
CREATE OR REPLACE FUNCTION public.order_problems_awaiting(p_order_ids uuid[])
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.order_id FROM order_problems p
   WHERE p.order_id = ANY(COALESCE(p_order_ids, '{}'))
     AND p.status = 'open'
     AND public._is_business_member(p.business_id, auth.uid());
$$;

REVOKE ALL ON FUNCTION public.shop_order_problems(uuid, uuid)       FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.reply_order_problem(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.order_problems_awaiting(uuid[])       FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.shop_order_problems(uuid, uuid)       TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.reply_order_problem(uuid, text, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.order_problems_awaiting(uuid[])       TO authenticated, service_role;

-- ── ELM (superadmin) ────────────────────────────────────────────────────────

-- todo : à traiter par ELM ; shop : la boutique a encore du temps, ou le client doit
-- confirmer ; done : réglés ou clos.
CREATE OR REPLACE FUNCTION public.admin_order_problems(p_queue text DEFAULT 'todo', p_business uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_superadmin();
  RETURN COALESCE((
    SELECT jsonb_agg(to_jsonb(x) ORDER BY x.sort_at) FROM (
      SELECT p.id, p.order_id, p.business_id, b.name AS business_name, b.currency,
             upper(left(p.order_id::text, 8)) AS ref, o.customer_name, o.customer_phone, o.total,
             o.handover_check,
             p.reason, p.details, p.status, p.waiting_since, p.escalated_at,
             p.shop_answer, p.shop_message, p.client_reply, p.elm_message, p.created_at,
             -- Récidive : problèmes de cette boutique sur 90 jours
             (SELECT count(*) FROM order_problems h
               WHERE h.business_id = p.business_id AND h.created_at > now() - INTERVAL '90 days') AS shop_recent,
             -- À traiter : le plus ancien d'abord ; clos : le plus récent d'abord
             CASE WHEN p_queue = 'done' THEN -extract(epoch FROM COALESCE(p.closed_at, p.created_at))
                  ELSE extract(epoch FROM p.waiting_since) END AS sort_at
        FROM order_problems p
        JOIN businesses b ON b.id = p.business_id
        LEFT JOIN orders o ON o.id = p.order_id
       WHERE (p_business IS NULL OR p.business_id = p_business)
         AND CASE p_queue
               WHEN 'done' THEN p.status IN ('solved', 'closed')
               WHEN 'shop' THEN p.status IN ('open', 'answered') AND NOT public._order_problem_needs_elm(p)
               ELSE public._order_problem_needs_elm(p) END
       ORDER BY sort_at LIMIT 100
    ) x), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_order_problems_count()
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_superadmin();
  RETURN (SELECT count(*) FROM order_problems p WHERE public._order_problem_needs_elm(p));
END;
$$;

-- Décision d'ELM : le message est lu par le client ET la boutique
CREATE OR REPLACE FUNCTION public.admin_close_order_problem(p_order_id uuid, p_message text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_message text := btrim(COALESCE(p_message, ''));
  p         order_problems%ROWTYPE;
BEGIN
  PERFORM public._assert_superadmin();
  IF char_length(v_message) NOT BETWEEN 5 AND 500 THEN
    RAISE EXCEPTION 'Écrivez la décision (5 à 500 caractères).';
  END IF;
  SELECT * INTO p FROM order_problems
   WHERE order_id = p_order_id AND status IN ('open', 'answered') FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ce problème est déjà réglé ou clos.';
  END IF;
  UPDATE order_problems SET status = 'closed', elm_message = v_message, closed_at = clock_timestamp() WHERE id = p.id;
  PERFORM public._support_log(p.business_id, 'order', p_order_id, 'problem_closed', jsonb_build_object('text', v_message));
  PERFORM public._post_order_problem_notify(p_order_id);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_order_problems(text, uuid)       FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_order_problems_count()           FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_close_order_problem(uuid, text)  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_order_problems(text, uuid)      TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_order_problems_count()          TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_close_order_problem(uuid, text) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
