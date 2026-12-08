-- ============================================================================
-- Migration 196 : accès aux avis réservé aux gestionnaires (suite des 192-195)
--
-- 1. Lecture de la table business_reviews : la 192 l'ouvrait à tout membre,
--    caissiers compris, avec les détails des signalements (report_details,
--    reported_by) et des décisions d'ELM. Désormais propriétaire, administrateur
--    ou manager seulement — les mêmes qui peuvent répondre et signaler
--    (_is_client_app_manager, migration 178). Le public passe toujours par les
--    RPC ; le backoffice garde sa politique superadmin (194).
-- 2. reply_business_review : « réponse trop longue » n'est pas un refus d'accès
--    (message sans le préfixe ACCES_REFUSE, code check_violation).
-- ============================================================================

DROP POLICY IF EXISTS "business_reviews_select_members" ON public.business_reviews;
DROP POLICY IF EXISTS "business_reviews_select_managers" ON public.business_reviews;
CREATE POLICY "business_reviews_select_managers" ON public.business_reviews
  FOR SELECT TO authenticated
  USING (
    -- Même règle que _is_client_app_manager (178), écrite ici : cette fonction est
    -- volontairement fermée à authenticated (elle accepte n'importe quel user_id)
    business_id IN (
      SELECT id FROM public.businesses WHERE owner_id = auth.uid()
      UNION
      SELECT business_id FROM public.business_members
      WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'manager')
    )
  );

-- ── Répondre (193) : message d'erreur de longueur corrigé ───────────────────
CREATE OR REPLACE FUNCTION public.reply_business_review(p_review_id uuid, p_reply text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
  v_reply    text := nullif(trim(p_reply), '');
BEGIN
  SELECT business_id INTO v_business FROM business_reviews WHERE id = p_review_id;
  IF v_business IS NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: avis introuvable' USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Propriétaire, administrateur ou manager (migration 178)
  PERFORM public._assert_client_app_manager(v_business);

  IF char_length(coalesce(v_reply, '')) > 1000 THEN
    RAISE EXCEPTION 'Réponse trop longue (1000 caractères au plus)' USING ERRCODE = 'check_violation';
  END IF;

  UPDATE business_reviews
  SET reply      = v_reply,
      replied_at = CASE WHEN v_reply IS NULL THEN NULL ELSE now() END,
      replied_by = CASE WHEN v_reply IS NULL THEN NULL ELSE auth.uid() END
  WHERE id = p_review_id;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_business, auth.uid(),
          CASE WHEN v_reply IS NULL THEN 'review.reply_removed' ELSE 'review.replied' END,
          'business_review', p_review_id, '{}'::jsonb);

  RETURN jsonb_build_object('review_id', p_review_id, 'reply', v_reply,
                            'replied_at', CASE WHEN v_reply IS NULL THEN NULL ELSE now() END);
END;
$$;

GRANT EXECUTE ON FUNCTION public.reply_business_review(uuid, text) TO authenticated, service_role;
