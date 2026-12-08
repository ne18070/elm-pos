-- ============================================================================
-- Migration 194 : modération des avis clients (suite des 192-193)
--
-- 1. L'établissement signale un avis à ELM (propos injurieux, données
--    personnelles, faux avis, hors sujet…) depuis l'espace partenaire ou le
--    dashboard → report_business_review. Il ne peut toujours ni le modifier ni
--    le supprimer.
-- 2. ELM décide dans /backoffice/moderation?tab=reviews → moderate_business_review :
--      hide    : avis masqué (hors affichage et hors moyenne), motif conservé ;
--      restore : avis de nouveau visible ;
--      dismiss : signalement classé, avis maintenu (un même avis ne peut plus
--                être re-signalé ensuite : la décision est prise).
-- Toutes les décisions sont tracées (hidden_by / report_resolved_by + activity_logs).
-- ============================================================================

ALTER TABLE public.business_reviews
  ADD COLUMN IF NOT EXISTS reported_at        TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS report_reason      TEXT
    CHECK (report_reason IS NULL OR report_reason IN ('insult', 'personal_data', 'fake', 'off_topic', 'other')),
  ADD COLUMN IF NOT EXISTS report_details     TEXT CHECK (report_details IS NULL OR char_length(report_details) <= 1000),
  ADD COLUMN IF NOT EXISTS reported_by        UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS report_resolved_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS report_resolved_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS hidden_reason      TEXT CHECK (hidden_reason IS NULL OR char_length(hidden_reason) <= 500),
  ADD COLUMN IF NOT EXISTS hidden_by          UUID REFERENCES auth.users(id) ON DELETE SET NULL;

-- File d'attente du backoffice : signalés et non tranchés
CREATE INDEX IF NOT EXISTS idx_business_reviews_reported
  ON public.business_reviews (reported_at)
  WHERE reported_at IS NOT NULL AND report_resolved_at IS NULL;

-- Le backoffice lit tous les avis (les membres gardent leur politique de la 192)
DROP POLICY IF EXISTS "business_reviews_superadmin_select" ON public.business_reviews;
CREATE POLICY "business_reviews_superadmin_select" ON public.business_reviews
  FOR SELECT TO authenticated USING (public.is_superadmin());

-- ── Signalement par l'établissement ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.report_business_review(
  p_review_id uuid,
  p_reason    text,
  p_details   text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_review business_reviews%ROWTYPE;
BEGIN
  SELECT * INTO v_review FROM business_reviews WHERE id = p_review_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACCES_REFUSE: avis introuvable' USING ERRCODE = 'insufficient_privilege';
  END IF;

  PERFORM public._assert_client_app_manager(v_review.business_id);

  IF p_reason IS NULL OR p_reason NOT IN ('insult', 'personal_data', 'fake', 'off_topic', 'other') THEN
    RAISE EXCEPTION 'ACCES_REFUSE: choisissez un motif de signalement';
  END IF;
  IF v_review.hidden_at IS NOT NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: cet avis est déjà masqué par ELM';
  END IF;
  IF v_review.report_resolved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: ELM a déjà examiné cet avis et l''a maintenu';
  END IF;

  UPDATE business_reviews
  SET reported_at    = coalesce(reported_at, now()),
      report_reason  = p_reason,
      report_details = left(nullif(trim(p_details), ''), 1000),
      reported_by    = auth.uid()
  WHERE id = p_review_id;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_review.business_id, auth.uid(), 'review.reported', 'business_review', p_review_id,
          jsonb_build_object('reason', p_reason));

  RETURN jsonb_build_object('review_id', p_review_id, 'reported', true);
END;
$$;

GRANT EXECUTE ON FUNCTION public.report_business_review(uuid, text, text) TO authenticated, service_role;

-- ── Décision d'ELM (superadmin) ──────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.moderate_business_review(
  p_review_id uuid,
  p_action    text,              -- 'hide' | 'restore' | 'dismiss'
  p_reason    text DEFAULT NULL  -- motif du masquage (affiché à l'établissement)
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
BEGIN
  IF NOT public.is_superadmin() THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT business_id INTO v_business FROM business_reviews WHERE id = p_review_id;
  IF v_business IS NULL THEN
    RAISE EXCEPTION 'Avis introuvable';
  END IF;

  IF p_action = 'hide' THEN
    UPDATE business_reviews
    SET hidden_at          = now(),
        hidden_by          = auth.uid(),
        hidden_reason      = left(nullif(trim(p_reason), ''), 500),
        report_resolved_at = CASE WHEN reported_at IS NOT NULL THEN now() ELSE report_resolved_at END,
        report_resolved_by = CASE WHEN reported_at IS NOT NULL THEN auth.uid() ELSE report_resolved_by END
    WHERE id = p_review_id;
  ELSIF p_action = 'restore' THEN
    UPDATE business_reviews
    SET hidden_at = NULL, hidden_by = NULL, hidden_reason = NULL
    WHERE id = p_review_id;
  ELSIF p_action = 'dismiss' THEN
    UPDATE business_reviews
    SET report_resolved_at = now(), report_resolved_by = auth.uid()
    WHERE id = p_review_id AND reported_at IS NOT NULL;
  ELSE
    RAISE EXCEPTION 'Action inconnue : %', p_action;
  END IF;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_business, auth.uid(), 'review.moderation.' || p_action, 'business_review', p_review_id,
          jsonb_build_object('reason', nullif(trim(p_reason), '')));

  RETURN jsonb_build_object('review_id', p_review_id, 'action', p_action);
END;
$$;

GRANT EXECUTE ON FUNCTION public.moderate_business_review(uuid, text, text) TO authenticated, service_role;
