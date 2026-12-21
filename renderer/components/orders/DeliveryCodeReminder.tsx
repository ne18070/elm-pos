'use client';

import { createPortal } from 'react-dom';
import { MessageCircle } from 'lucide-react';
import { Button } from '@/components/ui';
import { Modal } from '@/components/ui/Modal';
import { departureMessage } from '@/lib/delivery-share';
import { isDeliveryFeeToSet } from '@/lib/order-delivery';
import { getRemainingAmount } from '@/lib/order-payment';
import { triggerWhatsAppShare } from '@/lib/whatsapp-direct';
import type { Order } from '@pos-types';

/** Seules les commandes de la boutique en ligne ont un code (migration 213) */
export function canRemindDeliveryCode(order: Order): boolean {
  return order.source === 'boutique' && (order.customer_phone ?? '').replace(/\D/g, '').length >= 7;
}

/**
 * Livraison démarrée : propose de rappeler au client son code de livraison par WhatsApp.
 * Le code n'est jamais montré ici : c'est la preuve que le client a reçu sa commande.
 */
export function DeliveryCodeReminder({ order, shopName, currency, onClose }: {
  order: Order;
  shopName: string;
  currency?: string;
  onClose: () => void;
}) {
  function send() {
    triggerWhatsAppShare(order.customer_phone,
      departureMessage(order, shopName, isDeliveryFeeToSet(order) ? 0 : getRemainingAmount(order), currency));
    onClose();
  }
  return createPortal(
    <Modal size="sm" title="Rappeler son code au client ?" onClose={onClose}>
      <div className="space-y-4">
        <p className="text-sm text-content-secondary">
          Le client donne son code de livraison une fois la commande en main. S&apos;il a l&apos;appli, il le reçoit
          en notification. Sinon, dites-lui par WhatsApp où le trouver.
        </p>
        <Button className="w-full h-12" onClick={send}>
          <MessageCircle className="w-4 h-4" />
          Rappeler par WhatsApp
        </Button>
        <Button variant="ghost" className="w-full h-11" onClick={onClose}>Pas maintenant</Button>
      </div>
    </Modal>,
    document.body,
  );
}
