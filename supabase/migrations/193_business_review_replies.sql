-- ============================================================================
-- Migration 193 : réponse publique de l'établissement à un avis (suite de la 192)
--
-- Le propriétaire, l'administrateur ou le manager répond à un avis depuis le
-- dashboard (Paramètres › Avis clients) ou l'espace partenaire de l'app
-- (Ma boutique › Avis clients). Une réponse par avis, modifiable ; une réponse
-- vide la retire. Elle s'affiche sous l'avis, signée « Réponse de <boutique> ».
--
-- L'établissement ne peut ni modifier ni supprimer l'avis lui-même : seul ELM
-- le masque (hidden_at) s'il est abusif.
-- ============================================================================

ALTER TABLE public.business_reviews
  ADD COLUMN IF NOT EXISTS reply      TEXT CHECK (reply IS NULL OR char_length(reply) <= 1000),
  ADD COLUMN IF NOT EXISTS replied_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS replied_by UUID REFERENCES auth.users(id) ON DELETE SET NULL;

-- Avis sans réponse d'un établissement (badge « à répondre »)
CREATE INDEX IF NOT EXISTS idx_business_reviews_unreplied
  ON public.business_reviews (business_id)
  WHERE reply IS NULL AND hidden_at IS NULL;

-- ── Répondre (ou retirer la réponse avec un texte vide) ──────────────────────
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
    RAISE EXCEPTION 'ACCES_REFUSE: réponse trop longue (1000 caractères au plus)';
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

-- ── Lecture publique (192) : + reply / replied_at ────────────────────────────
-- Le type de retour change : DROP puis CREATE.
DROP FUNCTION IF EXISTS public.list_business_reviews(uuid, integer, integer, boolean);

CREATE FUNCTION public.list_business_reviews(
  p_business_id  uuid,
  p_limit        integer DEFAULT 20,
  p_offset       integer DEFAULT 0,
  p_with_comment boolean DEFAULT false
)
RETURNS TABLE (
  id          uuid,
  rating      smallint,
  comment     text,
  author_name text,
  source      text,
  created_at  timestamptz,
  reply       text,
  replied_at  timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT r.id, r.rating, r.comment, r.author_name, r.source, r.created_at, r.reply, r.replied_at
  FROM business_reviews r
  WHERE r.business_id = p_business_id
    AND r.hidden_at IS NULL
    AND (NOT coalesce(p_with_comment, false) OR r.comment IS NOT NULL)
  ORDER BY r.created_at DESC, r.id
  LIMIT  least(greatest(coalesce(p_limit, 20), 1), 50)
  OFFSET greatest(coalesce(p_offset, 0), 0);
$$;

GRANT EXECUTE ON FUNCTION public.list_business_reviews(uuid, integer, integer, boolean)
  TO anon, authenticated, service_role;
