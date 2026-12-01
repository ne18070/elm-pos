-- ============================================================================
-- Migration 181 : description de la boutique
--
-- Texte court saisi par le partenaire (app ELM Boutique → Ma boutique) et affiché
-- en haut de sa vitrine (produits / prestations) dans l'app.
-- Lecture publique : déjà couverte par businesses_public_read_access (migration 031).
-- Écriture : policy business_update (migration 151) — owner, ou admin / manager.
-- ============================================================================

ALTER TABLE public.businesses
  ADD COLUMN IF NOT EXISTS description TEXT;

ALTER TABLE public.businesses
  DROP CONSTRAINT IF EXISTS businesses_description_length;

ALTER TABLE public.businesses
  ADD CONSTRAINT businesses_description_length
  CHECK (description IS NULL OR char_length(description) <= 500);
