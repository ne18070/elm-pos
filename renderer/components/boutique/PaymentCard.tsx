import { Banknote, CreditCard, MessageCircle } from 'lucide-react';
import { formatCurrency } from '@/lib/utils';

export interface OrderToPay {
  total: number;
  isDelivery: boolean;
  payment?: 'cash' | 'mobile_money' | 'lien_paiement' | null;
  /** Son livreur : la boutique ne lui confie la commande qu'une fois payée */
  ownLivreur: boolean;
  /** Frais de livraison encore à fixer : ils s'ajouteront au montant */
  feePending: boolean;
}

/** Quand régler — mêmes titres que l'appli (`PaymentMethod.title`, buyer_app/lib/models/boutique.dart) */
function title({ isDelivery, payment, ownLivreur }: OrderToPay): string {
  if (isDelivery && ownLivreur) return 'À régler avant la livraison';
  if (payment === 'lien_paiement') return 'À régler avec le lien de paiement';
  return isDelivery ? 'À régler à la livraison' : 'À régler en boutique';
}

function hint({ isDelivery, payment, ownLivreur, feePending }: OrderToPay): string {
  if (isDelivery && ownLivreur) {
    return payment === 'lien_paiement'
      ? 'Vous recevrez un lien de paiement sur votre WhatsApp. Réglez-le avant la livraison : la boutique confie la commande à votre livreur une fois payée.'
      : 'Réglez la boutique par Mobile Money (Wave, Orange Money…) avant la livraison : elle confie la commande à votre livreur une fois payée. Contactez-la pour savoir où envoyer le paiement.';
  }
  if (payment === 'lien_paiement') {
    return 'Vous recevrez un lien de paiement sécurisé sur votre numéro WhatsApp très prochainement.';
  }
  const mobile = payment === 'mobile_money';
  if (isDelivery && feePending) {
    return `Vous réglerez ${mobile ? 'par Mobile Money (Wave, Orange Money…)' : 'en espèces'} à la livraison. La boutique vous communiquera le montant exact avec les frais de livraison.`;
  }
  if (mobile) return `Préparez votre Mobile Money (Wave, Orange Money…) pour régler ${isDelivery ? 'à la livraison' : 'en boutique'}.`;
  return isDelivery
    ? 'Préparez le montant exact en espèces pour régler à la remise de votre commande.'
    : 'Rendez-vous en boutique et réglez en espèces lors du retrait.';
}

/** Quand, combien et comment régler : la suite que le client doit connaître */
export function PaymentCard({ order, currency }: { order: OrderToPay; currency: string }) {
  const Icon = order.payment === 'lien_paiement' ? MessageCircle : order.payment === 'mobile_money' ? CreditCard : Banknote;
  return (
    <section className="rounded-2xl bg-[#23396B] text-white p-5">
      <h3 className="flex items-center gap-2 font-semibold text-sm">
        <Icon className="w-5 h-5 shrink-0" />
        {title(order)}
      </h3>
      <p className="mt-1 text-2xl font-black tabular-nums">
        {formatCurrency(order.total, currency)}{order.feePending ? ' + livraison' : ''}
      </p>
      <p className="mt-2 text-sm">{hint(order)}</p>
    </section>
  );
}
