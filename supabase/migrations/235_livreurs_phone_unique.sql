-- ============================================================================
-- Migration 235 : un numéro = un livreur par établissement
--
-- Une fiche livreur dont le numéro (public.normalize_phone) est déjà celui d'une
-- autre fiche de la boutique est refusée, à la création comme quand on change le
-- numéro (LIVREUR_EXISTE, hint livreur_phone_exists). Les fiches désactivées
-- comptent : on réactive la fiche existante au lieu d'en créer une seconde.
--
-- Hors contrôle : les fiches de livreurs invités (is_guest, 232), créées par
-- assign_client_livreur hors équipe et cachées des listes ; les fiches créées
-- sans numéro par le trigger des comptes livreurs (204) — leur numéro, complété
-- ensuite depuis /livreurs, est contrôlé à ce moment-là.
-- Les doublons déjà en base restent modifiables tant que leur numéro ne change pas.
--
-- À appliquer APRÈS la 234. Rejouable.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._livreurs_phone_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone TEXT := public.normalize_phone(NEW.phone);
  v_other RECORD;
BEGIN
  IF v_phone IS NULL OR COALESCE(NEW.is_guest, false) THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE'
     AND v_phone IS NOT DISTINCT FROM public.normalize_phone(OLD.phone)
     AND NEW.business_id = OLD.business_id THEN
    RETURN NEW;   -- numéro inchangé : un ancien doublon reste modifiable
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('livreurs:' || NEW.business_id || ':' || v_phone));

  SELECT l.name, l.is_active INTO v_other
    FROM public.livreurs l
   WHERE l.business_id = NEW.business_id
     AND l.id <> NEW.id
     AND NOT COALESCE(l.is_guest, false)
     AND public.normalize_phone(l.phone) = v_phone
   ORDER BY l.is_active DESC
   LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'LIVREUR_EXISTE: ce numéro est déjà celui du livreur « % »%',
      v_other.name, CASE WHEN v_other.is_active THEN '' ELSE ' (désactivé)' END
      USING ERRCODE = '23505', HINT = 'livreur_phone_exists';
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._livreurs_phone_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreurs_phone_guard ON public.livreurs;
CREATE TRIGGER trg_livreurs_phone_guard
  BEFORE INSERT OR UPDATE OF phone, business_id, is_guest ON public.livreurs
  FOR EACH ROW EXECUTE FUNCTION public._livreurs_phone_guard();

CREATE INDEX IF NOT EXISTS livreurs_business_phone_idx
  ON public.livreurs (business_id, public.normalize_phone(phone));
