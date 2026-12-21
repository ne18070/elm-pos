'use client';
import { confirmAsync } from '@/components/shared/ConfirmDialog';
import { toUserError } from '@/lib/user-error';

import { useState, useEffect } from 'react';
import { X, ArrowLeft, Printer, XCircle, RotateCcw, AlertTriangle, CreditCard, Banknote, Smartphone, Loader2, FileText, MessageCircle, Link, Pencil, Check, Plus, Minus, Trash2 } from 'lucide-react';
import { format } from 'date-fns';
import { fr } from 'date-fns/locale';
import { formatCurrency } from '@/lib/utils';
import { printReceipt } from '@/lib/ipc';
import { generateInvoiceLink } from '@/lib/share-invoice';
import { copyTextToClipboard } from '@/lib/clipboard';
import { triggerWhatsAppShare } from '@/lib/whatsapp-direct';
import { cancelOrder, OrderChangedError, refundOrder, getRefundsForOrder, completeOrderPayment, updatePendingOrder } from '@services/supabase/orders';
import { getProducts } from '@services/supabase/products';
import type { Product } from '@pos-types';
import { logAction } from '@services/supabase/logger';
import { useAuthStore } from '@/store/auth';
import { useCan } from '@/hooks/usePermission';
import { usePointsToReturn } from '@/hooks/usePointsToReturn';
import { useNotificationStore } from '@/store/notifications';
import { RefundModal } from './RefundModal';
import { Badge } from '@/components/ui/Badge';
import { getMoneyReceived, getPaidAmount, getRemainingAmount, isAcompte, isOnlineOrder, isOnlineToCollect, orderStatusBadge } from '@/lib/order-payment';
import { OrderDeliveryFee } from './OrderDeliveryFee';
import { handoverLabel, handoverPlaceLabel, isCashOnDelivery, isDeliveryOrder, deliveryStatusBadge, isDeliveryFeeToSet } from '@/lib/order-delivery';
import { OrderDeliverySteps } from './OrderDeliverySteps';
import { OrderProblemPanel } from './OrderProblemPanel';
import { closeOrderAlert } from '@/lib/alert-cleanup';
import type { Order, Refund, PaymentMethod, Payment } from '@pos-types';

interface OrderDetailProps {
  order: Order;
  currency: string;
  onClose: () => void;
  /** Doit résoudre une fois la liste des commandes effectivement rafraîchie —
   *  voir les appels `await onRefresh()` ci-dessous : sans ce await, la liste
   *  affichée à la réouverture pouvait encore montrer l'ancien état (acompte
   *  non soldé) le temps que le refetch réseau se termine. */
  onRefresh: () => void | Promise<void>;
  /** Applique tout de suite un changement connu localement (ex: paiement du
   *  solde) à la commande dans la liste, sans attendre le refetch réseau —
   *  voir handleCompletePayment. */
  onOrderPatched?: (orderId: string, updater: (order: Order) => Order) => void;
  onPrint?: (order: Order) => void;
}

const METHOD_LABELS: Record<string, string> = {
  cash:         'Espèces',
  card:         'Carte',
  mobile_money: 'Mobile Money',
  partial:      'Acompte',
};

const PAYMENT_METHODES: Exclude<PaymentMethod, 'partial'>[] = ['cash', 'card', 'mobile_money'];

export function OrderDetail({ order, currency, onClose, onRefresh, onOrderPatched, onPrint }: OrderDetailProps) {
  const { business, user } = useAuthStore();
  const { success, error: notifError, warning } = useNotificationStore();
  const [showRefundModal, setShowRefundModal]     = useState(false);
  const [showCompleteForm, setShowCompleteForm]   = useState(false);
  const [completeMethod, setCompleteMethod]       = useState<Exclude<PaymentMethod, 'partial'>>('cash');
  const [completeAmount, setCompleteAmount]       = useState('');
  const [completing, setCompleting]               = useState(false);
  const [sharingWa, setSharingWa]                 = useState(false);
  const [copying, setCopying]                     = useState(false);
  const [invoiceLink, setInvoiceLink]             = useState('');
  const [refunds, setRefunds]                     = useState<Refund[]>([]);

  // Édition d'une commande non encaissée
  interface EditLine { key: string; product_id: string; variant_id: string | null; name: string; price: string; quantity: string; notes: string | null }
  const [editMode, setEditMode]     = useState(false);
  const [editLines, setEditLines]   = useState<EditLine[]>([]);
  const [savingEdit, setSavingEdit] = useState(false);
  const [products, setProducts]     = useState<Product[]>([]);
  const [addPid, setAddPid]         = useState('');
  // Remise/coupon éditables (voir "Totaux" plus bas et handleSaveEdit)
  const [editDiscount, setEditDiscount]         = useState('0');
  const [editRemoveCoupon, setEditRemoveCoupon] = useState(false);

  const can = useCan();
  const fmt              = (n: number) => formatCurrency(n, currency);
  const isAdmin          = can('cancel_orders');
  const canEditOrders    = can('edit_orders');
  const partial          = isAcompte(order);
  const paidAmt          = getPaidAmount(order);
  const remaining        = getRemainingAmount(order);
  const pointsToReturn   = usePointsToReturn('order_id', order.id, order.payments);
  // Commande en ligne (boutique, WhatsApp) : réglée chez le marchand, à la livraison ou au retrait.
  const onlineToCollect  = isOnlineToCollect(order);
  const toCollect        = partial || onlineToCollect;
  const statusBadge      = orderStatusBadge(order);
  // Commande en ligne : l'étape de livraison est déjà dans son statut
  const deliveryBadge    = isOnlineOrder(order) ? null : deliveryStatusBadge(order);
  // Commande à livrer : étapes Préparer → Attribuer → En route → Livrée (OrderDeliverySteps)
  const showDelivery     = isDeliveryOrder(order) && !!order.source && ['boutique', 'whatsapp', 'public'].includes(order.source) && order.delivery_status !== 'delivered';
  // Paiement à la livraison : tant que la commande n'est pas partie, la première
  // étape est « Préparer pour livraison » — « Encaisser » passe au second plan.
  const codBeforeDeparture = isCashOnDelivery(order) && order.delivery_status !== 'out_for_delivery';
  // Le caissier (staff) peut modifier une commande tant qu'aucun paiement n'a
  // été encaissé — le RPC update_pending_order refuse dès qu'un acompte existe.
  const canEdit          = canEditOrders && order.status === 'pending' && paidAmt <= 0.01;

  const editSubtotal = editLines.reduce((s, l) => s + (parseFloat(l.price) || 0) * (parseFloat(l.quantity) || 0), 0);
  const editDiscountNum      = parseFloat(editDiscount) || 0;
  const discountExceedsTotal = editDiscountNum > editSubtotal;
  const editTaxable          = Math.max(0, editSubtotal - editDiscountNum);

  // --- Contrôle du stock disponible en édition -------------------------------
  // La commande "réserve" déjà sa quantité d'origine → budget dispo par produit
  // = stock actuel + stock déjà décrémenté par la commande. Tout est compté en
  // unités de STOCK (quantité × consommation : un carton = 12 unités…), comme
  // update_pending_order (migration 157).
  const originalQtyByProduct: Record<string, number> = {};
  for (const it of order.items ?? []) {
    originalQtyByProduct[it.product_id] = (originalQtyByProduct[it.product_id] ?? 0) + (it.stock_qty ?? it.quantity);
  }
  const productById = new Map(products.map((p) => [p.id, p]));
  function stockBudget(pid: string): number {
    const p = productById.get(pid);
    if (!p || !p.track_stock) return Infinity;
    return (p.stock ?? 0) + (originalQtyByProduct[pid] ?? 0);
  }
  function unitConsumption(l: EditLine): number {
    const same = (order.items ?? []).filter(
      (it) => it.product_id === l.product_id && (it.variant_id ?? null) === (l.variant_id ?? null) && it.quantity > 0,
    );
    const orig = same.find((it) => String(it.price) === l.price) ?? same[0];
    if (orig) return (orig.stock_qty ?? orig.quantity) / orig.quantity;
    const v = productById.get(l.product_id)?.variants?.find((x) => x.id === l.variant_id);
    return v?.stock_consumption && v.stock_consumption > 0 ? v.stock_consumption : 1;
  }
  const usedByProduct: Record<string, number> = {};
  for (const l of editLines) {
    usedByProduct[l.product_id] = (usedByProduct[l.product_id] ?? 0) + (parseFloat(l.quantity) || 0) * unitConsumption(l);
  }
  const overspentPids = new Set(
    Object.keys(usedByProduct).filter((pid) => usedByProduct[pid] > stockBudget(pid)),
  );
  const hasStockError = overspentPids.size > 0;
  const taxRate      = business?.tax_rate ?? 0;
  const taxInclusive = business?.tax_inclusive ?? false;
  const editTax      = taxInclusive
    ? (taxRate > 0 ? Math.round(editTaxable * taxRate / (100 + taxRate) * 100) / 100 : 0)
    : Math.round(editTaxable * taxRate) / 100;
  // Les frais de livraison restent dus (update_pending_order les garde, migration 212)
  const deliveryFee  = Number(order.delivery_fee ?? 0);
  const editTotal    = (taxInclusive ? editTaxable : editTaxable + editTax) + deliveryFee;

  function startEdit() {
    setEditLines((order.items ?? []).map((it) => ({
      key: it.id ?? Math.random().toString(36).slice(2),
      product_id: it.product_id,
      variant_id: it.variant_id ?? null,
      name: it.name,
      price: String(it.price),
      quantity: String(it.quantity),
      notes: it.notes ?? null,
    })));
    setAddPid('');
    setEditDiscount(String(order.discount_amount || 0));
    setEditRemoveCoupon(false);
    setEditMode(true);
    if (business?.id) {
      getProducts(business.id).then(setProducts).catch(() => {});
    }
  }

  function setLine(key: string, patch: Partial<EditLine>) {
    setEditLines((ls) => ls.map((l) => l.key === key ? { ...l, ...patch } : l));
  }
  function removeLine(key: string) {
    setEditLines((ls) => ls.filter((l) => l.key !== key));
  }
  function addLine(pid: string) {
    const p = products.find((x) => x.id === pid);
    if (!p) return;
    setEditLines((ls) => [...ls, {
      key: Math.random().toString(36).slice(2),
      product_id: p.id,
      variant_id: null,
      name: p.name,
      price: String(p.price ?? 0),
      quantity: '1',
      notes: null,
    }]);
    setAddPid('');
  }

  async function handleSaveEdit() {
    const items = editLines
      .map((l) => ({
        product_id: l.product_id,
        variant_id: l.variant_id,
        name: l.name,
        price: parseFloat(l.price) || 0,
        quantity: parseFloat(l.quantity) || 0,
        notes: l.notes,
      }))
      .filter((i) => i.quantity > 0);
    if (items.length === 0) { notifError('Ajoutez au moins un article'); return; }
    if (hasStockError) { notifError('Quantité supérieure au stock disponible'); return; }
    if (editDiscountNum < 0) { notifError('La remise ne peut pas être négative'); return; }
    if (discountExceedsTotal) { notifError('La remise dépasse le sous-total'); return; }

    setSavingEdit(true);
    try {
      await updatePendingOrder(order.id, {
        items,
        tax_rate: taxRate,
        tax_inclusive: taxInclusive,
        customer_name: order.customer_name ?? null,
        customer_phone: order.customer_phone ?? null,
        discount_amount: editDiscountNum,
        remove_coupon: editRemoveCoupon,
      });
      logAction({
        business_id: order.business_id,
        action:      'order.edited',
        entity_type: 'order',
        entity_id:   order.id,
        user_id:     user?.id,
        user_name:   user?.full_name,
        metadata:    { items: items.length, total: editTotal, discount: editDiscountNum, coupon_removed: editRemoveCoupon },
      });
      success('Commande modifiée');
      setEditMode(false);
      await onRefresh();
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setSavingEdit(false);
    }
  }

  useEffect(() => {
    if (order.status === 'refunded') {
      getRefundsForOrder(order.id).then(setRefunds).catch(() => {});
    }
  }, [order.id, order.status]);

  useEffect(() => {
    setInvoiceLink('');
    // Commande ouverte : son alerte « Nouvelle commande » est vue
    void closeOrderAlert(order.id);
  }, [order.id]);

  // Le panneau détail n'est jamais remonté quand on change de commande
  // sélectionnée (pas de `key` côté OrdersPage) — sans ce reset, un formulaire
  // resté ouvert (édition, solde, remboursement) continue de référencer l'état
  // de l'ANCIENNE commande alors que `order` (et donc `order.id` envoyé aux
  // actions) pointe déjà sur la nouvelle. C'est ce qui a permis à une édition
  // destinée à une commande d'être enregistrée sur une autre (cf. incident
  // Aminata Sow / Amadou Dabo, 18/09/2026 ~14:42).
  useEffect(() => {
    setEditMode(false);
    setEditLines([]);
    setEditDiscount('0');
    setEditRemoveCoupon(false);
    setAddPid('');
    setShowCompleteForm(false);
    setCompleteAmount('');
    setShowRefundModal(false);
  }, [order.id]);

  // Pré-remplir le montant quand on ouvre le formulaire
  useEffect(() => {
    if (showCompleteForm) {
      setCompleteAmount(String(remaining));
    }
  }, [showCompleteForm, remaining]);

  async function handleWhatsAppShare() {
    if (!order || !business) return;
    setSharingWa(true);
    try {
      const publicUrl = await generateInvoiceLink(order, business);
      const orderRef = order.id.slice(0, 8).toUpperCase();
      const greeting  = order.customer_name ? `Bonjour ${order.customer_name},` : 'Bonjour,';
      const text = `${greeting} voici votre facture n° *${orderRef}* 🧾\n\n` +
        `🔗 Télécharger le PDF : ${publicUrl}\n\n` +
        `Merci pour votre confiance ! 🙏`;

      triggerWhatsAppShare(order.customer_phone || '', text);
      success('Lien préparé pour WhatsApp');
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setSharingWa(false);
    }
  }

  async function handleCopyLink() {
    if (!order || !business) return;
    if (invoiceLink) {
      try {
        await copyTextToClipboard(invoiceLink);
        success('Lien copié dans le presse-papier');
      } catch {
        warning('Touchez le champ du lien puis copiez-le manuellement.');
      }
      return;
    }

    setCopying(true);
    try {
      const url = await generateInvoiceLink(order, business);
      setInvoiceLink(url);
      try {
        await copyTextToClipboard(url);
        success('Lien copié dans le presse-papier');
      } catch {
        warning('Lien prêt. Appuyez encore sur "Lien PDF" pour le copier.');
      }
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setCopying(false);
    }
  }

  async function handlePrint() {
    if (!business || !user) return;
    try {
      await printReceipt({ order, business, cashier_name: user.full_name });
      success("Reçu envoyé à l'imprimante");
    } catch (err) {
      notifError(toUserError(err));
    }
  }

  async function handleCancel() {
    // La caisse (migration 222) et la comptabilité comptent cet argent comme rendu
    const received = getMoneyReceived(order);
    const giveBack = received > 0
      ? `Rendez au client les ${fmt(received)} déjà versés : la caisse et la comptabilité les comptent comme rendus.\n\n`
      : '';
    const points = pointsToReturn > 0
      ? `Les ${pointsToReturn} points de fidélité utilisés sont rendus au client automatiquement.\n\n`
      : '';
    if (!(await confirmAsync(
      `Annuler cette commande ?\n\n${giveBack}${points}Le stock sera restauré et le coupon éventuellement appliqué sera annulé.`,
      { confirmLabel: 'Annuler la commande' },
    ))) return;
    try {
      await cancelOrder(order.id, paidAmt);
      logAction({
        business_id: order.business_id,
        action:      'order.cancelled',
        entity_type: 'order',
        entity_id:   order.id,
        user_id:     user?.id,
        user_name:   user?.full_name,
        metadata:    { total: order.total },
      });
      success('Commande annulée');
      await onRefresh();
      onClose();
    } catch (err) {
      notifError(toUserError(err));
      // Ce panneau n'est plus à jour : retour à la liste rechargée
      if (err instanceof OrderChangedError) { await onRefresh(); onClose(); }
    }
  }

  async function handleRefund(amount: number, reason: string) {
    await refundOrder({
      orderId:    order.id,
      amount,
      reason:     reason || undefined,
      refundedBy: user?.id,
    });
    logAction({
      business_id: order.business_id,
      action:      'order.refunded',
      entity_type: 'order',
      entity_id:   order.id,
      user_id:     user?.id,
      user_name:   user?.full_name,
      metadata:    { amount, reason: reason || null },
    });
    success(`Remboursement de ${fmt(amount)} enregistré`);
    await onRefresh();
    onClose();
  }

  async function handleCompletePayment() {
    const amount = parseFloat(completeAmount) || 0;
    if (amount <= 0) { notifError('Montant invalide'); return; }
    if (amount > remaining + 0.01) { notifError(`Montant supérieur au reste dû (${fmt(remaining)})`); return; }

    setCompleting(true);
    try {
      await completeOrderPayment({ orderId: order.id, method: completeMethod, amount });
      logAction({
        business_id: order.business_id,
        action:      'order.payment_completed',
        entity_type: 'order',
        entity_id:   order.id,
        user_id:     user?.id,
        user_name:   user?.full_name,
        metadata:    { amount, method: completeMethod, fully_paid: amount >= remaining - 0.01 },
      });
      success(`Paiement de ${fmt(amount)} enregistré${amount >= remaining - 0.01 ? ' —commande soldée !' : ''}`);
      // Reflète le paiement dans la liste tout de suite (on connaît déjà le
      // montant et la méthode) plutôt que d'attendre un aller-retour réseau
      // complet juste pour rafraîchir une ligne — le onRefresh() ci-dessous
      // reste lancé en tâche de fond pour rester la source de vérité.
      onOrderPatched?.(order.id, (o) => {
        const newPayment: Payment = {
          id:       `optimistic-${Date.now()}`,
          order_id: o.id,
          method:   completeMethod,
          amount,
          paid_at:  new Date().toISOString(),
        };
        const payments  = [...(o.payments ?? []), newPayment];
        const totalPaid = payments.reduce((s, p) => s + p.amount, 0);
        return { ...o, payments, status: totalPaid >= o.total - 0.01 ? 'paid' : o.status };
      });
      onClose();
      onRefresh();
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setCompleting(false);
    }
  }

  return (
    <>
      {/* Mobile : plein écran au-dessus de la liste (une colonne de 320 px à côté
          d'elle ne laissait que ~55 px à la liste sur un téléphone). md+ : panneau latéral. */}
      <div className="fixed inset-0 z-40 pt-[env(safe-area-inset-top)] md:pt-0 md:static md:inset-auto md:z-auto w-full md:w-80 md:border-l border-surface-border bg-surface-card flex flex-col h-full">
        {/* En-tête */}
        <div className="flex items-center md:justify-between px-4 py-2 md:py-3 border-b border-surface-border">
          <div>
            <p className="font-semibold text-content-primary font-mono text-sm">
              #{order.id.slice(0, 8).toUpperCase()}
            </p>
            <p className="text-xs text-content-secondary">
              {format(new Date(order.created_at), 'dd MMM yyyy, HH:mm', { locale: fr })}
            </p>
          </div>
          <button onClick={onClose} aria-label="Fermer le détail"
            className="order-first md:order-none -ml-2 md:ml-0 mr-2 md:mr-0 h-11 w-11 flex items-center justify-center rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover">
            <ArrowLeft className="w-5 h-5 md:hidden" />
            <X className="w-5 h-5 hidden md:block" />
          </button>
        </div>

        {/* Contenu */}
        <div className="flex-1 overflow-y-auto p-4 space-y-4">
          {/* Statut */}
          <div className="flex items-center justify-between">
            <p className="label">Statut</p>
            <div className="flex items-center gap-1.5 flex-wrap justify-end">
              <Badge tone={statusBadge.tone}>{statusBadge.label}</Badge>
              {deliveryBadge && <Badge tone={deliveryBadge.tone}>{deliveryBadge.label}</Badge>}
            </div>
          </div>

          {order.source === 'boutique' && business && !editMode && (
            <OrderProblemPanel businessId={business.id} orderId={order.id} />
          )}

          {showDelivery && !editMode && (
            <OrderDeliverySteps
              order={order}
              remaining={remaining}
              onChanged={(patch) => onOrderPatched?.(order.id, (o) => ({ ...o, ...patch }))}
            />
          )}

          {order.handover_check && (
            <p className={`text-xs rounded-lg px-3 py-2 ${order.handover_check === 'code' ? 'bg-badge-success text-status-success' : 'bg-badge-warning text-status-warning'}`}>
              {handoverLabel(order)}
            </p>
          )}

          {order.handover_location && (
            <div className="text-xs rounded-lg px-3 bg-surface-input text-content-secondary flex items-center justify-between gap-3">
              <span className="py-2">{handoverPlaceLabel(order)}</span>
              <a
                href={`https://maps.google.com/?q=${order.handover_location.latitude},${order.handover_location.longitude}`}
                target="_blank" rel="noreferrer"
                className="shrink-0 min-h-[44px] px-2 flex items-center font-medium text-content-brand hover:underline"
              >
                Voir
              </a>
            </div>
          )}

          {/* Client (acompte) */}
          {order.customer_name && (
            <div className="bg-badge-warning border border-status-warning rounded-xl px-3 py-2.5 space-y-0.5">
              <p className="label text-status-warning">Client</p>
              <p className="text-sm font-semibold text-content-primary">{order.customer_name}</p>
              {order.customer_phone && (
                <p className="text-sm text-content-secondary">{order.customer_phone}</p>
              )}
              {order.customer_phone2 && (
                <p className="text-sm text-content-secondary">2ᵉ numéro : {order.customer_phone2}</p>
              )}
            </div>
          )}

          {/* Revendeur (vente de gros) */}
          {order.reseller && (
            <div className="bg-brand-500/10 border border-brand-500/40 rounded-xl px-3 py-2.5 space-y-0.5">
              <p className="label text-brand-400">Revendeur</p>
              <p className="text-sm font-semibold text-content-primary">{order.reseller.name}</p>
              {order.reseller_client && (
                <p className="text-sm text-content-secondary">
                  Client : {order.reseller_client.name}
                  {order.reseller_client.phone ? ` · ${order.reseller_client.phone}` : ''}
                </p>
              )}
            </div>
          )}

          {/* Caissier */}
          <div>
            <p className="label">Caissier</p>
            <p className="text-sm text-content-primary">{order.cashier?.full_name ?? '—'}</p>
          </div>

          {/* Articles */}
          <div>
            <div className="flex items-center justify-between">
              <p className="label">Articles</p>
              {canEdit && !editMode && (
                <button
                  onClick={startEdit}
                  className="flex items-center gap-1 text-xs text-content-brand hover:underline"
                >
                  <Pencil className="w-3 h-3" /> Modifier
                </button>
              )}
            </div>

            {!editMode ? (
              <div className="space-y-2">
                {order.items?.map((item) => (
                  <div key={item.id} className="flex justify-between text-sm">
                    <div className="flex-1 min-w-0">
                      <p className="text-content-primary truncate">{item.name}</p>
                      <p className="text-content-primary text-xs">{fmt(item.price)} —{item.quantity}</p>
                      {item.notes && (
                        <p className="text-content-secondary text-xs italic mt-0.5">{item.notes}</p>
                      )}
                    </div>
                    <p className="text-content-primary font-medium shrink-0 ml-2">{fmt(item.total)}</p>
                  </div>
                ))}
              </div>
            ) : (
              <div className="space-y-2">
                {editLines.map((l) => {
                  const budget = stockBudget(l.product_id);
                  const over   = overspentPids.has(l.product_id);
                  const nextInc = String((parseFloat(l.quantity) || 0) + 1);
                  const incBlocked = budget !== Infinity && (parseFloat(nextInc) || 0) > budget;
                  return (
                  <div key={l.key} className={`bg-surface-input rounded-lg p-2 space-y-1.5 ${over ? 'ring-1 ring-status-error' : ''}`}>
                    <div className="flex items-center justify-between gap-2">
                      <p className="text-sm text-content-primary truncate flex-1">{l.name}</p>
                      <button onClick={() => removeLine(l.key)} className="text-content-muted hover:text-status-error shrink-0">
                        <Trash2 className="w-3.5 h-3.5" />
                      </button>
                    </div>
                    <div className="flex items-center gap-2">
                      <div className="flex items-center gap-1">
                        <button
                          onClick={() => setLine(l.key, { quantity: String(Math.max(1, (parseFloat(l.quantity) || 1) - 1)) })}
                          className="w-7 h-7 rounded-lg bg-surface-card border border-surface-border flex items-center justify-center text-content-secondary"
                        ><Minus className="w-3 h-3" /></button>
                        <input
                          type="number" min="0" step="1"
                          value={l.quantity}
                          onChange={(e) => setLine(l.key, { quantity: e.target.value })}
                          className={`input h-7 w-14 text-center text-sm px-1 ${over ? 'border-status-error text-status-error' : ''}`}
                        />
                        <button
                          onClick={() => setLine(l.key, { quantity: nextInc })}
                          disabled={incBlocked}
                          className="w-7 h-7 rounded-lg bg-surface-card border border-surface-border flex items-center justify-center text-content-secondary disabled:opacity-40 disabled:cursor-not-allowed"
                        ><Plus className="w-3 h-3" /></button>
                      </div>
                      <span className="text-content-muted text-xs">×</span>
                      <input
                        type="number" min="0" step="0.01"
                        value={l.price}
                        onChange={(e) => setLine(l.key, { price: e.target.value })}
                        className="input h-7 flex-1 text-sm px-2"
                        aria-label="Prix unitaire"
                      />
                    </div>
                    {budget !== Infinity && (
                      <p className={`text-[11px] ${over ? 'text-status-error font-medium' : 'text-content-muted'}`}>
                        {over ? `Stock insuffisant — ${budget} disponible` : `Stock disponible : ${budget}`}
                      </p>
                    )}
                  </div>
                  );
                })}

                {products.length > 0 && (
                  <select
                    value={addPid}
                    onChange={(e) => { setAddPid(e.target.value); addLine(e.target.value); }}
                    className="input h-8 text-sm w-full"
                  >
                    <option value="">+ Ajouter un article…</option>
                    {products.map((p) => (
                      <option key={p.id} value={p.id}>{p.name} — {fmt(p.price ?? 0)}</option>
                    ))}
                  </select>
                )}
              </div>
            )}
          </div>

          {/* Totaux */}
          <div className="bg-surface-input rounded-xl p-3 space-y-1.5">
            <div className="flex justify-between text-sm text-content-secondary">
              <span>Sous-total</span>
              <span>{fmt(editMode ? editSubtotal : order.subtotal)}</span>
            </div>
            {editMode ? (
              <div className="flex items-center justify-between gap-2 text-sm">
                <div className="flex items-center gap-1.5 min-w-0">
                  <span className="text-content-secondary shrink-0">Remise</span>
                  {order.coupon_code && (
                    editRemoveCoupon ? (
                      <span className="text-xs text-content-muted italic truncate">
                        coupon {order.coupon_code} retiré
                      </span>
                    ) : (
                      <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded bg-badge-brand text-content-brand text-xs font-medium shrink-0">
                        {order.coupon_code}
                        <button
                          type="button"
                          onClick={() => { setEditRemoveCoupon(true); setEditDiscount('0'); }}
                          title="Détacher le coupon de cette commande"
                          className="hover:text-status-error"
                        >
                          <X className="w-3 h-3" />
                        </button>
                      </span>
                    )
                  )}
                </div>
                <input
                  type="number" min="0" step="0.01"
                  value={editDiscount}
                  onChange={(e) => setEditDiscount(e.target.value)}
                  className={`input h-7 w-24 text-right text-sm px-2 ${discountExceedsTotal ? 'border-status-error text-status-error' : ''}`}
                  aria-label="Montant de la remise"
                />
              </div>
            ) : (
              <>
                {order.discount_amount > 0 && (
                  <div className="flex justify-between text-sm text-status-success">
                    <span>Remise {order.coupon_code && `(${order.coupon_code})`}</span>
                    <span>-{fmt(order.discount_amount)}</span>
                  </div>
                )}
                {order.coupon_code && order.discount_amount === 0 && (
                  <div className="flex justify-between text-sm text-status-warning">
                    <span>Offre ({order.coupon_code})</span>
                    <span>{order.coupon_notes ?? 'Article offert'}</span>
                  </div>
                )}
              </>
            )}
            {(editMode ? editTax : order.tax_amount) > 0 && (
              <div className="flex justify-between text-sm text-content-secondary">
                <span>TVA</span>
                <span>{fmt(editMode ? editTax : order.tax_amount)}</span>
              </div>
            )}
            <OrderDeliveryFee
              order={order}
              currency={currency}
              readOnly={editMode}
              onChanged={(patch) => onOrderPatched?.(order.id, (o) => ({ ...o, ...patch }))}
            />
            <div className="flex justify-between font-bold text-content-primary pt-1 border-t border-surface-border">
              <span>Total</span>
              <span>{fmt(editMode ? editTotal : order.total)}</span>
            </div>

            {/* Reste à régler (acompte de caisse, ou commande en ligne pas encore réglée) */}
            {toCollect && (
              <>
                {paidAmt > 0.01 && (
                  <div className="flex justify-between text-sm text-content-brand pt-1 border-t border-surface-border">
                    <span>Déjà versé</span>
                    <span className="font-medium">{fmt(paidAmt)}</span>
                  </div>
                )}
                <div className="flex justify-between text-status-warning font-bold">
                  <span>Reste à régler</span>
                  <span className="text-lg">{fmt(remaining)}</span>
                </div>
              </>
            )}
          </div>

          {/* Paiements reçus */}
          {order.payments?.length > 0 && (
            <div>
              <p className="label">Paiements reçus</p>
              {order.payments.map((p) => (
                <div key={p.id} className="flex justify-between text-sm py-1">
                  <span className="text-content-secondary">{METHOD_LABELS[p.method] ?? p.method}</span>
                  <span className="text-content-primary">{fmt(p.amount)}</span>
                </div>
              ))}
            </div>
          )}

          {/* Historique remboursements */}
          {refunds.length > 0 && (
            <div>
              <p className="label">Remboursements</p>
              {refunds.map((r) => (
                <div key={r.id} className="text-sm py-1.5 border-b border-surface-border last:border-0">
                  <div className="flex justify-between">
                    <span className="text-status-purple font-medium">-{fmt(r.amount)}</span>
                    <span className="text-content-primary text-xs">
                      {format(new Date(r.refunded_at), 'dd/MM/yyyy HH:mm')}
                    </span>
                  </div>
                  {r.reason && <p className="text-xs text-content-primary mt-0.5">{r.reason}</p>}
                </div>
              ))}
            </div>
          )}

          {/* Alerte acompte */}
          {onlineToCollect && !showCompleteForm && (
            <div className="flex gap-2 p-3 bg-badge-info border border-status-info/30 rounded-xl text-xs text-status-info">
              <CreditCard className="w-4 h-4 shrink-0 mt-0.5" />
              <span>
                {isCashOnDelivery(order)
                  ? 'Paiement à la livraison : sortez la commande pour livraison, le livreur encaisse à la remise.'
                  : 'Commande en ligne : le client règle à la livraison ou au retrait. Encaissez-la au moment du paiement.'}
              </span>
            </div>
          )}
          {partial && !showCompleteForm && (
            <div className="flex gap-2 p-3 bg-badge-warning border border-status-warning rounded-xl text-xs text-status-warning">
              <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
              <span>Acompte de <strong>{fmt(paidAmt)}</strong> versé. Reste à régler : <strong>{fmt(remaining)}</strong>.</span>
            </div>
          )}
        </div>

        {/* Actions */}
        <div className="p-4 border-t border-surface-border space-y-2">
          {editMode ? (
            <div className="space-y-2">
              {hasStockError && (
                <div className="flex gap-2 p-2.5 bg-badge-error border border-status-error rounded-xl text-xs text-status-error">
                  <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
                  <span>Une quantité dépasse le stock disponible.</span>
                </div>
              )}
              {discountExceedsTotal && (
                <div className="flex gap-2 p-2.5 bg-badge-error border border-status-error rounded-xl text-xs text-status-error">
                  <AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />
                  <span>La remise dépasse le sous-total.</span>
                </div>
              )}
              <div className="flex gap-2">
                <button
                  onClick={() => setEditMode(false)}
                  disabled={savingEdit}
                  className="btn-secondary flex-1 h-10 text-sm"
                >
                  Annuler
                </button>
                <button
                  onClick={handleSaveEdit}
                  disabled={savingEdit || editLines.length === 0 || hasStockError || discountExceedsTotal || editDiscountNum < 0}
                  className="btn-primary flex-1 h-10 text-sm flex items-center justify-center gap-1.5"
                >
                  {savingEdit ? <Loader2 className="w-4 h-4 animate-spin" /> : <Check className="w-4 h-4" />}
                  Enregistrer
                </button>
              </div>
            </div>
          ) : (
          <div className="space-y-2">
          <div className="grid grid-cols-2 gap-2">
            <button
              onClick={handlePrint}
              className="btn-secondary flex items-center justify-center gap-2 h-10 text-xs"
            >
              <Printer className="w-4 h-4" />
              Reçu
            </button>
            <button
              onClick={() => onPrint?.(order)}
              className="btn-secondary flex items-center justify-center gap-2 h-10 text-xs"
            >
              <FileText className="w-4 h-4" />
              Facture
            </button>
          </div>
          
          <div className="grid grid-cols-2 gap-2">
            <button
              onClick={handleWhatsAppShare}
              disabled={sharingWa}
              className="flex items-center justify-center gap-1.5 h-10 rounded-xl border border-status-success bg-badge-success text-status-success hover:bg-badge-success transition-colors text-xs font-medium"
              title="Partager via WhatsApp"
            >
              {sharingWa ? <Loader2 className="w-4 h-4 animate-spin" /> : <MessageCircle className="w-4 h-4" />}
              WhatsApp
            </button>
            <button
              onClick={handleCopyLink}
              disabled={copying}
              className="btn-secondary flex items-center justify-center gap-1.5 h-10 text-xs font-medium"
              title="Copier le lien PDF"
            >
              {copying ? <Loader2 className="w-4 h-4 animate-spin" /> : <Link className="w-4 h-4" />}
              Lien PDF
            </button>
          </div>
          {invoiceLink && (
            <input
              readOnly
              value={invoiceLink}
              onFocus={(event) => event.currentTarget.select()}
              onClick={(event) => event.currentTarget.select()}
              className="input h-9 text-xs font-mono"
              aria-label="Lien PDF"
            />
          )}

          {/* Compléter le paiement — acompte ou commande WhatsApp en attente.
              Le formulaire s'affiche ici, à l'endroit même du bouton qui l'ouvre
              (footer fixe) — et non plus dans le panneau de contenu défilant
              au-dessus, où il pouvait apparaître hors champ et donner
              l'impression que le bouton "Encaisser" ne faisait rien. */}
          {/* Frais de livraison à fixer d'abord (formulaire des frais, plus haut) : le
              serveur refuse l'encaissement, la commande serait payée sans eux (241) */}
          {toCollect && isDeliveryFeeToSet(order) && (
            <p className="text-xs text-status-warning text-center">
              Fixez d&apos;abord les frais de livraison (0 si elle est offerte) pour pouvoir encaisser.
            </p>
          )}
          {toCollect && !isDeliveryFeeToSet(order) && (
            showCompleteForm ? (
              <div className="bg-badge-warning border border-status-warning rounded-xl p-3 space-y-3">
                <p className="text-xs text-status-warning font-medium uppercase tracking-wider">
                  {onlineToCollect ? `Encaisser la commande (${fmt(remaining)})` : `Encaisser le reste (${fmt(remaining)})`}
                </p>

                {/* Méthode */}
                <div className="grid grid-cols-3 gap-1.5">
                  {PAYMENT_METHODES.map((m) => (
                    <button
                      key={m}
                      onClick={() => setCompleteMethod(m)}
                      className={`flex flex-col items-center gap-1 py-2 rounded-lg border text-xs transition-all ${
                        completeMethod === m
                          ? 'border-brand-500 bg-badge-brand text-content-brand'
                          : 'border-surface-border text-content-secondary hover:text-content-primary'
                      }`}
                    >
                      {m === 'cash'         && <Banknote className="w-4 h-4" />}
                      {m === 'card'         && <CreditCard className="w-4 h-4" />}
                      {m === 'mobile_money' && <Smartphone className="w-4 h-4" />}
                      <span>{m === 'cash' ? 'Espèces' : m === 'card' ? 'Carte' : 'Mobile'}</span>
                    </button>
                  ))}
                </div>

                {/* Montant */}
                <div>
                  <label className="text-xs text-content-secondary mb-1 block">Montant reçu</label>
                  <input
                    type="number"
                    inputMode="decimal"
                    value={completeAmount}
                    onChange={(e) => setCompleteAmount(e.target.value)}
                    className="input text-center font-bold"
                  />
                </div>

                <div className="flex gap-2">
                  <button
                    onClick={() => setShowCompleteForm(false)}
                    className="btn-secondary flex-1 h-9 text-sm"
                  >
                    Annuler
                  </button>
                  <button
                    onClick={handleCompletePayment}
                    disabled={completing}
                    className="btn-primary flex-1 h-9 text-sm flex items-center justify-center gap-1.5"
                  >
                    {completing && <Loader2 className="w-3 h-3 animate-spin" />}
                    Valider
                  </button>
                </div>
              </div>
            ) : codBeforeDeparture ? (
              // Paiement à la livraison : encaissement possible (client passé payer), mais secondaire
              <button
                onClick={() => setShowCompleteForm(true)}
                className="btn-secondary w-full flex items-center justify-center gap-2 h-10 text-xs"
              >
                <CreditCard className="w-4 h-4" />
                Déjà payé ? Encaisser ({fmt(remaining)})
              </button>
            ) : partial ? (
              <button
                onClick={() => setShowCompleteForm(true)}
                className="btn-primary w-full flex items-center justify-center gap-2 h-11 text-sm"
              >
                <CreditCard className="w-4 h-4" />
                Encaisser le reste ({fmt(remaining)})
              </button>
            ) : (
              <button
                onClick={() => setShowCompleteForm(true)}
                className="btn-primary w-full flex items-center justify-center gap-2 h-11 text-sm"
              >
                <CreditCard className="w-4 h-4" />
                Encaisser ({fmt(remaining)})
              </button>
            )
          )}

          {isAdmin && order.status === 'paid' && !partial && (
            <div className="flex gap-2">
              <button
                onClick={() => setShowRefundModal(true)}
                className="flex-1 flex items-center justify-center gap-2 h-10 rounded-xl
                           border border-status-purple/40 text-status-purple hover:bg-badge-purple transition-colors text-sm font-medium"
              >
                <RotateCcw className="w-4 h-4" />
                Rembourser
              </button>
              <button
                onClick={handleCancel}
                className="flex items-center justify-center gap-2 px-3 h-10 rounded-xl
                           border border-status-error text-status-error hover:bg-badge-error transition-colors"
                aria-label="Annuler la commande"
              >
                <XCircle className="w-4 h-4" />
                <span className="text-sm font-medium">Annuler</span>
              </button>
            </div>
          )}

          {isAdmin && (order.status === 'pending' || partial) && (
            <button
              onClick={handleCancel}
              className="btn-danger w-full flex items-center justify-center gap-2 h-10"
            >
              <XCircle className="w-4 h-4" />
              Annuler la commande
            </button>
          )}
          </div>
          )}
        </div>
      </div>

      {showRefundModal && (
        <RefundModal
          order={order}
          currency={currency}
          refunds={refunds}
          onConfirm={handleRefund}
          onClose={() => setShowRefundModal(false)}
        />
      )}
    </>
  );
}
