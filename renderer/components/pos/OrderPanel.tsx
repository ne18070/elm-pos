'use client';

import { useState, useEffect, useRef } from 'react';
import { Minus, Plus, Trash2, ShoppingCart, Tag, X, Clock, AlertTriangle, Gift, Store, User, Search, Utensils, Package, Truck, SplitSquareHorizontal } from 'lucide-react';
import { useCartStore } from '@/store/cart';
import { useNotificationStore } from '@/store/notifications';
import { formatCurrency } from '@/lib/utils';
import { getProducts } from '@services/supabase/products';
import { getClients, type Client } from '@services/supabase/clients';
import { CouponPicker } from './CouponPicker';
import { HoldModal } from './HoldModal';
import { WholesaleSelector } from './WholesaleSelector';
import type { WholesaleContext } from './WholesaleSelector';
import type { ResellerOffer } from '@services/supabase/resellers';
import type { CartItem, Coupon } from '@pos-types';
import type { OrderChannel } from '@/store/cart';

export interface SelectedClient {
  id: string;
  name: string;
  phone?: string | null;
}

/** Champ quantité éditable manuellement (en plus des boutons -/+). */
function QuantityInput({
  quantity,
  onCommit,
  error,
}: {
  quantity: number;
  onCommit: (qty: number) => boolean;
  error?: boolean;
}) {
  const [value, setValue] = useState(String(quantity));

  useEffect(() => {
    setValue(String(quantity));
  }, [quantity]);

  function commit() {
    const parsed = parseInt(value, 10);
    if (!Number.isFinite(parsed) || String(parsed) !== value.trim() || parsed === quantity) {
      setValue(String(quantity));
      return;
    }
    if (!onCommit(parsed)) setValue(String(quantity));
  }

  return (
    <input
      type="text"
      inputMode="numeric"
      pattern="[0-9]*"
      value={value}
      onChange={(e) => {
        const v = e.target.value;
        if (v === '' || /^[0-9]{1,4}$/.test(v)) setValue(v);
      }}
      onFocus={(e) => e.target.select()}
      onBlur={commit}
      onKeyDown={(e) => { if (e.key === 'Enter') e.currentTarget.blur(); }}
      className={`font-semibold w-9 text-center bg-transparent border-none focus:outline-none focus:ring-1 focus:ring-brand-500 rounded ${error ? 'text-status-error' : 'text-content-primary'}`}
    />
  );
}

interface OrderPanelProps {
  taxRate: number;
  taxInclusive: boolean;
  currency: string;
  businessId: string;
  onCheckout: () => void;
  onShowHeld: () => void;
  onSplit?: () => void;
  isRestaurant?: boolean;
}

export function OrderPanel({
  taxRate, taxInclusive, currency, businessId, onCheckout, onShowHeld, onSplit,
  isRestaurant
}: OrderPanelProps) {
  const {
    items, coupons, addCoupon, removeCoupon, addFreeItem, removeFreeItem, reconcileCoupons,
    updateQuantity, removeItem, resetPriceOverrides,
    subtotal, discountAmount, taxAmount, total, itemCount,
    holdCurrentOrder, heldOrders,
    selectedClient, setSelectedClient,
    selectedTable: tableId, setSelectedTable: onTableClear,
    wholesaleCtx, setWholesaleCtx: onWholesaleChange,
    orderChannel, setOrderChannel,
    deliveryAddress, setDeliveryAddress,
  } = useCartStore();
  
  const [tables, setTables] = useState<import('@pos-types').RestaurantTable[]>([]);
  const { warning, error: notifError } = useNotificationStore();
  
  useEffect(() => {
    if (tableId) {
      // Small optimization: if we have a tableId, fetch its info to show the name
      import('@services/supabase/restaurant')
        .then(m => m.getTables(businessId))
        .then(setTables)
        .catch(e => {
          console.error('Failed to load tables:', e);
          notifError('Impossible de charger les informations des tables');
        });
    }
  }, [tableId, businessId, notifError]);

  const selectedTable = tables.find(t => t.id === (typeof tableId === 'string' ? tableId : (tableId as any)?.id));
  const [showWholesale, setShowWholesale] = useState(false);

  // -- Sélecteur client ---------------------------------------------------------
  const [clientSearch, setClientSearch]   = useState('');
  const [clientList, setClientList]       = useState<Client[]>([]);
  const [showClientDrop, setShowClientDrop] = useState(false);
  const clientRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    function onOutside(e: MouseEvent) {
      if (clientRef.current && !clientRef.current.contains(e.target as Node)) {
        setShowClientDrop(false);
        setClientSearch('');
      }
    }
    document.addEventListener('mousedown', onOutside);
    return () => document.removeEventListener('mousedown', onOutside);
  }, []);

  async function openClientPicker() {
    if (!showClientDrop) {
      try {
        const list = await getClients(businessId);
        setClientList(list);
      } catch (e) {
        console.error('Failed to load clients:', e);
        notifError('Impossible de charger la liste des clients');
      }
    }
    setShowClientDrop((v) => !v);
    setClientSearch('');
  }

  const filteredClients = clientSearch.trim()
    ? clientList.filter((c) =>
        c.name.toLowerCase().includes(clientSearch.toLowerCase()) ||
        (c.phone ?? '').includes(clientSearch)
      )
    : clientList;

  async function handleCouponAdd(c: Coupon) {
    // Coupon « article offert » : on ne l'applique QUE si l'article peut
    // effectivement sortir du stock. Sinon le coupon n'est pas ajouté.
    if (c.type === 'free_item' && c.free_item_product_id) {
      try {
        const products = await getProducts(businessId);
        const freeProduct = products.find((p) => p.id === c.free_item_product_id);
        if (!freeProduct) {
          notifError('Le produit offert par ce coupon est introuvable.');
          return;
        }
        const qty = c.free_item_quantity ?? 1;
        // Unité offerte : soit l'unité de vente, soit une sous-unité (fraction
        // du carton). `free_item_stock_consumption` = part de stock par unité offerte.
        const consumption = c.free_item_stock_consumption && c.free_item_stock_consumption > 0
          ? c.free_item_stock_consumption
          : 1;
        const unit = c.free_item_unit_label?.trim() || freeProduct.unit || 'pièce';
        const puValue = freeProduct.price * consumption;
        // Prix unitaire réel + unité (pièce / carton / …) : non compté dans le
        // total mais affiché sur le panier et la facture.
        const note = `Offert · P.U. ${formatCurrency(puValue, currency)} / ${unit}`;
        const result = addFreeItem(freeProduct, qty, note, consumption);
        if (!result.ok) {
          warning(result.reason ?? "Stock insuffisant pour l'article offert — coupon non appliqué");
          return;
        }
      } catch (e) {
        console.error('Failed to add free item for coupon:', e);
        notifError("Erreur lors de l'ajout de l'article offert");
        return;
      }
    }
    addCoupon(c);
  }

  function handleCouponRemove(couponId: string) {
    const c = coupons.find((x) => x.id === couponId);
    if (c?.type === 'free_item' && c.free_item_product_id) {
      removeFreeItem(c.free_item_product_id);
    }
    removeCoupon(couponId);
  }

  // Le panier a changé → retirer les coupons devenus inéligibles (seuil de
  // montant/quantité repassé sous le minimum) et leurs articles offerts.
  useEffect(() => {
    const dropped = reconcileCoupons();
    if (dropped.length > 0) {
      warning(
        dropped.length === 1
          ? `Coupon « ${dropped[0].code} » retiré : conditions du panier non remplies`
          : `${dropped.length} coupons retirés : conditions du panier non remplies`,
      );
    }
  }, [items, reconcileCoupons, warning]);

  const [showHoldModal, setShowHoldModal] = useState(false);
  const fmt = (n: number) => formatCurrency(n, currency);

  function handleQtyIncrease(item: CartItem) {
    const result = updateQuantity(item.product_id, item.variant_id, item.quantity + 1);
    if (!result.ok) warning(result.reason ?? 'Stock insuffisant');
  }

  function handleQtyDecrease(item: CartItem) {
    updateQuantity(item.product_id, item.variant_id, item.quantity - 1);
  }

  /** Saisie manuelle de la quantité. Retourne false si refusée (stock insuffisant). */
  function handleQtyChange(item: CartItem, qty: number): boolean {
    const result = updateQuantity(item.product_id, item.variant_id, qty);
    if (!result.ok) warning(result.reason ?? 'Stock insuffisant');
    return result.ok;
  }

  /** Calcule la consommation totale en stock de base pour un item à une quantité donnée */
  function totalConsumption(item: CartItem, qty: number): number {
    return qty * (item.stock_consumption ?? 1);
  }

  /** True si ajouter 1 de plus dépasserait le stock disponible */
  function atStockLimit(item: CartItem): boolean {
    if (!item.product?.track_stock) return false;
    return totalConsumption(item, item.quantity + 1) > (item.product.stock ?? 0);
  }

  /** True si la consommation actuelle dépasse le stock (cas où le stock a baissé en temps réel) */
  function overStock(item: CartItem): boolean {
    if (!item.product?.track_stock) return false;
    return totalConsumption(item, item.quantity) > (item.product.stock ?? 0);
  }

  // -- Panier vide --------------------------------------------------------------

  if (items.length === 0) {
    return (
      <div className="flex flex-col h-full">
        <div className="px-4 py-3 border-b border-surface-border flex items-center justify-between">
          <h2 className="font-semibold text-content-primary text-sm">Nouvelle vente</h2>
          {heldOrders.length > 0 && (
            <button
              onClick={onShowHeld}
              className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg
                         bg-badge-brand border border-brand-700 text-content-brand
                         hover:bg-badge-brand transition-colors text-xs font-medium"
            >
              <Clock className="w-3.5 h-3.5" />
              En attente
              <span className="bg-brand-600 text-content-primary text-xs font-bold w-4 h-4 rounded-full flex items-center justify-center">
                {heldOrders.length}
              </span>
            </button>
          )}
        </div>
        <div className="flex flex-col items-center justify-center flex-1 text-content-primary gap-3 px-4">
          <ShoppingCart className="w-12 h-12 opacity-30" />
          <p className="text-sm text-center">Sélectionnez des produits pour démarrer une vente</p>
        </div>
      </div>
    );
  }

  // -- Panier avec articles -----------------------------------------------------

  const hasOverStock = items.some(overStock);

  return (
    <>
      <div className="flex flex-col h-full">
        {/* En-tête */}
        <div className="px-4 py-3 border-b border-surface-border flex items-center justify-between gap-2">
          <h2 className="font-semibold text-content-primary shrink-0">
            Commande{' '}
            <span className="text-content-brand">({itemCount()} article{itemCount() > 1 ? 's' : ''})</span>
          </h2>
          <div className="flex items-center gap-2 ml-auto">
            {/* Bouton mode grossiste */}
            <button
              onClick={() => setShowWholesale(true)}
              className={`flex items-center gap-1.5 px-2.5 py-1.5 rounded-lg border transition-colors text-xs font-medium shrink-0
                ${wholesaleCtx
                  ? 'border-status-warning bg-badge-warning text-status-warning'
                  : 'border-surface-border text-content-secondary hover:border-status-warning hover:text-status-warning'}`}
            >
              <Store className="w-3.5 h-3.5" />
              {wholesaleCtx ? wholesaleCtx.reseller.name : 'Gros'}
            </button>

            {heldOrders.length > 0 && (
              <button
                onClick={onShowHeld}
                className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg
                           bg-badge-brand border border-brand-700 text-content-brand
                           hover:bg-badge-brand transition-colors text-xs font-medium shrink-0"
              >
                <Clock className="w-3.5 h-3.5" />
                <span className="bg-brand-600 text-content-primary text-xs font-bold w-4 h-4 rounded-full flex items-center justify-center">
                  {heldOrders.length}
                </span>
              </button>
            )}
            <button
              onClick={() => setShowHoldModal(true)}
              className="flex items-center gap-1.5 px-2.5 py-1.5 rounded-lg border border-surface-border
                         text-content-secondary hover:border-content-muted hover:text-content-primary transition-colors text-xs font-medium shrink-0"
            >
              <Clock className="w-3.5 h-3.5" />
              Attente
            </button>
          </div>
        </div>

        {/* Alerte globale surstock (stock changé en temps réel) */}
        {hasOverStock && (
          <div className="mx-4 mt-3 flex items-start gap-2 p-3 bg-badge-error border border-status-error
                          rounded-xl text-xs text-status-error">
            <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5 text-status-error" />
            <span>
              Le stock de certains articles a changé. Veuillez ajuster les quantités avant d'encaisser.
            </span>
          </div>
        )}

        {/* Liste des articles */}
        <div className="flex-1 overflow-y-auto px-4 py-3 space-y-3">
          {items.map((item) => {
            const limited = atStockLimit(item);
            const over    = overStock(item);
            const stock   = item.product?.stock ?? 0;
            // Total consommé pour ce produit dans tout le panier (toutes lignes confondues)
            const totalConsumedForProduct = items
              .filter((i) => i.product_id === item.product_id)
              .reduce((s, i) => s + i.quantity * (i.stock_consumption ?? 1), 0);
            const remaining = stock - totalConsumedForProduct;

            return (
              <div
                key={`${item.product_id}::${item.variant_id ?? ''}`}
                className={`rounded-xl p-3 border transition-colors animate-cart-item ${
                  over
                    ? 'bg-badge-error border-status-error'
                    : 'bg-surface-input border-transparent'
                }`}
              >
                <div className="flex items-start gap-2">
                  <div className="flex-1 min-w-0">
                    <p className="text-sm font-medium text-content-primary truncate flex items-center gap-1">
                      {item.is_free_item && <Gift className="w-3.5 h-3.5 text-status-warning shrink-0" />}
                      <span className="truncate">{item.name}</span>
                    </p>
                    {item.is_free_item ? (
                      <p className="text-xs text-status-warning font-medium mt-0.5 truncate">
                        {item.notes
                          ?? `Offert · P.U. ${fmt((item.product?.price ?? 0) * (item.stock_consumption ?? 1))} / ${item.product?.unit ?? 'pièce'}`}
                      </p>
                    ) : (
                      <p className="text-xs text-content-secondary mt-0.5">
                        {fmt(item.price)} / {item.product?.unit ?? 'unité'}
                      </p>
                    )}
                  </div>
                  <button
                    onClick={() => removeItem(item.product_id, item.variant_id)}
                    aria-label={`Retirer ${item.name}`}
                    className="w-11 h-11 -mr-2 -mt-2 rounded-lg flex items-center justify-center text-content-secondary hover:text-status-error hover:bg-badge-error transition-colors shrink-0"
                  >
                    <Trash2 className="w-4 h-4" />
                  </button>
                </div>

                <div className="flex items-center justify-between mt-2">
                  <div className="flex items-center gap-2">
                    <button
                      onClick={() => handleQtyDecrease(item)}
                      aria-label="Retirer un"
                      className="w-11 h-11 rounded-lg bg-surface-card flex items-center justify-center
                                 text-content-secondary hover:text-content-primary hover:bg-brand-600 transition-colors"
                    >
                      <Minus className="w-4 h-4" />
                    </button>
                    <QuantityInput
                      quantity={item.quantity}
                      error={over}
                      onCommit={(qty) => handleQtyChange(item, qty)}
                    />
                    <button
                      onClick={() => handleQtyIncrease(item)}
                      disabled={limited}
                      aria-label="Ajouter un"
                      className={`w-11 h-11 rounded-lg flex items-center justify-center transition-colors
                        ${limited
                          ? 'bg-surface-card text-content-muted cursor-not-allowed'
                          : 'bg-surface-card text-content-secondary hover:text-content-primary hover:bg-brand-600'}`}
                      title={limited ? `Stock max : ${stock}` : undefined}
                    >
                      <Plus className="w-4 h-4" />
                    </button>
                  </div>

                  <div className="text-right">
                    <span className={`font-bold block ${item.is_free_item ? 'text-status-warning' : 'text-content-primary'}`}>
                      {item.is_free_item ? 'Offert' : fmt(item.price * item.quantity)}
                    </span>
                    {/* Indicateur stock */}
                    {item.product?.track_stock && (
                      <span className={`text-xs ${
                        over
                          ? 'text-status-error font-medium'
                          : limited
                          ? 'text-status-warning'
                          : 'text-content-primary'
                      }`}>
                        {over
                          ? `⚠ Max ${stock} ${item.product.unit ?? ''} en stock`.trim()
                          : limited
                          ? `Limite atteinte`
                          : `${remaining} restant${remaining > 1 ? 's' : ''}`}
                      </span>
                    )}
                  </div>
                </div>
              </div>
            );
          })}
        </div>

        {/* Promotions */}
        <div className="px-4 py-2 border-t border-surface-border space-y-2">
          {/* Chips des coupons déjà appliqués */}
          {coupons.length > 0 && (
            <div className="flex flex-wrap gap-1.5">
              {coupons.map((c) => (
                <div
                  key={c.id}
                  className={`flex items-center gap-1.5 px-2 py-1 rounded-lg text-xs font-medium
                    ${c.type === 'free_item'
                      ? 'bg-badge-warning border border-status-warning text-status-warning'
                      : 'bg-badge-success border border-status-success text-status-success'}`}
                >
                  {c.type === 'free_item'
                    ? <Gift className="w-3 h-3 shrink-0" />
                    : <Tag className="w-3 h-3 shrink-0" />}
                  <span>{c.code}</span>
                  <button
                    onClick={() => handleCouponRemove(c.id)}
                    className="opacity-70 hover:opacity-100 transition-opacity"
                  >
                    <X className="w-3 h-3" />
                  </button>
                </div>
              ))}
            </div>
          )}

          {/* Sélecteur de promotions */}
          <CouponPicker
            businessId={businessId}
            currency={currency}
            orderTotal={subtotal()}
            cartItemCount={itemCount()}
            selectedIds={coupons.map((c) => c.id)}
            onAdd={handleCouponAdd}
            onRemove={handleCouponRemove}
          />
        </div>

        {/* Bannière grossiste active */}
        {wholesaleCtx && (
          <div className="mx-4 mb-2 px-3 py-2 rounded-xl bg-badge-warning border border-status-warning flex items-center justify-between gap-2">
            <div className="min-w-0">
              <p className="text-xs font-semibold text-status-warning flex items-center gap-1">
                <Store className="w-3 h-3" /> Prix de gros —{wholesaleCtx.reseller.name}
              </p>
              {wholesaleCtx.client && (
                <p className="text-xs text-content-secondary truncate">Client : {wholesaleCtx.client.name}</p>
              )}
            </div>
            <button
              onClick={() => { resetPriceOverrides(); onWholesaleChange?.(null); }}
              aria-label="Revenir aux prix normaux"
              className="w-11 h-11 -my-2 -mr-2 rounded-lg flex items-center justify-center text-status-warning hover:text-content-primary shrink-0"
            >
              <X className="w-3.5 h-3.5" />
            </button>
          </div>
        )}

        {/* Alertes offres volume */}
        {wholesaleCtx && wholesaleCtx.offers.map((offer: ResellerOffer) => {
          const cartItem = items.find((i) => i.product_id === offer.product_id);
          if (!cartItem) return null;
          const eligible = cartItem.quantity >= offer.min_qty;
          return (
            <div key={offer.id} className={`mx-4 mb-1 px-3 py-1.5 rounded-lg flex items-center gap-2 text-xs
              ${eligible ? 'bg-badge-success border border-status-success text-status-success' : 'bg-badge-warning border border-status-warning/40 text-status-warning'}`}>
              <Gift className="w-3.5 h-3.5 shrink-0" />
              <span>
                {eligible
                  ? `✁EOffre déclenchée : ${offer.bonus_qty} ${offer.product_name ?? ''} offert${offer.bonus_qty > 1 ? 's' : ''}`
                  : `${offer.product_name} : encore ${offer.min_qty - cartItem.quantity} pour ${offer.bonus_qty} offert${offer.bonus_qty > 1 ? 's' : ''}`}
              </span>
            </div>
          );
        })}

        {/* -- Sélecteur client -- */}
        <div className="px-4 py-2 border-t border-surface-border space-y-2">
          {/* Table Selector */}
          {tableId ? (
            <div className="flex items-center gap-2 px-3 py-2 rounded-xl bg-badge-purple border border-status-purple/40 animate-in fade-in slide-in-from-bottom-2">
              <Utensils className="w-3.5 h-3.5 text-status-purple shrink-0" />
              <div className="flex-1 min-w-0">
                <p className="text-xs font-bold text-status-purple truncate">Table {selectedTable?.name || 'chargement...'}</p>
                <p className="text-[10px] text-content-primary uppercase font-semibold">{selectedTable?.floor?.name}</p>
              </div>
              <button
                onClick={() => onTableClear(null)}
                className="text-content-primary hover:text-content-primary shrink-0"
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </div>
          ) : isRestaurant && (
            <p className="text-[10px] text-content-primary italic px-1">Aucune table sélectionnée</p>
          )}

          {selectedClient ? (
            <div className="flex items-center gap-2 px-3 py-2 rounded-xl bg-badge-brand border border-brand-700">
              <User className="w-3.5 h-3.5 text-content-brand shrink-0" />
              <div className="flex-1 min-w-0">
                <p className="text-xs font-medium text-content-brand truncate">{selectedClient.name}</p>
                {selectedClient.phone && <p className="text-xs text-content-primary">{selectedClient.phone}</p>}
              </div>
              <button
                onClick={() => setSelectedClient(null)}
                className="text-content-primary hover:text-content-primary shrink-0"
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </div>
          ) : (
            <div className="relative" ref={clientRef}>
              <button
                onClick={openClientPicker}
                className="flex items-center gap-2 text-xs text-content-secondary hover:text-content-primary transition-colors py-1"
              >
                <User className="w-3.5 h-3.5" />
                Associer un client (optionnel)
              </button>

              {showClientDrop && (
                <div className="absolute bottom-full mb-1 left-0 right-0 z-50 bg-surface-card border border-surface-border rounded-xl shadow-xl overflow-hidden">
                  <div className="p-2 border-b border-surface-border">
                    <div className="relative">
                      <Search className="absolute left-2.5 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-content-primary" />
                      <input
                        autoFocus
                        className="input pl-8 h-8 text-sm"
                        placeholder="Rechercher…"
                        value={clientSearch}
                        onChange={(e) => setClientSearch(e.target.value)}
                      />
                    </div>
                  </div>
                  <div className="max-h-48 overflow-y-auto">
                    {filteredClients.length === 0 ? (
                      <p className="text-xs text-content-primary text-center py-4">
                        {clientList.length === 0 ? 'Aucun client enregistré' : 'Aucun résultat'}
                      </p>
                    ) : (
                      filteredClients.map((c) => (
                        <button
                          key={c.id}
                          onClick={() => {
                            setSelectedClient({ id: c.id, name: c.name, phone: c.phone });
                            setShowClientDrop(false);
                            setClientSearch('');
                          }}
                          className="w-full flex items-center gap-3 px-3 py-2.5 hover:bg-surface-hover transition-colors text-left"
                        >
                          <div className="w-7 h-7 rounded-full bg-surface-input flex items-center justify-center shrink-0 text-xs font-bold text-content-brand">
                            {c.name.charAt(0).toUpperCase()}
                          </div>
                          <div className="min-w-0">
                            <p className="text-sm text-content-primary truncate">{c.name}</p>
                            {c.phone && <p className="text-xs text-content-primary">{c.phone}</p>}
                          </div>
                        </button>
                      ))
                    )}
                  </div>
                </div>
              )}
            </div>
          )}
        </div>

        {/* Récapitulatif */}
        <div className="px-4 py-3 border-t border-surface-border space-y-1.5">
          <div className="flex justify-between text-sm text-content-secondary">
            <span>Sous-total</span>
            <span>{fmt(subtotal())}</span>
          </div>
          {discountAmount() > 0 && (
            <div className="flex justify-between text-sm text-status-success">
              <span>Remise</span>
              <span>-{fmt(discountAmount())}</span>
            </div>
          )}
          {taxRate > 0 && (
            <div className="flex justify-between text-sm text-content-secondary">
              <span>TVA ({taxRate}%{taxInclusive ? ' incluse' : ''})</span>
              <span>{fmt(taxAmount(taxRate, taxInclusive))}</span>
            </div>
          )}
          <div className="flex justify-between text-lg font-bold text-content-primary pt-1 border-t border-surface-border">
            <span>Total</span>
            <span className="text-content-brand">{fmt(total(taxRate, taxInclusive))}</span>
          </div>
        </div>

        {/* Canal de commande (restaurant) */}
        {isRestaurant && (
          <div className="px-4 py-3 border-t border-surface-border space-y-2">
            <div className="grid grid-cols-3 gap-1.5">
              {([
                { ch: 'salle',    icon: Utensils, label: 'Salle'      },
                { ch: 'emporter', icon: Package,  label: 'Emporter'   },
                { ch: 'livraison',icon: Truck,    label: 'Livraison'  },
              ] as { ch: OrderChannel; icon: any; label: string }[]).map(({ ch, icon: Icon, label }) => (
                <button
                  key={ch}
                  onClick={() => setOrderChannel(ch)}
                  className={`flex flex-col items-center gap-1 py-2 rounded-xl border text-[10px] font-bold uppercase tracking-wide transition-all
                    ${orderChannel === ch
                      ? 'border-brand-500 bg-badge-brand text-content-brand'
                      : 'border-surface-border text-content-secondary hover:border-content-muted'}`}
                >
                  <Icon className="w-3.5 h-3.5" />
                  {label}
                </button>
              ))}
            </div>
            {orderChannel === 'livraison' && (
              <input
                type="text"
                value={deliveryAddress}
                onChange={e => setDeliveryAddress(e.target.value)}
                placeholder="Adresse de livraison…"
                className="input text-sm h-9"
              />
            )}
          </div>
        )}

        {/* Bouton paiement */}
        <div className="p-4 border-t border-surface-border space-y-2">
          {isRestaurant && onSplit && items.length > 0 && (
            <button
              onClick={onSplit}
              className="w-full h-9 text-xs flex items-center justify-center gap-2 rounded-xl border border-surface-border text-content-secondary hover:border-brand-500 hover:text-content-brand transition-colors font-medium"
            >
              <SplitSquareHorizontal className="w-3.5 h-3.5" />
              Partager l'addition
            </button>
          )}
          <button
            onClick={onCheckout}
            disabled={hasOverStock}
            className={`w-full h-12 text-base flex items-center justify-center gap-2 rounded-xl font-semibold transition-all
              ${hasOverStock
                ? 'bg-surface-border text-content-muted cursor-not-allowed'
                : 'btn-primary'}`}
          >
            {hasOverStock
              ? 'Ajustez les quantités'
              : `Encaisser · ${fmt(total(taxRate, taxInclusive))}`}
          </button>
        </div>
      </div>

      {showHoldModal && (
        <HoldModal
          onConfirm={(label) => { holdCurrentOrder(label); }}
          onClose={() => setShowHoldModal(false)}
        />
      )}

      {showWholesale && (
        <WholesaleSelector
          businessId={businessId}
          current={wholesaleCtx ?? null}
          onClose={() => setShowWholesale(false)}
          onApplied={(ctx) => { onWholesaleChange?.(ctx); setShowWholesale(false); }}
          onReset={() => { resetPriceOverrides(); onWholesaleChange?.(null); }}
        />
      )}
    </>
  );
}
