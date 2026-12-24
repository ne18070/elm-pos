'use client';

import { useState, useEffect, useMemo, useCallback } from 'react';
import { useRouter } from 'next/navigation';
import {
  ShoppingCart, Plus, Minus, X, Package,
  Search, MapPin, Phone, Loader2, AlertCircle,
  ChevronLeft, Store, Truck, CreditCard, Banknote,
  MessageCircle, Check, LayoutGrid, List, ArrowUpDown,
  SlidersHorizontal, Eye, EyeOff, Navigation,
} from 'lucide-react';
import {
  getBoutiqueInfo, getBoutiqueProducts, createBoutiqueOrder, shopTakesOrders, boutiqueDeliveryFee,
  deliveryDistance, deliveryZoneFor, hasDeliveryZones, normalizeLivreurCode, offersDelivery, type DeliveryLocation,
  type BoutiqueInfo, type BoutiqueProduct, type BoutiqueVariant, type BoutiqueCartItem,
} from '@services/supabase/boutique';
import { clearOrderRequest, orderRequestId, rememberAlreadySent, rememberSentOrder } from '@/lib/order-request';
import { availableFor, effectivePrice, fromPrice, isSoldOut, priceVaries } from '@/lib/boutique-product';
import { ProductSheet } from '@/components/boutique/ProductSheet';
import { ProductThumb } from '@/components/boutique/ProductThumb';
import { shopDirectionsUrl } from '@/lib/shop-location';
import { readCurrentPosition } from '@/lib/current-position';
import { distanceLabel } from '@/lib/order-delivery';
import { formatCurrency } from '@/lib/utils';
import { rememberLivreurInvite } from '@/lib/delivery-share';
import { BusinessDescription } from '@/components/shared/BusinessDescription';
import { ShopOpeningHours, useShopOpening } from '@/components/shared/ShopOpening';
import { isRestaurant } from '@domain/opening-hours';
import { PRODUCT_PARAM, boutiqueConfirmationPath, rememberBoutique, useBoutiqueParams } from '@/lib/boutique-routes';

// ------ Types -----------------------------------------------------------------------

type DeliveryType  = 'pickup' | 'delivery';
type PaymentMethod = 'cash' | 'mobile_money' | 'lien_paiement';
type ViewMode      = 'grid' | 'list';
type SortKey       = 'default' | 'price_asc' | 'price_desc' | 'name';

const BOU_PAGE_SIZE = 20;

interface CartEntry extends BoutiqueCartItem {
  key: string;
}

// ------ Helpers ---------------------------------------------------------------------

function cartKey(productId: string, variantId?: string) {
  return variantId ? `${productId}:${variantId}` : productId;
}

/** Panier aux prix actuels de la boutique ; un article retiré de la vente quitte le panier */
function repriceCart(cart: CartEntry[], products: BoutiqueProduct[]): CartEntry[] {
  return cart.flatMap((item) => {
    const product = products.find((p) => p.id === item.product_id);
    const variant = product?.variants?.find((v) => v.id === item.variant_id);
    if (!product || (item.variant_id && !variant)) return [];
    return [{ ...item, price: effectivePrice(product, variant) }];
  });
}

/** « Savon : 1 000 F → 1 200 F », et les articles qui ont quitté le panier */
function cartChanges(before: CartEntry[], after: CartEntry[], currency: string): string[] {
  return before.flatMap((item) => {
    const now = after.find((i) => i.product_id === item.product_id && i.variant_id === item.variant_id);
    if (!now) return [`${item.name} : plus en vente, retiré du panier`];
    if (now.price === item.price) return [];
    return [`${item.name} : ${formatCurrency(item.price, currency)} → ${formatCurrency(now.price, currency)}`];
  });
}

// ------ ProductCard (grid) ----------------------------------------------------------

interface ProductCardProps {
  product:  BoutiqueProduct;
  currency: string;
  cartQty:  number;
  /** « + » s'arrête à ce qui reste, panier compris */
  cart:     BoutiqueCartItem[];
  onAdd:    (product: BoutiqueProduct, variant?: BoutiqueVariant) => void;
  onRemove: (product: BoutiqueProduct, variant?: BoutiqueVariant) => void;
  /** Fiche : description, option et quantité */
  onOpen:   (product: BoutiqueProduct) => void;
}

/** « À partir de » quand les options n'ont pas toutes le même prix, comme sur la fiche */
function ProductPrice({ product, currency, atMax }: { product: BoutiqueProduct; currency: string; atMax: boolean }) {
  return (
    <span className="font-bold text-brand-500 text-sm">
      {priceVaries(product) && <span className="block text-[11px] font-medium text-content-secondary">À partir de</span>}
      {formatCurrency(fromPrice(product), currency)}
      {atMax && <span role="status" className="block text-[11px] font-medium text-content-secondary">Stock atteint</span>}
    </span>
  );
}

function ProductCard({ product, currency, cartQty, cart, onAdd, onRemove, onOpen }: ProductCardProps) {
  const [showVariants, setShowVariants] = useState(false);
  const hasVariants = product.variants?.length > 0;
  const outOfStock  = product.track_stock && (product.stock ?? 0) <= 0;
  const atMax       = !hasVariants && cartQty > 0 && availableFor(product, undefined, cart) === 0;

  return (
    <>
      <div
        className={`bg-surface-card rounded-2xl shadow-sm border border-surface-border overflow-hidden flex flex-col transition-all hover:shadow-md hover:border-brand-500/20 cursor-pointer ${outOfStock ? 'opacity-60' : ''}`}
        onClick={() => onOpen(product)}
      >
        {/* Image */}
        <div className="relative aspect-square bg-surface-input flex items-center justify-center overflow-hidden">
          {product.image_url ? (
            <ProductThumb src={product.image_url} alt={product.name} className="w-full h-full object-cover" />
          ) : (
            <Package className="w-10 h-10 text-content-muted" />
          )}
          {outOfStock && (
            <div className="absolute inset-0 bg-black/40 flex items-center justify-center">
              <span className="text-[10px] font-bold text-white bg-status-error px-2 py-0.5 rounded-full uppercase tracking-wide">Épuisé</span>
            </div>
          )}
          {cartQty > 0 && (
            <div className="absolute top-2 right-2 w-5 h-5 bg-brand-600 rounded-full flex items-center justify-center">
              <span className="text-[10px] font-black text-white">{cartQty}</span>
            </div>
          )}
        </div>

        {/* Infos */}
        <div className="p-3 flex flex-col gap-2 flex-1">
          {/* Bouton pour le clavier ; le clic remonte à la carte */}
          <button type="button" className="text-left font-semibold text-content-primary text-sm leading-snug line-clamp-2">{product.name}</button>
          {product.description && (
            <p className="text-xs text-content-muted line-clamp-2">{product.description}</p>
          )}

          <div className="flex flex-wrap items-center justify-between gap-x-2 gap-y-1.5 mt-auto pt-1">
            <ProductPrice product={product} currency={currency} atMax={atMax} />

            {!outOfStock && !hasVariants && (
              cartQty > 0 ? (
                <div className="flex items-center gap-1.5">
                  <button
                    onClick={(e) => { e.stopPropagation(); onRemove(product); }}
                    className="w-7 h-7 rounded-full bg-surface-input hover:bg-surface-hover border border-surface-border flex items-center justify-center transition-colors"
                  >
                    <Minus className="w-3 h-3 text-content-primary" />
                  </button>
                  <span className="text-sm font-bold text-content-primary min-w-[16px] text-center">{cartQty}</span>
                  <button
                    onClick={(e) => { e.stopPropagation(); onAdd(product); }}
                    disabled={atMax}
                    aria-label="Ajouter un article"
                    className="w-7 h-7 rounded-full bg-brand-600 hover:bg-brand-700 disabled:opacity-40 disabled:cursor-not-allowed flex items-center justify-center transition-colors"
                  >
                    <Plus className="w-3 h-3 text-white" />
                  </button>
                </div>
              ) : (
                <button
                  onClick={(e) => { e.stopPropagation(); onAdd(product); }}
                  className="w-8 h-8 rounded-full bg-brand-600 hover:bg-brand-700 flex items-center justify-center transition-colors shadow-sm"
                >
                  <Plus className="w-4 h-4 text-white" />
                </button>
              )
            )}

            {!outOfStock && hasVariants && (
              <button
                onClick={(e) => { e.stopPropagation(); setShowVariants(true); }}
                className="text-xs font-semibold text-brand-500 bg-brand-500/10 border border-brand-500/20 hover:bg-brand-500/20 px-3 py-1.5 rounded-full transition-colors"
              >
                {cartQty > 0 ? `${cartQty} ajouté${cartQty > 1 ? 's' : ''}` : 'Choisir'}
              </button>
            )}
          </div>
        </div>
      </div>

      {showVariants && (
        <VariantModal product={product} currency={currency} cart={cart} onAdd={onAdd} onClose={() => setShowVariants(false)} />
      )}
    </>
  );
}

// ------ ProductListItem (list) -------------------------------------------------------

function ProductListItem({ product, currency, cartQty, cart, onAdd, onRemove, onOpen }: ProductCardProps) {
  const [showVariants, setShowVariants] = useState(false);
  const hasVariants = product.variants?.length > 0;
  const outOfStock  = product.track_stock && (product.stock ?? 0) <= 0;
  const atMax       = !hasVariants && cartQty > 0 && availableFor(product, undefined, cart) === 0;

  return (
    <>
      <div className={`bg-surface-card rounded-2xl border border-surface-border flex items-center gap-3 p-3 transition-all hover:border-brand-500/20 hover:shadow-sm cursor-pointer ${outOfStock ? 'opacity-60' : ''}`} onClick={() => onOpen(product)}>
        {/* Image */}
        <div className="relative w-16 h-16 sm:w-20 sm:h-20 rounded-xl bg-surface-input flex items-center justify-center overflow-hidden shrink-0">
          {product.image_url ? (
            <ProductThumb src={product.image_url} alt={product.name} className="w-full h-full object-cover" />
          ) : (
            <Package className="w-6 h-6 text-content-muted" />
          )}
          {outOfStock && (
            <div className="absolute inset-0 bg-black/40 flex items-center justify-center rounded-xl">
              <span className="text-[9px] font-bold text-white uppercase">Épuisé</span>
            </div>
          )}
        </div>

        {/* Infos */}
        <div className="flex-1 min-w-0">
          <button type="button" className="block text-left font-semibold text-content-primary text-sm leading-snug line-clamp-1">{product.name}</button>
          {product.description && (
            <p className="text-xs text-content-muted line-clamp-1 mt-0.5">{product.description}</p>
          )}
          <div className="mt-1"><ProductPrice product={product} currency={currency} atMax={atMax} /></div>
        </div>

        {/* Action : ne pas ouvrir la fiche en même temps */}
        <div className="shrink-0" onClick={(e) => e.stopPropagation()}>
          {outOfStock ? (
            <span className="text-[10px] text-status-error font-bold bg-badge-error px-2 py-1 rounded-lg">Épuisé</span>
          ) : hasVariants ? (
            <button
              onClick={() => setShowVariants(true)}
              className="text-xs font-semibold text-brand-500 bg-brand-500/10 border border-brand-500/20 hover:bg-brand-500/20 px-3 py-2 rounded-xl transition-colors whitespace-nowrap"
            >
              {cartQty > 0 ? `${cartQty} ✓` : 'Choisir'}
            </button>
          ) : cartQty > 0 ? (
            <div className="flex items-center gap-2">
              <button
                onClick={() => onRemove(product)}
                className="w-8 h-8 rounded-full bg-surface-input hover:bg-surface-hover border border-surface-border flex items-center justify-center transition-colors"
              >
                <Minus className="w-3.5 h-3.5 text-content-primary" />
              </button>
              <span className="text-sm font-bold text-content-primary w-5 text-center">{cartQty}</span>
              <button
                onClick={() => onAdd(product)}
                disabled={atMax}
                aria-label="Ajouter un article"
                className="w-8 h-8 rounded-full bg-brand-600 hover:bg-brand-700 disabled:opacity-40 disabled:cursor-not-allowed flex items-center justify-center transition-colors"
              >
                <Plus className="w-3.5 h-3.5 text-white" />
              </button>
            </div>
          ) : (
            <button
              onClick={() => onAdd(product)}
              className="w-9 h-9 rounded-full bg-brand-600 hover:bg-brand-700 flex items-center justify-center transition-colors shadow-sm"
            >
              <Plus className="w-4 h-4 text-white" />
            </button>
          )}
        </div>
      </div>

      {showVariants && (
        <VariantModal product={product} currency={currency} cart={cart} onAdd={onAdd} onClose={() => setShowVariants(false)} />
      )}
    </>
  );
}

// ------ Modal variantes (partagée) --------------------------------------------------

function VariantModal({
  product, currency, cart, onAdd, onClose,
}: { product: BoutiqueProduct; currency: string; cart: BoutiqueCartItem[]; onAdd: (p: BoutiqueProduct, v: BoutiqueVariant) => void; onClose: () => void }) {
  return (
    <div className="fixed inset-0 z-50 flex items-end sm:items-center justify-center bg-black/50 p-4" onClick={onClose}>
      <div
        className="bg-surface-card rounded-2xl w-full max-w-sm overflow-hidden shadow-2xl border border-surface-border"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="flex items-center justify-between p-4 border-b border-surface-border">
          <div>
            <h3 className="font-bold text-content-primary">{product.name}</h3>
            <p className="text-xs text-content-muted mt-0.5">Choisissez une option</p>
          </div>
          <button onClick={onClose} className="p-2 rounded-full hover:bg-surface-hover">
            <X className="w-4 h-4 text-content-muted" />
          </button>
        </div>
        <div className="p-4 space-y-2 max-h-[60vh] overflow-y-auto">
          {product.variants.map((variant) => {
            const vPrice    = effectivePrice(product, variant);
            const vOutStock = availableFor(product, variant, cart) === 0;
            return (
              <button
                key={variant.id}
                disabled={vOutStock}
                onClick={() => { onAdd(product, variant); onClose(); }}
                className={`w-full flex items-center justify-between p-3 rounded-xl border text-left transition-colors ${
                  vOutStock
                    ? 'border-surface-border bg-surface-input opacity-50 cursor-not-allowed'
                    : 'border-surface-border hover:border-brand-500 hover:bg-surface-hover'
                }`}
              >
                <span className="font-medium text-content-primary">{variant.name}</span>
                <div className="flex items-center gap-3">
                  {vOutStock && <span className="text-xs text-status-error">{isSoldOut(product, variant) ? 'Épuisé' : 'Stock atteint'}</span>}
                  <span className="font-bold text-brand-500">{formatCurrency(vPrice, currency)}</span>
                  {!vOutStock && <Plus className="w-4 h-4 text-brand-500" />}
                </div>
              </button>
            );
          })}
        </div>
      </div>
    </div>
  );
}

// ------ Page principale -------------------------------------------------------------

export default function BoutiquePage() {
  const { businessId, productId } = useBoutiqueParams();
  const router = useRouter();

  // ---- Données
  const [info,     setInfo]     = useState<BoutiqueInfo | null>(null);
  const [products, setProducts] = useState<BoutiqueProduct[]>([]);
  const [loading,  setLoading]  = useState(true);
  const [loadErr,  setLoadErr]  = useState<string | null>(null);

  // ---- UI
  const [search,         setSearch]         = useState('');
  const [activeCategory, setActiveCategory] = useState<string | null>(null);
  const [viewMode,       setViewMode]       = useState<ViewMode>('grid');
  const [sortBy,         setSortBy]         = useState<SortKey>('default');
  const [showOutOfStock, setShowOutOfStock] = useState(false);
  const [showFilters,    setShowFilters]    = useState(false);
  const [bouPage,        setBouPage]        = useState(1);
  const [showCart,       setShowCart]       = useState(false);
  const [showCheckout,   setShowCheckout]   = useState(false);

  // ---- Fiche produit : carte touchée, ou lien ?produit=<id> (ouverte à l'arrivée)
  const [detailProduct,  setDetailProduct]  = useState<BoutiqueProduct | null>(null);
  const [productMissing, setProductMissing] = useState(false);
  /** Boutique qui ne prend plus de commandes en ligne (migration 253) */
  const [closed, setClosed] = useState(false);
  /** Horaires (migration 264) : un restaurant fermé refuse la commande, une boutique la traite à l'ouverture */
  const opening = useShopOpening(info);
  const outsideHours = !!opening && !opening.open;
  const refusesNow = outsideHours && !!info && isRestaurant(info);

  // ---- Panier
  const [cart, setCart] = useState<CartEntry[]>([]);

  // ---- Checkout
  const [customerName,    setCustomerName]    = useState('');
  const [customerPhone,   setCustomerPhone]   = useState('');
  const [deliveryType,    setDeliveryType]    = useState<DeliveryType>('pickup');
  const [deliveryAddress, setDeliveryAddress] = useState('');
  const [location, setLocation] = useState<DeliveryLocation | null>(null);
  const [locating, setLocating] = useState(false);
  const [locationError, setLocationError] = useState<string | null>(null);
  const [paymentMethod,   setPaymentMethod]   = useState<PaymentMethod>('cash');
  // Livreur du client, code ELM (migration 232) : pas de frais boutique, payé d'avance
  const [ownLivreur,      setOwnLivreur]      = useState(false);
  const [livreurCode,     setLivreurCode]     = useState('');
  // Son livreur n'a pas encore l'appli (migration 233) : nom + numéro, la commande l'attend
  const [livreurWithoutApp, setLivreurWithoutApp] = useState(false);
  const [livreurName,     setLivreurName]     = useState('');
  const [livreurPhone,    setLivreurPhone]    = useState('');
  const [notes,           setNotes]           = useState('');
  const [submitting,      setSubmitting]      = useState(false);
  const [submitError,     setSubmitError]     = useState<string | null>(null);

  useEffect(() => {
    if (!businessId) {
      setLoadErr("Lien de boutique invalide.");
      setLoading(false);
      return;
    }
    (async () => {
      try {
        const bInfo = await getBoutiqueInfo(businessId);
        if (!bInfo) { setLoadErr("Cette boutique n'existe pas."); return; }
        setInfo(bInfo);
        shopTakesOrders(bInfo.id).then((open) => setClosed(!open)).catch(() => {});
        rememberBoutique({ id: bInfo.id, name: bInfo.name, logo_url: bInfo.logo_url });
        setProducts(await getBoutiqueProducts(bInfo.id));
      } catch {
        setLoadErr("Impossible de charger la boutique. Réessayez.");
      } finally {
        setLoading(false);
      }
    })();
  }, [businessId]);

  // Boutique sans frais de livraison (relue après une erreur) : retrait seulement (244)
  useEffect(() => {
    if (info && !offersDelivery(info)) setDeliveryType('pickup');
  }, [info]);

  // Une seule fois, catalogue chargé : produit masqué ou supprimé → simple message
  const [linkHandled, setLinkHandled] = useState(false);
  useEffect(() => {
    if (linkHandled || loading || !productId) return;
    setLinkHandled(true);
    const wanted = productId.toLowerCase();
    const linked = products.find((p) => p.id.toLowerCase() === wanted);
    if (linked) setDetailProduct(linked);
    else if (info) setProductMissing(true);
  }, [linkHandled, loading, productId, products, info]);

  /** Retire ?produit= de l'adresse : un rechargement montre la boutique, pas la fiche */
  const closeDetail = useCallback(() => {
    setDetailProduct(null);
    try {
      const url = new URL(window.location.href);
      if (url.searchParams.has(PRODUCT_PARAM)) {
        url.searchParams.delete(PRODUCT_PARAM);
        window.history.replaceState(window.history.state, '', url.toString());
      }
    } catch { /* adresse non modifiable : sans conséquence */ }
  }, []);

  const categories = useMemo(() => {
    const seen = new Map<string, { id: string; name: string; color: string | null }>();
    products.forEach((p) => { if (p.category) seen.set(p.category.id, p.category); });
    return Array.from(seen.values());
  }, [products]);

  const filtered = useMemo(() => {
    let result = products.filter((p) => {
      if (!showOutOfStock && p.track_stock && (p.stock ?? 0) <= 0) return false;
      if (activeCategory && p.category_id !== activeCategory) return false;
      if (search) {
        const q = search.toLowerCase();
        return p.name.toLowerCase().includes(q) || (p.description ?? '').toLowerCase().includes(q);
      }
      return true;
    });
    if (sortBy === 'price_asc')  return [...result].sort((a, b) => fromPrice(a) - fromPrice(b));
    if (sortBy === 'price_desc') return [...result].sort((a, b) => fromPrice(b) - fromPrice(a));
    if (sortBy === 'name')       return [...result].sort((a, b) => a.name.localeCompare(b.name, 'fr'));
    return result;
  }, [products, activeCategory, search, sortBy, showOutOfStock]);

  useEffect(() => { setBouPage(1); }, [activeCategory, search, sortBy, showOutOfStock]);

  const bouTotalPages = Math.max(1, Math.ceil(filtered.length / BOU_PAGE_SIZE));
  const safeBouPage   = Math.min(bouPage, bouTotalPages);
  const pagedProducts = filtered.slice((safeBouPage - 1) * BOU_PAGE_SIZE, safeBouPage * BOU_PAGE_SIZE);

  const cartTotal = cart.reduce((s, i) => s + i.price * i.quantity, 0);
  const cartCount = cart.reduce((s, i) => s + i.quantity, 0);
  // null : frais non indiqués par la boutique (ou retrait)
  const withOwnLivreur = ownLivreur && deliveryType === 'delivery';
  const invitesLivreur = withOwnLivreur && livreurWithoutApp;
  const livreurPhoneOk = livreurPhone.replace(/\D/g, '').length >= 9;
  const livreurCodeOk = normalizeLivreurCode(livreurCode) != null;
  const livreurReady = invitesLivreur ? livreurPhoneOk && livreurName.trim() !== '' : livreurCodeOk;
  // Livraison seulement si la boutique a indiqué ses frais (migration 244) : total exact
  // avant de commander, sans appel à la boutique
  const canDeliver = !!info && offersDelivery(info);
  const deliveryFee = info && deliveryType === 'delivery' && !withOwnLivreur ? boutiqueDeliveryFee(info, cartTotal, location) : null;
  // Frais selon la distance (migration 216) : la position de livraison les détermine
  const byDistance  = !!info && deliveryType === 'delivery' && hasDeliveryZones(info);
  const distance    = info && byDistance ? deliveryDistance(info, location) : null;
  const inZone      = !!info && byDistance && !!deliveryZoneFor(info, location);
  const orderTotal  = cartTotal + (deliveryFee ?? 0);

  const addToCart = useCallback((product: BoutiqueProduct, variant?: BoutiqueVariant, quantity = 1) => {
    const key   = cartKey(product.id, variant?.id);
    const price = effectivePrice(product, variant);
    const name  = variant ? `${product.name} — ${variant.name}` : product.name;
    setCart((prev) => {
      // Touches rapprochées : le panier ne dépasse jamais ce que la boutique peut fournir
      const added = Math.min(quantity, availableFor(product, variant, prev) ?? quantity);
      if (added <= 0) return prev;
      const existing = prev.find((i) => i.key === key);
      if (existing) return prev.map((i) => i.key === key ? { ...i, quantity: i.quantity + added } : i);
      return [...prev, { key, product_id: product.id, variant_id: variant?.id, name, price, quantity: added }];
    });
  }, []);

  const removeFromCart = useCallback((product: BoutiqueProduct, variant?: BoutiqueVariant) => {
    const key = cartKey(product.id, variant?.id);
    setCart((prev) => {
      const existing = prev.find((i) => i.key === key);
      if (!existing) return prev;
      if (existing.quantity === 1) return prev.filter((i) => i.key !== key);
      return prev.map((i) => i.key === key ? { ...i, quantity: i.quantity - 1 } : i);
    });
  }, []);

  const clearCart = useCallback(() => setCart([]), []);

  /** Articles de ce produit au panier, toutes options confondues */
  function getCartQty(productId: string) {
    return cart.filter((i) => i.product_id === productId).reduce((n, i) => n + i.quantity, 0);
  }

  /** Position de l'appareil = lieu de livraison ; trop vague, elle fausserait les frais */
  async function locate() {
    setLocating(true);
    setLocationError(null);
    const position = await readCurrentPosition();
    setLocating(false);
    if (!position) {
      setLocationError('Position introuvable. Activez la localisation et autorisez-la pour ce site, puis réessayez.');
    } else if (position.accuracy > 500) {
      setLocationError('Position trop imprécise pour calculer vos frais. Réessayez depuis un téléphone, GPS activé.');
    } else {
      // 6 décimales, comme le point enregistré : la distance doit être celle du serveur
      setLocation({ latitude: Number(position.latitude.toFixed(6)), longitude: Number(position.longitude.toFixed(6)) });
    }
  }

  async function handlePlaceOrder(e: React.FormEvent) {
    e.preventDefault();
    if (!info || cart.length === 0) return;
    if (withOwnLivreur && !livreurReady) {
      setSubmitError(invitesLivreur
        ? 'Indiquez le nom et le numéro de votre livreur (9 chiffres, ex. 77 000 00 00).'
        : 'Code livreur incomplet : « LV- » suivi de 6 lettres ou chiffres, ex. LV-7K3Q9P.');
      return;
    }
    setSubmitError(null);
    setSubmitting(true);
    try {
      const result = await createBoutiqueOrder({
        // Même identifiant si le client renvoie après une coupure : une seule commande
        request_id:       orderRequestId(info.id),
        business_id:      info.id,
        customer_name:    customerName.trim(),
        customer_phone:   customerPhone.trim(),
        delivery_address: deliveryType === 'delivery' ? deliveryAddress.trim() : undefined,
        delivery_type:    deliveryType,
        payment_method:   paymentMethod,
        // Son livreur : aucun frais boutique, rien à vérifier côté serveur
        delivery_fee:     deliveryType === 'delivery' && !withOwnLivreur ? (deliveryFee ?? 0) : undefined,
        expected_subtotal: cartTotal,
        livreur_code:     withOwnLivreur && !invitesLivreur ? normalizeLivreurCode(livreurCode) ?? undefined : undefined,
        livreur_phone:    invitesLivreur ? livreurPhone.trim() : undefined,
        livreur_name:     invitesLivreur ? livreurName.trim() : undefined,
        delivery_location: byDistance && location ? location : undefined,
        items:            cart.map((i) => ({ product_id: i.product_id, variant_id: i.variant_id, name: i.name, price: i.price, quantity: i.quantity })),
        notes:            notes.trim() || undefined,
      });
      clearOrderRequest(info.id);
      if (result.changed) rememberAlreadySent(result.payment_token);
      // Déjà reçue puis modifiée : ce formulaire n'est pas la commande de la boutique
      else rememberSentOrder(result.payment_token, {
        shop_name: info.name, currency: info.currency, total: orderTotal,
        delivery_type: deliveryType, payment_method: paymentMethod, own_livreur: withOwnLivreur,
      });
      // Invitation proposée sur la confirmation (bouton : un clic n'est jamais bloqué)
      if (invitesLivreur && !result.changed) {
        rememberLivreurInvite(result.payment_token, {
          name: livreurName.trim(), phone: livreurPhone.trim(), shop: info.name,
        });
      }
      clearCart();
      router.push(boutiqueConfirmationPath(businessId ?? info.id, result.payment_token));
    } catch (err) {
      let message = err instanceof Error ? err.message : "Une erreur est survenue. Réessayez.";
      if ((err as { hint?: string }).hint === 'delivery_unavailable') {
        // Frais retirés entre-temps : la boutique relue repasse la commande en retrait
        const fresh = await getBoutiqueInfo(info.id).catch(() => null);
        if (fresh) setInfo(fresh);
      }
      if (message.startsWith('FRAIS_LIVRAISON_MODIFIES') || message.startsWith('PRIX_MODIFIES')) {
        // Nouveau total affiché : le client le revoit avant de confirmer. Les prix aussi sont
        // relus : les frais dépendent du sous-total (livraison gratuite dès un montant).
        const [fresh, freshProducts] = await Promise.all([
          getBoutiqueInfo(info.id).catch(() => null),
          getBoutiqueProducts(info.id).catch(() => []),
        ]);
        if (fresh) setInfo(fresh);
        if (freshProducts.length > 0) {
          const updated = repriceCart(cart, freshProducts);
          setProducts(freshProducts);
          setCart(updated);
          const changes = cartChanges(cart, updated, info.currency);
          if (changes.length > 0) {
            message = ['Des prix ont changé dans la boutique :', ...changes, 'Vérifiez le nouveau total avant de commander.'].join('\n');
          }
        }
      }
      // Coupure réseau (« Failed to fetch », « Load failed »… selon le navigateur)
      if (/failed to fetch|load failed|networkerror|network request failed/i.test(message)) {
        message = 'Pas de réponse de la boutique. Vérifiez votre connexion et réessayez : votre commande ne sera pas envoyée deux fois.';
      }
      setSubmitError(message.replace(/^[A-Z][A-Z_]+:\s*/, ''));
    } finally {
      setSubmitting(false);
    }
  }

  const activeFilterCount = (activeCategory ? 1 : 0) + (sortBy !== 'default' ? 1 : 0) + (showOutOfStock ? 1 : 0);

  // ------ States de chargement / erreur -------------------------------------------

  if (loading) {
    return (
      <div className="min-h-screen bg-surface flex items-center justify-center">
        <div className="text-center space-y-3">
          <Loader2 className="w-10 h-10 animate-spin text-brand-600 mx-auto" />
          <p className="text-content-muted text-sm">Chargement de la boutique...</p>
        </div>
      </div>
    );
  }

  if (loadErr || !info) {
    return (
      <div className="min-h-screen bg-surface flex items-center justify-center p-6">
        <div className="bg-surface-card rounded-2xl shadow-sm border border-surface-border p-8 text-center max-w-sm w-full space-y-4">
          <AlertCircle className="w-12 h-12 text-status-error mx-auto" />
          <p className="font-semibold text-content-primary">{loadErr ?? "Boutique introuvable"}</p>
          <button onClick={() => window.location.reload()} className="w-full py-3 rounded-xl bg-brand-600 text-white font-semibold text-sm hover:bg-brand-700 transition-colors">
            Réessayer
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-surface pb-32">

      {/* ---- Header ------------------------------------------------------------ */}
      <header className="sticky top-0 z-30 bg-surface-card border-b border-surface-border shadow-sm pt-[env(safe-area-inset-top)]">
        <div className="max-w-4xl mx-auto px-4 py-3 flex items-center gap-3">

          {/* Logo + nom */}
          <div className="flex items-center gap-3 flex-1 min-w-0">
            <div className="w-10 h-10 rounded-xl border border-surface-border overflow-hidden shrink-0 bg-white">
              {info.logo_url ? (
                <img src={info.logo_url} alt={info.name} className="w-full h-full object-contain" />
              ) : (
                <div className="w-full h-full bg-brand-600 flex items-center justify-center">
                  <Store className="w-5 h-5 text-white" />
                </div>
              )}
            </div>
            <div className="min-w-0">
              <h1 className="font-bold text-content-primary text-sm sm:text-base truncate">{info.name}</h1>
              <div className="flex items-center gap-2 flex-wrap">
                {info.address && (
                  <p className="text-xs text-content-muted truncate flex items-center gap-1">
                    <MapPin className="w-3 h-3 shrink-0" />{info.address}
                  </p>
                )}
                {shopDirectionsUrl(info) && (
                  <a href={shopDirectionsUrl(info)!} target="_blank" rel="noreferrer" className="text-xs text-content-brand font-semibold flex items-center gap-1 hover:underline shrink-0">
                    <Navigation className="w-3 h-3 shrink-0" />M&apos;y rendre
                  </a>
                )}
                {info.phone && (
                  <a href={`tel:${info.phone}`} className="text-xs text-content-muted flex items-center gap-1 hover:text-brand-500 transition-colors shrink-0">
                    <Phone className="w-3 h-3 shrink-0" />{info.phone}
                  </a>
                )}
              </div>
            </div>
          </div>

          {/* ELM logo */}
          <img src="/logo.png" alt="ELM" className="h-8 w-auto shrink-0 object-contain hidden sm:block" />

          {/* Panier */}
          <button
            onClick={() => setShowCart(true)}
            className="relative flex items-center gap-2 bg-brand-600 hover:bg-brand-700 text-white px-3 sm:px-4 py-2 rounded-xl font-semibold text-sm transition-colors shadow-sm shrink-0"
          >
            <ShoppingCart className="w-4 h-4" />
            <span className="hidden sm:inline">Panier</span>
            {cartCount > 0 && (
              <span className="absolute -top-1.5 -right-1.5 w-5 h-5 bg-red-500 text-white text-xs font-bold rounded-full flex items-center justify-center">
                {cartCount > 9 ? '9+' : cartCount}
              </span>
            )}
          </button>
        </div>

        {/* Barre de recherche */}
        <div className="max-w-4xl mx-auto px-4 pb-3">
          <div className="flex items-center gap-2">
            <div className="relative flex-1">
              <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-content-muted" />
              <input
                type="text"
                placeholder="Rechercher un produit..."
                value={search}
                onChange={(e) => setSearch(e.target.value)}
                className="w-full pl-9 pr-4 py-2.5 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary placeholder:text-content-muted focus:outline-none focus:ring-2 focus:ring-brand-500"
              />
              {search && (
                <button onClick={() => setSearch('')} className="absolute right-3 top-1/2 -translate-y-1/2 text-content-muted hover:text-content-primary">
                  <X className="w-3.5 h-3.5" />
                </button>
              )}
            </div>

            {/* Filtres */}
            <button
              onClick={() => setShowFilters((v) => !v)}
              className={`relative flex items-center gap-1.5 px-3 py-2.5 rounded-xl border text-sm font-semibold transition-colors shrink-0 ${
                showFilters || activeFilterCount > 0
                  ? 'border-brand-500 bg-brand-500/10 text-brand-500'
                  : 'border-surface-border bg-surface-input text-content-secondary hover:border-surface-border'
              }`}
            >
              <SlidersHorizontal className="w-4 h-4" />
              <span className="hidden sm:inline">Filtres</span>
              {activeFilterCount > 0 && (
                <span className="w-4 h-4 bg-brand-600 text-white text-[10px] font-black rounded-full flex items-center justify-center">
                  {activeFilterCount}
                </span>
              )}
            </button>

            {/* Vue grid / list */}
            <div className="flex items-center gap-0.5 p-1 bg-surface-input border border-surface-border rounded-xl shrink-0">
              <button
                onClick={() => setViewMode('grid')}
                className={`p-1.5 rounded-lg transition-colors ${viewMode === 'grid' ? 'bg-surface-card text-content-primary shadow-sm' : 'text-content-muted hover:text-content-secondary'}`}
                title="Vue grille"
              >
                <LayoutGrid className="w-4 h-4" />
              </button>
              <button
                onClick={() => setViewMode('list')}
                className={`p-1.5 rounded-lg transition-colors ${viewMode === 'list' ? 'bg-surface-card text-content-primary shadow-sm' : 'text-content-muted hover:text-content-secondary'}`}
                title="Vue liste"
              >
                <List className="w-4 h-4" />
              </button>
            </div>
          </div>
        </div>

        {/* Panneau filtres avancés */}
        {showFilters && (
          <div className="max-w-4xl mx-auto px-4 pb-3 space-y-3 border-t border-surface-border pt-3">
            {/* Tri */}
            <div className="flex items-center gap-2 flex-wrap">
              <span className="text-xs font-semibold text-content-muted flex items-center gap-1 shrink-0">
                <ArrowUpDown className="w-3 h-3" /> Trier :
              </span>
              {([
                { key: 'default',    label: 'Par défaut' },
                { key: 'price_asc',  label: 'Prix ↑' },
                { key: 'price_desc', label: 'Prix ↓' },
                { key: 'name',       label: 'A → Z' },
              ] as { key: SortKey; label: string }[]).map(({ key, label }) => (
                <button
                  key={key}
                  onClick={() => setSortBy(key)}
                  className={`px-3 py-1 rounded-full border text-xs font-semibold whitespace-nowrap transition-colors ${
                    sortBy === key
                      ? 'bg-brand-600 border-brand-600 text-white'
                      : 'bg-surface-card border-surface-border text-content-secondary hover:border-brand-500/30'
                  }`}
                >
                  {label}
                </button>
              ))}
            </div>

            {/* Épuisés */}
            <button
              onClick={() => setShowOutOfStock((v) => !v)}
              className={`flex items-center gap-2 px-3 py-1.5 rounded-full border text-xs font-semibold transition-colors ${
                showOutOfStock
                  ? 'bg-brand-600 border-brand-600 text-white'
                  : 'bg-surface-card border-surface-border text-content-secondary hover:border-brand-500/30'
              }`}
            >
              {showOutOfStock ? <Eye className="w-3.5 h-3.5" /> : <EyeOff className="w-3.5 h-3.5" />}
              {showOutOfStock ? 'Épuisés visibles' : 'Masquer épuisés'}
            </button>
          </div>
        )}

        {/* Catégories */}
        {categories.length > 0 && (
          <div className="max-w-4xl mx-auto px-4 pb-3 flex items-center gap-2 overflow-x-auto scrollbar-hide">
            <button
              onClick={() => setActiveCategory(null)}
              className={`px-3 py-1.5 rounded-full border text-xs font-semibold whitespace-nowrap transition-colors shrink-0 ${
                !activeCategory ? 'bg-brand-600 border-brand-600 text-white' : 'bg-surface-card border-surface-border text-content-secondary hover:bg-surface-hover'
              }`}
            >
              Tout ({products.length})
            </button>
            {categories.map((cat) => {
              const count = products.filter((p) => p.category_id === cat.id).length;
              return (
                <button
                  key={cat.id}
                  onClick={() => setActiveCategory(cat.id === activeCategory ? null : cat.id)}
                  className={`px-3 py-1.5 rounded-full border text-xs font-semibold whitespace-nowrap transition-colors shrink-0 ${
                    activeCategory === cat.id ? 'bg-brand-600 border-brand-600 text-white' : 'bg-surface-card border-surface-border text-content-secondary hover:bg-surface-hover'
                  }`}
                >
                  {cat.name} ({count})
                </button>
              );
            })}
          </div>
        )}
      </header>

      {/* ---- Produits ---------------------------------------------------------- */}
      <main className="max-w-4xl mx-auto px-4 py-4">
        {closed && (
          <div role="status" className="mb-4 flex items-start gap-3 rounded-xl border border-surface-border bg-badge-warning px-4 py-3">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0 text-status-warning" />
            <p className="flex-1 text-sm text-content-primary">
              Cette boutique ne prend pas de commandes en ligne pour le moment.{info.phone ? ' Vous pouvez l’appeler.' : ''}
            </p>
          </div>
        )}
        {outsideHours && !closed && (
          <div role="status" className="mb-4 flex items-start gap-3 rounded-xl border border-surface-border bg-badge-warning px-4 py-3">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0 text-status-warning" />
            <p className="flex-1 text-sm text-content-primary">
              {refusesNow
                ? `Fermé pour le moment. Vous pourrez commander dès l’ouverture, ${opening.next}.`
                : `Fermé pour le moment. Vous pouvez commander : la boutique s’en occupe à l’ouverture, ${opening.next}.`}
            </p>
          </div>
        )}
        {productMissing && (
          <div role="status" className="mb-4 flex items-start gap-3 rounded-xl border border-surface-border bg-badge-warning px-4 py-3">
            <AlertCircle className="w-4 h-4 mt-0.5 shrink-0 text-status-warning" />
            <p className="flex-1 text-sm text-content-primary">
              Le produit de ce lien n&apos;est plus en vente. Voici les autres produits de la boutique.
            </p>
            <button onClick={() => setProductMissing(false)} aria-label="Fermer" className="p-1 -m-1 rounded-full hover:bg-surface-hover">
              <X className="w-4 h-4 text-content-muted" />
            </button>
          </div>
        )}

        {/* Présentation de la boutique — masquée pendant une recherche pour garder les résultats en vue */}
        {!search && !activeCategory && opening && <ShopOpeningHours opening={opening} className="mb-4" />}
        {!search && !activeCategory && (
          <BusinessDescription
            text={info.description}
            className="mb-4 rounded-2xl border border-surface-border bg-surface-card px-4 py-3"
          />
        )}

        {/* Compteur */}
        {(search || activeCategory || activeFilterCount > 0) && (
          <div className="flex items-center justify-between mb-3">
            <p className="text-xs text-content-muted">
              <span className="font-semibold text-content-primary">{filtered.length}</span> produit{filtered.length !== 1 ? 's' : ''} trouvé{filtered.length !== 1 ? 's' : ''}
              {bouTotalPages > 1 && <span> · page {safeBouPage}/{bouTotalPages}</span>}
            </p>
            {activeFilterCount > 0 && (
              <button
                onClick={() => { setActiveCategory(null); setSortBy('default'); setShowOutOfStock(false); setSearch(''); }}
                className="text-xs text-brand-500 hover:underline font-medium"
              >
                Réinitialiser les filtres
              </button>
            )}
          </div>
        )}

        {/* Pagination — haut */}
        {bouTotalPages > 1 && (
          <div className="flex items-center justify-between mb-4 pb-4 border-b border-surface-border">
            <p className="text-xs text-content-muted">
              {(safeBouPage - 1) * BOU_PAGE_SIZE + 1}–{Math.min(safeBouPage * BOU_PAGE_SIZE, filtered.length)} sur {filtered.length} produits
            </p>
            <div className="flex items-center gap-1">
              <button
                onClick={() => setBouPage(p => Math.max(1, p - 1))}
                disabled={safeBouPage <= 1}
                className="px-3 py-1.5 text-xs font-semibold rounded-xl border border-surface-border bg-surface-card text-content-secondary hover:border-brand-500/30 disabled:opacity-30 disabled:cursor-not-allowed transition-colors"
              >
                ← Préc.
              </button>
              {Array.from({ length: bouTotalPages }, (_, i) => i + 1)
                .filter(p => p === 1 || p === bouTotalPages || Math.abs(p - safeBouPage) <= 1)
                .reduce<(number | '...')[]>((acc, p, i, arr) => {
                  if (i > 0 && p - (arr[i - 1] as number) > 1) acc.push('...');
                  acc.push(p);
                  return acc;
                }, [])
                .map((p, i) =>
                  p === '...'
                    ? <span key={`ell-top-${i}`} className="px-1 text-xs text-content-muted">…</span>
                    : <button
                        key={`top-${p}`}
                        onClick={() => setBouPage(p as number)}
                        className={`w-8 h-8 text-xs font-semibold rounded-xl border transition-colors ${
                          safeBouPage === p
                            ? 'bg-brand-600 border-brand-600 text-white'
                            : 'border-surface-border bg-surface-card text-content-secondary hover:border-brand-500/30'
                        }`}
                      >
                        {p}
                      </button>
                )
              }
              <button
                onClick={() => setBouPage(p => Math.min(bouTotalPages, p + 1))}
                disabled={safeBouPage >= bouTotalPages}
                className="px-3 py-1.5 text-xs font-semibold rounded-xl border border-surface-border bg-surface-card text-content-secondary hover:border-brand-500/30 disabled:opacity-30 disabled:cursor-not-allowed transition-colors"
              >
                Suiv. →
              </button>
            </div>
          </div>
        )}

        {filtered.length === 0 ? (
          <div className="flex flex-col items-center justify-center py-24 text-content-muted gap-4">
            <Package className="w-14 h-14 opacity-20" />
            <div className="text-center">
              <p className="text-sm font-semibold text-content-secondary">Aucun produit trouvé</p>
              {(search || activeCategory) && (
                <button
                  onClick={() => { setSearch(''); setActiveCategory(null); }}
                  className="text-xs text-brand-500 hover:underline mt-2 block"
                >
                  Effacer les filtres
                </button>
              )}
            </div>
          </div>
        ) : viewMode === 'grid' ? (
          <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-4 gap-3">
            {pagedProducts.map((product) => (
              <ProductCard
                key={product.id}
                product={product}
                currency={info.currency}
                cartQty={getCartQty(product.id)}
                cart={cart}
                onAdd={(p, v) => addToCart(p, v)}
                onOpen={setDetailProduct}
                onRemove={removeFromCart}
              />
            ))}
          </div>
        ) : (
          <div className="space-y-2">
            {pagedProducts.map((product) => (
              <ProductListItem
                key={product.id}
                product={product}
                currency={info.currency}
                cartQty={getCartQty(product.id)}
                cart={cart}
                onAdd={(p, v) => addToCart(p, v)}
                onOpen={setDetailProduct}
                onRemove={removeFromCart}
              />
            ))}
          </div>
        )}

        {/* Pagination */}
        {bouTotalPages > 1 && (
          <div className="flex items-center justify-between mt-6 pt-4 border-t border-surface-border">
            <p className="text-xs text-content-muted">
              {(safeBouPage - 1) * BOU_PAGE_SIZE + 1}–{Math.min(safeBouPage * BOU_PAGE_SIZE, filtered.length)} sur {filtered.length} produits
            </p>
            <div className="flex items-center gap-1">
              <button
                onClick={() => { setBouPage(p => Math.max(1, p - 1)); window.scrollTo({ top: 0, behavior: 'smooth' }); }}
                disabled={safeBouPage <= 1}
                className="px-3 py-1.5 text-xs font-semibold rounded-xl border border-surface-border bg-surface-card text-content-secondary hover:border-brand-500/30 disabled:opacity-30 disabled:cursor-not-allowed transition-colors"
              >
                ← Préc.
              </button>
              {Array.from({ length: bouTotalPages }, (_, i) => i + 1)
                .filter(p => p === 1 || p === bouTotalPages || Math.abs(p - safeBouPage) <= 1)
                .reduce<(number | '...')[]>((acc, p, i, arr) => {
                  if (i > 0 && p - (arr[i - 1] as number) > 1) acc.push('...');
                  acc.push(p);
                  return acc;
                }, [])
                .map((p, i) =>
                  p === '...'
                    ? <span key={`ell-${i}`} className="px-1 text-xs text-content-muted">…</span>
                    : <button
                        key={p}
                        onClick={() => { setBouPage(p as number); window.scrollTo({ top: 0, behavior: 'smooth' }); }}
                        className={`w-8 h-8 text-xs font-semibold rounded-xl border transition-colors ${
                          safeBouPage === p
                            ? 'bg-brand-600 border-brand-600 text-white'
                            : 'border-surface-border bg-surface-card text-content-secondary hover:border-brand-500/30'
                        }`}
                      >
                        {p}
                      </button>
                )
              }
              <button
                onClick={() => { setBouPage(p => Math.min(bouTotalPages, p + 1)); window.scrollTo({ top: 0, behavior: 'smooth' }); }}
                disabled={safeBouPage >= bouTotalPages}
                className="px-3 py-1.5 text-xs font-semibold rounded-xl border border-surface-border bg-surface-card text-content-secondary hover:border-brand-500/30 disabled:opacity-30 disabled:cursor-not-allowed transition-colors"
              >
                Suiv. →
              </button>
            </div>
          </div>
        )}
      </main>

      {/* ---- Fiche produit --------------------------------------------------------- */}
      {detailProduct && (
        <ProductSheet
          key={detailProduct.id}
          product={detailProduct}
          currency={info.currency}
          cart={cart}
          closed={closed}
          fromLink={detailProduct.id.toLowerCase() === productId?.toLowerCase()}
          onAdd={(variant, quantity) => { addToCart(detailProduct, variant, quantity); closeDetail(); }}
          onClose={closeDetail}
        />
      )}

      {/* ---- Bouton panier flottant -------------------------------------------- */}
      {cartCount > 0 && !showCart && !showCheckout && (
        <div className="fixed bottom-6 inset-x-0 z-30 flex justify-center px-4">
          <button
            onClick={() => setShowCart(true)}
            className="flex items-center gap-3 bg-brand-600 hover:bg-brand-700 text-white px-6 py-4 rounded-2xl shadow-xl shadow-brand-600/30 font-semibold transition-all max-w-sm w-full"
          >
            <div className="flex items-center gap-2 flex-1">
              <ShoppingCart className="w-5 h-5" />
              <span>{cartCount} article{cartCount > 1 ? 's' : ''}</span>
            </div>
            <span className="font-bold">{formatCurrency(cartTotal, info.currency)}</span>
          </button>
        </div>
      )}

      {/* ---- Tiroir panier ----------------------------------------------------- */}
      {showCart && (
        <div className="fixed inset-0 z-40 flex flex-col justify-end sm:items-center sm:justify-center bg-black/50" onClick={() => setShowCart(false)}>
          <div
            className="bg-surface-card border border-surface-border w-full sm:max-w-md sm:rounded-2xl rounded-t-3xl shadow-2xl max-h-[85vh] flex flex-col overflow-hidden"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="flex items-center justify-between p-5 border-b border-surface-border">
              <div className="flex items-center gap-2">
                <ShoppingCart className="w-5 h-5 text-brand-600" />
                <h2 className="font-bold text-content-primary text-lg">Mon panier</h2>
                {cartCount > 0 && (
                  <span className="text-xs font-bold text-brand-500 bg-brand-500/10 px-2 py-0.5 rounded-full">{cartCount} article{cartCount > 1 ? 's' : ''}</span>
                )}
              </div>
              <button onClick={() => setShowCart(false)} className="p-2 rounded-full hover:bg-surface-hover">
                <X className="w-5 h-5 text-content-muted" />
              </button>
            </div>

            <div className="flex-1 overflow-y-auto p-4 space-y-2">
              {cart.length === 0 ? (
                <div className="flex flex-col items-center justify-center py-12 text-content-muted gap-3">
                  <ShoppingCart className="w-10 h-10 opacity-30" />
                  <p className="text-sm">Votre panier est vide</p>
                </div>
              ) : (
                cart.map((item) => {
                  const product = products.find((p) => p.id === item.product_id);
                  const variant = product?.variants?.find((v) => v.id === item.variant_id);
                  const atMax   = !!product && availableFor(product, variant, cart) === 0;
                  return (
                  <div key={item.key} className="flex items-center gap-3 bg-surface-input rounded-xl p-3">
                    <div className="flex-1 min-w-0">
                      <p className="font-semibold text-content-primary text-sm leading-snug break-words">{item.name}</p>
                      <p className="text-xs text-content-muted mt-0.5">{formatCurrency(item.price, info.currency)}</p>
                      {atMax && <p role="status" className="text-xs text-content-secondary mt-0.5">Stock atteint</p>}
                    </div>
                    <div className="flex items-center gap-2 shrink-0">
                      <button
                        onClick={() => { if (product) removeFromCart(product, variant); }}
                        className="w-7 h-7 rounded-full bg-surface-card border border-surface-border flex items-center justify-center hover:bg-surface-hover"
                      >
                        <Minus className="w-3 h-3 text-content-primary" />
                      </button>
                      <span className="text-sm font-bold text-content-primary w-5 text-center">{item.quantity}</span>
                      <button
                        onClick={() => { if (product) addToCart(product, variant); }}
                        disabled={atMax}
                        aria-label="Ajouter un article"
                        className="w-7 h-7 rounded-full bg-brand-600 flex items-center justify-center hover:bg-brand-700 disabled:opacity-40 disabled:cursor-not-allowed"
                      >
                        <Plus className="w-3 h-3 text-white" />
                      </button>
                    </div>
                    <span className="text-sm font-bold text-content-primary min-w-[64px] text-right">
                      {formatCurrency(item.price * item.quantity, info.currency)}
                    </span>
                  </div>
                  );
                })
              )}
            </div>

            {cart.length > 0 && (
              <div className="p-4 border-t border-surface-border space-y-3">
                <div className="flex items-center justify-between">
                  <span className="text-sm text-content-muted">Total</span>
                  <span className="font-bold text-xl text-content-primary">{formatCurrency(cartTotal, info.currency)}</span>
                </div>
                <button
                  onClick={() => { setShowCart(false); setShowCheckout(true); }}
                  disabled={closed || refusesNow}
                  className="w-full bg-brand-600 hover:bg-brand-700 text-white font-bold py-4 rounded-xl transition-colors disabled:opacity-50 disabled:cursor-not-allowed"
                >
                  {closed ? 'Commandes en ligne fermées' : refusesNow ? `Fermé · ouvre ${opening.next}` : 'Commander'}
                </button>
                <button onClick={clearCart} className="w-full text-sm text-content-muted hover:text-status-error transition-colors py-1">
                  Vider le panier
                </button>
              </div>
            )}
          </div>
        </div>
      )}

      {/* ---- Modal Checkout ---------------------------------------------------- */}
      {showCheckout && (
        <div className="fixed inset-0 z-50 flex items-end sm:items-center justify-center bg-black/60 sm:p-4">
          <div className="bg-surface-card border border-surface-border w-full sm:max-w-md sm:rounded-2xl rounded-t-3xl shadow-2xl max-h-[95vh] flex flex-col overflow-hidden">
            <div className="flex items-center gap-3 p-5 border-b border-surface-border">
              <button onClick={() => { setShowCheckout(false); setShowCart(true); }} className="p-2 rounded-full hover:bg-surface-hover">
                <ChevronLeft className="w-5 h-5 text-content-muted" />
              </button>
              <h2 className="font-bold text-content-primary text-lg">Finaliser la commande</h2>
            </div>

            <form onSubmit={handlePlaceOrder} className="flex-1 overflow-y-auto p-5 space-y-5">

              <section className="space-y-3">
                <h3 className="font-semibold text-content-muted text-xs uppercase tracking-wider">Vos informations</h3>
                <div>
                  <label className="block text-xs font-medium text-content-muted mb-1.5">Nom complet *</label>
                  <input required type="text" value={customerName} onChange={(e) => setCustomerName(e.target.value)} placeholder="Ex : Amadou Diallo"
                    className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary focus:outline-none focus:ring-2 focus:ring-brand-500" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-content-muted mb-1.5 flex items-center gap-1">
                    <Phone className="w-3 h-3" /> Numéro WhatsApp *
                  </label>
                  <input required type="tel" value={customerPhone} onChange={(e) => setCustomerPhone(e.target.value)} placeholder="Ex : +221 77 000 00 00"
                    className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary focus:outline-none focus:ring-2 focus:ring-brand-500" />
                </div>
              </section>

              <section className="space-y-3">
                <h3 className="font-semibold text-content-muted text-xs uppercase tracking-wider">Récupération</h3>
                {!canDeliver && (
                  <div className="flex items-start gap-3 p-4 rounded-xl border-2 border-brand-500 bg-brand-500/10">
                    <Store className="w-6 h-6 text-brand-500 shrink-0" />
                    <div>
                      <p className="text-sm font-semibold text-content-primary">Retrait en boutique</p>
                      <p className="text-xs text-content-secondary">Cette boutique ne propose pas la livraison pour le moment.</p>
                    </div>
                  </div>
                )}
                {canDeliver && (
                <div className="grid grid-cols-2 gap-2">
                  {[
                    { value: 'pickup',   icon: Store, label: 'En boutique' },
                    { value: 'delivery', icon: Truck, label: 'Livraison' },
                  ].map(({ value, icon: Icon, label }) => (
                    <button
                      key={value}
                      type="button"
                      onClick={() => {
                        setDeliveryType(value as DeliveryType);
                        // Espèces cachées avec son propre livreur : jamais gardées sélectionnées
                        if (value === 'delivery' && ownLivreur && paymentMethod === 'cash') setPaymentMethod('mobile_money');
                      }}
                      className={`flex flex-col items-center gap-2 p-4 rounded-xl border-2 transition-colors ${
                        deliveryType === value ? 'border-brand-500 bg-brand-500/10' : 'border-surface-border hover:border-brand-500/30'
                      }`}
                    >
                      <Icon className={`w-6 h-6 ${deliveryType === value ? 'text-brand-500' : 'text-content-muted'}`} />
                      <span className={`text-xs font-semibold ${deliveryType === value ? 'text-brand-500' : 'text-content-secondary'}`}>{label}</span>
                    </button>
                  ))}
                </div>
                )}
                {deliveryType === 'delivery' && (
                  <div>
                    <label className="block text-xs font-medium text-content-muted mb-1.5 flex items-center gap-1">
                      <MapPin className="w-3 h-3" /> Adresse de livraison *
                    </label>
                    <input required type="text" value={deliveryAddress} onChange={(e) => setDeliveryAddress(e.target.value)} placeholder="Ex : Rue 10, Dakar"
                      className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary focus:outline-none focus:ring-2 focus:ring-brand-500" />
                  </div>
                )}
                {deliveryType === 'delivery' && (
                  <div className="rounded-xl border border-surface-border p-3 space-y-2">
                    <label className="flex items-start gap-3 min-h-[44px] cursor-pointer">
                      <input
                        type="checkbox"
                        checked={ownLivreur}
                        onChange={(e) => {
                          setOwnLivreur(e.target.checked);
                          // Payé d'avance : le livreur du client n'encaisse pas pour la boutique
                          if (e.target.checked && paymentMethod === 'cash') setPaymentMethod('mobile_money');
                        }}
                        className="mt-1 w-4 h-4 accent-brand-600"
                      />
                      <span>
                        <span className="block text-sm font-medium text-content-primary">J&apos;ai mon propre livreur</span>
                        <span className="block text-xs text-content-muted">
                          Vous réglez la livraison directement avec lui.
                        </span>
                      </span>
                    </label>
                    {ownLivreur && (
                      <div className="grid grid-cols-2 gap-2" role="radiogroup" aria-label="Votre livreur">
                        {[
                          { value: false, label: 'Il a un code' },
                          { value: true,  label: 'Pas encore l’appli' },
                        ].map(({ value, label }) => (
                          <button
                            key={label}
                            type="button"
                            role="radio"
                            aria-checked={livreurWithoutApp === value}
                            onClick={() => setLivreurWithoutApp(value)}
                            className={`min-h-[44px] rounded-xl border-2 text-xs font-semibold transition-colors ${
                              livreurWithoutApp === value
                                ? 'border-brand-500 bg-brand-500/10 text-brand-500'
                                : 'border-surface-border text-content-secondary hover:border-brand-500/30'
                            }`}
                          >
                            {label}
                          </button>
                        ))}
                      </div>
                    )}
                    {ownLivreur && livreurWithoutApp && (
                      <div className="space-y-2">
                        <div>
                          <label htmlFor="livreur-name" className="block text-xs font-medium text-content-muted mb-1.5">
                            Nom de votre livreur *
                          </label>
                          <input
                            id="livreur-name"
                            required
                            type="text"
                            value={livreurName}
                            onChange={(e) => setLivreurName(e.target.value)}
                            placeholder="Ex : Moussa"
                            className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary focus:outline-none focus:ring-2 focus:ring-brand-500"
                          />
                        </div>
                        <div>
                          <label htmlFor="livreur-phone" className="block text-xs font-medium text-content-muted mb-1.5">
                            Son numéro *
                          </label>
                          <input
                            id="livreur-phone"
                            required
                            type="tel"
                            inputMode="tel"
                            value={livreurPhone}
                            onChange={(e) => setLivreurPhone(e.target.value)}
                            placeholder="Ex : 77 000 00 00"
                            className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary focus:outline-none focus:ring-2 focus:ring-brand-500"
                          />
                          <p className={`text-xs mt-1 ${livreurPhone && !livreurPhoneOk ? 'text-status-error' : 'text-content-muted'}`}>
                            {livreurPhone && !livreurPhoneOk
                              ? 'Numéro incomplet : 9 chiffres minimum, ex. 77 000 00 00.'
                              : 'Après la commande, un bouton vous permet de l’inviter sur WhatsApp : il installe l’appli et se connecte avec ce numéro.'}
                          </p>
                        </div>
                      </div>
                    )}
                    {ownLivreur && !livreurWithoutApp && (
                      <div>
                        <label htmlFor="livreur-code" className="block text-xs font-medium text-content-muted mb-1.5">
                          Code livreur ELM *
                        </label>
                        <input
                          id="livreur-code"
                          required
                          type="text"
                          autoComplete="off"
                          value={livreurCode}
                          onChange={(e) => setLivreurCode(e.target.value.toUpperCase())}
                          placeholder="Ex : LV-7K3Q9P"
                          className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary font-mono focus:outline-none focus:ring-2 focus:ring-brand-500"
                        />
                        <p className={`text-xs mt-1 ${livreurCode && !livreurCodeOk ? 'text-status-error' : 'text-content-muted'}`}>
                          {livreurCode && !livreurCodeOk
                            ? 'Code incomplet : « LV- » suivi de 6 lettres ou chiffres, ex. LV-7K3Q9P.'
                            : 'Demandez-le à votre livreur. La boutique lui confie la commande une fois payée.'}
                        </p>
                      </div>
                    )}
                  </div>
                )}
                {byDistance && !withOwnLivreur && (
                  <div className="rounded-xl border border-surface-border p-3 space-y-2">
                    <p className="text-sm font-medium text-content-primary">Frais selon la distance</p>
                    <p className="text-xs text-content-muted">
                      Jusqu&apos;à {info.delivery_zones!.map((z) => `${String(z.km).replace('.', ',')} km : ${z.fee > 0 ? formatCurrency(z.fee, info.currency) : 'gratuit'}`).join(' · ')}
                    </p>
                    {location ? (
                      <div className="flex items-center justify-between gap-3 text-sm">
                        <span className="text-content-secondary">
                          Livraison {distanceLabel(distance ?? 0)} de la boutique{inZone ? '' : ', au-delà de ces distances'}
                        </span>
                        <button type="button" onClick={() => setLocation(null)}
                          className="min-h-[44px] px-2 shrink-0 text-xs font-medium text-content-brand hover:underline">
                          Retirer
                        </button>
                      </div>
                    ) : (
                      <>
                        <button type="button" onClick={locate} disabled={locating}
                          className="w-full min-h-[44px] flex items-center justify-center gap-2 rounded-xl border border-surface-border text-sm font-medium text-content-primary hover:bg-surface-hover disabled:opacity-60">
                          {locating ? <Loader2 className="w-4 h-4 animate-spin" /> : <MapPin className="w-4 h-4" />}
                          Je suis à l&apos;adresse de livraison
                        </button>
                        <p className="text-xs text-content-muted">
                          Utilise votre position actuelle. Vous êtes ailleurs ? Laissez vide, ou commandez dans
                          l&apos;application ELM Boutique pour choisir le point sur la carte.
                        </p>
                      </>
                    )}
                    {locationError && <p className="text-xs text-status-error" role="alert">{locationError}</p>}
                  </div>
                )}
              </section>

              <section className="space-y-3">
                <h3 className="font-semibold text-content-muted text-xs uppercase tracking-wider">Paiement</h3>
                <div className="space-y-2">
                  {[
                    { value: 'cash' as PaymentMethod,           icon: <Banknote className="w-5 h-5" />,    label: deliveryType === 'delivery' ? 'À la livraison' : 'Sur place',       desc: deliveryType === 'delivery' ? 'Payez en espèces à la réception' : 'Payez en espèces en boutique' },
                    { value: 'mobile_money' as PaymentMethod,   icon: <CreditCard className="w-5 h-5" />,  label: 'Mobile Money',                                                      desc: 'Wave, Orange Money...' },
                    { value: 'lien_paiement' as PaymentMethod,  icon: <MessageCircle className="w-5 h-5" />, label: 'Lien de paiement sécurisé',                                      desc: 'Lien envoyé sur WhatsApp' },
                  ].filter(({ value }) => !(withOwnLivreur && value === 'cash')).map(({ value, icon, label, desc }) => (
                    <button key={value} type="button" onClick={() => setPaymentMethod(value)}
                      className={`w-full flex items-center gap-3 p-4 rounded-xl border-2 text-left transition-colors ${
                        paymentMethod === value ? 'border-brand-500 bg-brand-500/10' : 'border-surface-border hover:border-brand-500/30'
                      }`}
                    >
                      <div className={`shrink-0 ${paymentMethod === value ? 'text-brand-500' : 'text-content-muted'}`}>{icon}</div>
                      <div className="flex-1">
                        <p className={`text-sm font-semibold ${paymentMethod === value ? 'text-content-primary' : 'text-content-primary'}`}>{label}</p>
                        <p className="text-xs text-content-muted mt-0.5">{desc}</p>
                      </div>
                      {paymentMethod === value && <Check className="w-4 h-4 text-brand-500 shrink-0" />}
                    </button>
                  ))}
                </div>
              </section>

              <section>
                <label className="block text-xs font-medium text-content-muted mb-1.5">Notes (optionnel)</label>
                <textarea rows={2} value={notes} onChange={(e) => setNotes(e.target.value)} placeholder="Instructions spéciales, allergies..."
                  className="w-full px-4 py-3 bg-surface-input border border-surface-border rounded-xl text-sm text-content-primary resize-none focus:outline-none focus:ring-2 focus:ring-brand-500" />
              </section>

              <section className="bg-surface-input rounded-xl p-4 space-y-2">
                <h3 className="font-semibold text-content-secondary text-sm">Récapitulatif</h3>
                {cart.map((item) => (
                  <div key={item.key} className="flex items-center justify-between text-sm">
                    <span className="text-content-muted min-w-0 break-words flex-1 mr-2">{item.name} × {item.quantity}</span>
                    <span className="font-medium text-content-primary shrink-0">{formatCurrency(item.price * item.quantity, info.currency)}</span>
                  </div>
                ))}
                {deliveryType === 'delivery' && (
                  <div className="text-sm">
                    <div className="flex items-center justify-between">
                      <span className="text-content-muted">Livraison</span>
                      <span className="font-medium text-content-primary">
                        {withOwnLivreur ? 'Avec votre livreur' : deliveryFee == null ? 'À voir avec la boutique' : deliveryFee === 0 ? 'Gratuite' : formatCurrency(deliveryFee, info.currency)}
                      </span>
                    </div>
                    {!withOwnLivreur && info.delivery_free_from != null && deliveryFee !== 0 && (!byDistance || inZone) && (
                      <p className="text-xs text-content-muted mt-0.5">
                        Plus que {formatCurrency(Number(info.delivery_free_from) - cartTotal, info.currency)} d&apos;achats pour la livraison gratuite.
                      </p>
                    )}
                  </div>
                )}
                <div className="border-t border-surface-border pt-2 flex items-center justify-between">
                  <span className="font-bold text-content-primary">Total</span>
                  <span className="font-bold text-brand-500 text-lg">{formatCurrency(orderTotal, info.currency)}</span>
                </div>
              </section>

              {submitError && (
                <div role="alert" className="flex items-start gap-2 p-3 bg-badge-error border border-status-error/30 rounded-xl text-sm text-status-error">
                  <AlertCircle className="w-4 h-4 mt-0.5 shrink-0" /><span className="whitespace-pre-line min-w-0">{submitError}</span>
                </div>
              )}

              <button
                type="submit"
                disabled={submitting || cart.length === 0}
                className="w-full bg-brand-600 hover:bg-brand-700 disabled:opacity-60 text-white font-bold py-4 rounded-xl transition-colors flex items-center justify-center gap-2"
              >
                {submitting
                  ? <><Loader2 className="w-5 h-5 animate-spin" /> Envoi en cours…</>
                  : `Confirmer · ${formatCurrency(orderTotal, info.currency)}`
                }
              </button>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}
