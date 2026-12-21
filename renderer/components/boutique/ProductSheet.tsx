'use client';

import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { AlertCircle, Maximize2, Minus, Plus, X } from 'lucide-react';
import type { BoutiqueCartItem, BoutiqueProduct, BoutiqueVariant } from '@services/supabase/boutique';
import { availableFor, effectivePrice, fromPrice, isSoldOut, priceVaries } from '@/lib/boutique-product';
import { cn, formatCurrency } from '@/lib/utils';

/** Le début de la suite dépasse sous les options : on voit qu'il y a encore à lire */
const PEEK = 40;

interface ProductSheetProps {
  product: BoutiqueProduct;
  currency: string;
  cart: BoutiqueCartItem[];
  /** Boutique qui ne prend plus de commandes (253) : la fiche cache le bandeau qui le dit */
  closed: boolean;
  /** Ouverte par un lien partagé : le client n'a pas encore vu la boutique */
  fromLink: boolean;
  onAdd: (variant: BoutiqueVariant | undefined, quantity: number) => void;
  onClose: () => void;
}

/**
 * Fiche d'un produit : l'option et la quantité se choisissent ici, « Ajouter au panier »
 * reste fixé en bas. Même comportement que l'appli (buyer_app/lib/widgets/product_sheet.dart).
 */
export function ProductSheet({ product, currency, cart, closed, fromLink, onAdd, onClose }: ProductSheetProps) {
  const variants = product.variants ?? [];
  // Une seule option : rien à choisir
  const [variant, setVariant] = useState<BoutiqueVariant | undefined>(variants.length === 1 ? variants[0] : undefined);
  const [wanted, setWanted] = useState(1);
  const [variantMissing, setVariantMissing] = useState(false);
  const [photoOpen, setPhotoOpen] = useState(false);

  const dialogRef = useRef<HTMLDivElement>(null);
  const scrollRef = useRef<HTMLDivElement>(null);
  const photoRef = useRef<HTMLButtonElement>(null);
  const essentialsRef = useRef<HTMLDivElement>(null);
  const optionsRef = useRef<HTMLDivElement>(null);

  const mustChoose = variants.length > 0 && !variant;
  const soldOut = variants.length > 0 ? variants.every((v) => isSoldOut(product, v)) : isSoldOut(product);
  // Option pas encore choisie : le plus que l'une d'elles permet (null = stock non suivi)
  const left = mustChoose
    ? variants.map((v) => availableFor(product, v, cart))
        .reduce((a, b) => (a == null || b == null ? null : Math.max(a, b)))
    : availableFor(product, variant, cart);
  const count = left == null ? wanted : Math.max(1, Math.min(wanted, left));
  const inCart = cart.filter((i) => i.product_id === product.id).reduce((n, i) => n + i.quantity, 0);
  const canAdd = !closed && !soldOut && left !== 0;

  // Photo carrée si le prix et les options tiennent dessous, sinon moins haute : une option
  // cachée plus bas passerait pour inexistante
  useLayoutEffect(() => {
    const fit = () => {
      const scroll = scrollRef.current, photo = photoRef.current, essentials = essentialsRef.current;
      if (!scroll || !photo || !essentials) return;
      photo.style.height = '';
      const visible = scroll.clientHeight;
      const hidden = essentials.offsetTop + essentials.offsetHeight + PEEK - visible;
      if (hidden > 0) photo.style.height = `${Math.max(Math.min(160, visible / 2), photo.offsetHeight - hidden)}px`;
    };
    fit();
    window.addEventListener('resize', fit);
    return () => window.removeEventListener('resize', fit);
  }, [product.id]);

  useEffect(() => { dialogRef.current?.focus(); }, []);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      if (photoOpen) setPhotoOpen(false);
      else onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [photoOpen, onClose]);

  function add() {
    if (mustChoose) {
      setVariantMissing(true);
      optionsRef.current?.scrollIntoView({ block: 'center', behavior: 'smooth' });
      return;
    }
    onAdd(variant, count);
  }

  const label = closed ? 'Commandes en ligne fermées'
    : soldOut ? 'Épuisé'
    : left === 0 ? 'Stock disponible atteint'
    : count > 1 ? `Ajouter ${count} au panier` : 'Ajouter au panier';

  return (
    <div className="fixed inset-0 z-50 flex items-end sm:items-center justify-center bg-black/50 sm:p-4" onClick={onClose}>
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-label={product.name}
        tabIndex={-1}
        className="relative bg-surface-card w-full sm:max-w-md max-h-[94%] flex flex-col overflow-hidden rounded-t-2xl sm:rounded-2xl shadow-2xl border border-surface-border outline-none ring-0 ring-offset-0"
        onClick={(e) => e.stopPropagation()}
      >
        <button
          type="button"
          onClick={onClose}
          aria-label="Fermer"
          className="absolute top-3 right-3 z-10 w-11 h-11 rounded-full bg-black/60 hover:bg-black/75 flex items-center justify-center"
        >
          <X className="w-5 h-5 text-white" />
        </button>

        <div ref={scrollRef} className="relative flex-1 min-h-0 overflow-y-auto overscroll-contain">
          {product.image_url && (
            <button
              ref={photoRef}
              type="button"
              onClick={() => setPhotoOpen(true)}
              aria-label="Voir la photo en entier"
              className="relative block w-full aspect-square bg-surface-input"
            >
              <img src={product.image_url} alt="" className="absolute inset-0 w-full h-full object-cover" />
              <span className="absolute left-3 bottom-3 w-8 h-8 rounded-full bg-black/60 flex items-center justify-center">
                <Maximize2 className="w-4 h-4 text-white" />
              </span>
            </button>
          )}

          <div ref={essentialsRef} className="px-5 pt-4">
            <h2 className={cn('text-lg font-bold text-content-primary leading-snug', !product.image_url && 'pr-12 min-h-[44px] flex items-center')}>
              {product.name}
            </h2>
            <div className="mt-2 flex flex-wrap items-center justify-between gap-x-3 gap-y-2 min-h-[48px]">
              <div>
                {mustChoose && priceVaries(product) && <p className="text-xs text-content-secondary">À partir de</p>}
                <p className="text-xl font-black text-brand-600 dark:text-brand-400 tabular-nums whitespace-nowrap">
                  {formatCurrency(mustChoose ? fromPrice(product) : effectivePrice(product, variant), currency)}
                </p>
                {/* À côté de la quantité : les options dessous ne bougent pas */}
                {canAdd && !mustChoose && count === left && (
                  <p role="status" className="text-xs text-content-secondary">
                    {left === 1 ? 'Dernier disponible' : `Plus que ${left} disponibles`}
                  </p>
                )}
              </div>
              {canAdd && (
                <div className="flex items-center rounded-full border border-surface-border">
                  <button
                    type="button"
                    aria-label="Diminuer la quantité"
                    disabled={count <= 1}
                    onClick={() => setWanted(count - 1)}
                    className="w-11 h-11 rounded-full flex items-center justify-center text-content-primary hover:bg-surface-hover disabled:opacity-40"
                  >
                    <Minus className="w-4 h-4" />
                  </button>
                  <span
                    aria-live="polite"
                    aria-label={`Quantité : ${count}`}
                    className="min-w-[24px] text-center font-bold text-content-primary tabular-nums"
                  >
                    {count}
                  </span>
                  <button
                    type="button"
                    aria-label="Augmenter la quantité"
                    disabled={left != null && count >= left}
                    onClick={() => setWanted(count + 1)}
                    className="w-11 h-11 rounded-full flex items-center justify-center text-content-primary hover:bg-surface-hover disabled:opacity-40"
                  >
                    <Plus className="w-4 h-4" />
                  </button>
                </div>
              )}
            </div>
            {inCart > 0 && <p className="mt-1 text-xs text-content-secondary">Déjà {inCart} dans votre panier</p>}

            {variants.length > 0 && (
              <div ref={optionsRef} className="mt-4" role="radiogroup" aria-label="Options">
                <div className="flex items-center justify-between gap-3">
                  <p
                    role={variantMissing ? 'alert' : undefined}
                    className={cn('flex items-center gap-1.5 text-sm font-semibold',
                      variantMissing ? 'text-status-error' : 'text-content-primary')}
                  >
                    {variantMissing && <AlertCircle className="w-4 h-4 shrink-0" />}
                    {variantMissing ? 'Choisissez d’abord une option' : variants.length === 1 ? 'Option' : 'Choisissez une option'}
                  </p>
                  {variants.length > 1 && (
                    <span className="text-xs text-content-secondary shrink-0">{variants.length} options</span>
                  )}
                </div>
                <div className="mt-2 flex flex-wrap gap-2">
                  {variants.map((v) => {
                    const out = isSoldOut(product, v);
                    const selected = v.id === variant?.id;
                    return (
                      <button
                        key={v.id}
                        type="button"
                        role="radio"
                        aria-checked={selected}
                        disabled={out}
                        onClick={() => { setVariant(v); setVariantMissing(false); }}
                        className={cn(
                          'min-w-[56px] min-h-[48px] max-w-full px-3.5 py-1.5 rounded-xl border text-center text-sm transition-colors',
                          selected ? 'border-brand-600 ring-1 ring-brand-600 bg-badge-brand'
                            : out ? 'border-surface-border cursor-not-allowed'
                            : 'border-surface-border hover:border-brand-500 hover:bg-surface-hover',
                        )}
                      >
                        <span className={cn('block font-semibold break-words',
                          out ? 'line-through text-content-secondary' : 'text-content-primary')}>{v.name}</span>
                        {(out || priceVaries(product)) && (
                          <span className="block text-xs text-content-secondary">
                            {out ? 'Épuisé' : formatCurrency(effectivePrice(product, v), currency)}
                          </span>
                        )}
                      </button>
                    );
                  })}
                </div>
              </div>
            )}
          </div>

          <div className="px-5 pt-4 pb-5 space-y-3">
            {product.description && (
              <p className="text-sm text-content-secondary whitespace-pre-line break-words">{product.description}</p>
            )}
            {fromLink && (
              <button
                type="button"
                onClick={onClose}
                className="w-full min-h-[44px] text-sm font-semibold text-content-secondary hover:text-content-primary"
              >
                Voir toute la boutique
              </button>
            )}
          </div>
        </div>

        <div className="shrink-0 border-t border-surface-border px-4 pt-3 pb-[calc(0.75rem+env(safe-area-inset-bottom))]">
          <button
            type="button"
            disabled={!canAdd}
            onClick={add}
            className={cn(
              'w-full min-h-[52px] px-4 py-2 flex flex-wrap items-center gap-x-3 rounded-xl bg-brand-600 hover:bg-brand-700 text-white font-semibold disabled:opacity-50 disabled:cursor-not-allowed transition-colors',
              canAdd && !mustChoose ? 'justify-between' : 'justify-center',
            )}
          >
            <span>{label}</span>
            {canAdd && !mustChoose && (
              <span className="tabular-nums whitespace-nowrap">
                {formatCurrency(effectivePrice(product, variant) * count, currency)}
              </span>
            )}
          </button>
        </div>
      </div>

      {photoOpen && product.image_url && (
        <div
          role="dialog"
          aria-modal="true"
          aria-label={`Photo : ${product.name}`}
          className="fixed inset-0 z-[60] bg-black flex items-center justify-center"
          onClick={(e) => { e.stopPropagation(); setPhotoOpen(false); }}
        >
          <img src={product.image_url} alt={product.name} className="max-w-full max-h-full object-contain" />
          <button
            type="button"
            autoFocus
            aria-label="Fermer la photo"
            className="absolute top-3 right-3 w-11 h-11 rounded-full bg-white/20 hover:bg-white/30 flex items-center justify-center"
          >
            <X className="w-5 h-5 text-white" />
          </button>
        </div>
      )}
    </div>
  );
}
