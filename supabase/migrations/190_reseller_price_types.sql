-- ============================================================================
-- Migration 190 : types de prix autorisés par revendeur
--
-- Un produit porte plusieurs prix de vente : `price` (détail) et
-- `wholesale_price` (gros). Chaque revendeur peut désormais n'avoir accès qu'à
-- certains d'entre eux : à la création de commande (commande rapide, vente
-- revendeur au POS), seuls les prix activés pour le revendeur sélectionné sont
-- proposés.
--
-- Valeurs : 'detail' → products.price, 'gros' → products.wholesale_price.
-- Défaut : les deux activés (comportement inchangé pour l'existant).
-- ============================================================================

ALTER TABLE public.resellers
  ADD COLUMN IF NOT EXISTS allowed_price_types TEXT[] NOT NULL DEFAULT ARRAY['detail', 'gros']::TEXT[];

ALTER TABLE public.resellers
  DROP CONSTRAINT IF EXISTS resellers_allowed_price_types_check;

ALTER TABLE public.resellers
  ADD CONSTRAINT resellers_allowed_price_types_check
  CHECK (
    cardinality(allowed_price_types) >= 1
    AND allowed_price_types <@ ARRAY['detail', 'gros']::TEXT[]
  );

COMMENT ON COLUMN public.resellers.allowed_price_types IS
  'Types de prix produit proposés à ce revendeur : detail (products.price), gros (products.wholesale_price).';
