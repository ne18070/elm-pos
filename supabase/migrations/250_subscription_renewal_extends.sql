-- Abonnements activés à la main depuis le backoffice (« Activer », demandes approuvées).
--
-- 1. Un renouvellement anticipé faisait perdre les jours restants : activate_subscription
--    repartait d'aujourd'hui (expires_at = now() + jours) alors que le paiement Wave par
--    Loov (apply_subscription_payment, migration 167) prolonge à partir de la fin actuelle.
--    Même règle maintenant : un abonnement actif et non expiré est prolongé depuis sa fin,
--    sinon la période part d'aujourd'hui. La facture porte la période réellement achetée.
--    La fonction renvoie la nouvelle date de fin (pour l'e-mail de confirmation).
--
-- 2. Une demande pouvait être approuvée deux fois (double clic, deux superadmins) :
--    l'activation passait d'abord, la demande était marquée « approuvée » ensuite sans
--    vérifier qu'elle était encore en attente → deux activations, deux factures, deux
--    e-mails ; et si le marquage échouait, la demande restait en attente.
--    approve_subscription_request verrouille la demande, vérifie qu'elle est en attente,
--    active et la marque dans la même transaction (hint request_processed sinon).

-- ── 1. activate_subscription : prolonge un abonnement en cours ──────────────────
-- Le type de retour change (void → timestamptz) : DROP obligatoire.
DROP FUNCTION IF EXISTS public.activate_subscription(uuid, uuid, int, text, numeric);

CREATE FUNCTION public.activate_subscription(
  p_business_id uuid,
  p_plan_id     uuid,
  p_days        int     DEFAULT 30,
  p_note        text    DEFAULT NULL,
  p_amount      numeric DEFAULT NULL
)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_owner_id uuid;
  v_current  public.subscriptions;
  v_start    timestamptz;
  v_end      timestamptz;
  v_invoice  uuid;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND is_superadmin = true) THEN
    RAISE EXCEPTION 'Accès refusé';
  END IF;

  IF NOT check_rate_limit('activate_sub:' || auth.uid()::text, 20, 60) THEN
    RAISE EXCEPTION 'Trop de requêtes — réessayez dans quelques secondes';
  END IF;

  IF p_days IS NULL OR p_days < 1 OR p_days > 3650 THEN
    RAISE EXCEPTION 'Durée invalide : entre 1 et 3650 jours';
  END IF;
  IF p_plan_id IS NULL THEN
    RAISE EXCEPTION 'plan_id requis';
  END IF;
  IF p_amount IS NOT NULL AND p_amount < 0 THEN
    RAISE EXCEPTION 'Montant invalide';
  END IF;

  -- Résoudre l'owner depuis le business
  SELECT user_id INTO v_owner_id
  FROM public.business_members
  WHERE business_id = p_business_id AND role = 'owner'
  LIMIT 1;

  IF v_owner_id IS NULL THEN
    SELECT owner_id INTO v_owner_id FROM public.businesses WHERE id = p_business_id;
  END IF;

  IF v_owner_id IS NULL THEN
    RAISE EXCEPTION 'Aucun propriétaire trouvé pour cet établissement';
  END IF;

  -- Même règle que apply_subscription_payment (167) : changer les deux ensemble.
  SELECT * INTO v_current FROM public.subscriptions WHERE owner_id = v_owner_id FOR UPDATE;
  v_start := CASE
    WHEN v_current.status = 'active' AND v_current.expires_at > now() THEN v_current.expires_at
    ELSE now()
  END;
  v_end := v_start + make_interval(days => p_days);

  INSERT INTO public.subscriptions (business_id, owner_id, plan_id, status, expires_at, activated_at, payment_note)
  VALUES (p_business_id, v_owner_id, p_plan_id, 'active', v_end, now(), p_note)
  ON CONFLICT (owner_id) DO UPDATE SET
    business_id  = p_business_id,
    plan_id      = p_plan_id,
    status       = 'active',
    expires_at   = v_end,
    activated_at = now(),
    payment_note = COALESCE(p_note, subscriptions.payment_note);

  -- Facture émise maintenant, période = celle réellement achetée
  v_invoice := public.create_subscription_invoice(
    p_business_id, v_owner_id, p_plan_id, p_days, p_note, p_amount, 'activation', now()
  );
  IF v_invoice IS NOT NULL THEN
    UPDATE public.subscription_invoices
       SET period_start = v_start, period_end = v_end
     WHERE id = v_invoice;
  END IF;

  RETURN v_end;
END;
$$;

REVOKE ALL ON FUNCTION public.activate_subscription(uuid, uuid, int, text, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.activate_subscription(uuid, uuid, int, text, numeric) TO authenticated, service_role;

-- ── 2. Approbation d'une demande, en une transaction ─────────────────────────────
CREATE OR REPLACE FUNCTION public.approve_subscription_request(
  p_request_id uuid,
  p_plan_id    uuid,
  p_days       int,
  p_note       text DEFAULT NULL
)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_req public.subscription_requests;
  v_end timestamptz;
BEGIN
  PERFORM public._assert_superadmin();

  SELECT * INTO v_req FROM public.subscription_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Demande introuvable' USING ERRCODE = 'no_data_found';
  END IF;
  IF v_req.status <> 'pending' THEN
    RAISE EXCEPTION 'Cette demande a déjà été traitée (%).',
      CASE v_req.status WHEN 'approved' THEN 'approuvée' ELSE 'rejetée' END
      USING HINT = 'request_processed';
  END IF;

  v_end := public.activate_subscription(v_req.business_id, p_plan_id, p_days, p_note, NULL);

  UPDATE public.subscription_requests
     SET status       = 'approved',
         processed_at = now(),
         processed_by = auth.uid()
   WHERE id = p_request_id;

  RETURN v_end;
END;
$$;

REVOKE ALL ON FUNCTION public.approve_subscription_request(uuid, uuid, int, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_subscription_request(uuid, uuid, int, text) TO authenticated, service_role;
