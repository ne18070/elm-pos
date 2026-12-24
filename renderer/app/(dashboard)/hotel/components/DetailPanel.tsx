'use client';

import { X, Check, Phone, Calendar, BadgeCheck, AlertCircle, LogIn, LogOut, Plus, Printer, Pencil, UserX, Globe, MessageCircle, Receipt, Users } from 'lucide-react';
import { cn } from '@/lib/utils';
import { generateHotelInvoice, generateHotelDepositReceipt, printHtml } from '@/lib/invoice-templates';
import { triggerWhatsAppShare } from '@/lib/whatsapp-direct';
import type { HotelReservation, HotelService } from '@services/supabase/hotel';
import { nightsBetween, awaitsAnswer, isRequestExpired } from '@services/supabase/hotel';
import { Button } from '@/components/ui';
import type { Business } from '@pos-types';
import { useCan } from '@/hooks/usePermission';
import { PayMethod, fmt, fmtMoney, todayStr, reservationStyle, reservationLabel, answerMessage, sourceLabel, sourceBadgeStyle } from './hotel-helpers';

interface SvcForm { label: string; amount: string; service_date: string }

interface Props {
  reservation:       HotelReservation;
  services:          HotelService[];
  servicesLoading:   boolean;
  checkoutPaid:      string;
  checkoutMethod:    PayMethod;
  payForm:           { amount: string; method: PayMethod };
  svcForm:           SvcForm;
  savingPay:         boolean;
  saving:            boolean;
  isManagerOrAbove:  boolean;
  currency:          string;
  business:          Business | null;
  onClose:           () => void;
  setCheckoutPaid:   (v: string) => void;
  setCheckoutMethod: (v: PayMethod) => void;
  setPayForm:        (f: { amount: string; method: PayMethod }) => void;
  setSvcForm:        (f: SvcForm) => void;
  /** Réponse à une demande en ligne en cours d'envoi */
  answering:         'accept' | 'decline' | null;
  onAnswer:          (res: HotelReservation, accept: boolean) => void;
  onCheckIn:         (res: HotelReservation) => void;
  onCheckOut:        (res: HotelReservation) => void;
  onCancel:          (res: HotelReservation) => void;
  onNoShow:          (res: HotelReservation) => void;
  onEdit:            (res: HotelReservation) => void;
  onAddPayment:      (res: HotelReservation) => void;
  onAddService:      (reservationId: string) => void;
  onDeleteService:   (svc: HotelService, reservationId: string) => void;
}

export function DetailPanel({
  reservation, services, servicesLoading,
  checkoutPaid, checkoutMethod, payForm, svcForm,
  savingPay, saving, isManagerOrAbove, currency, business,
  onClose, setCheckoutPaid, setCheckoutMethod, setPayForm, setSvcForm,
  answering, onAnswer, onCheckIn, onCheckOut, onCancel, onNoShow, onEdit, onAddPayment, onAddService, onDeleteService,
}: Props) {
  const can = useCan();
  const res     = reservation;
  const nights  = nightsBetween(res.check_in, res.check_out);
  const balance = Math.max(0, res.total - res.paid_amount);
  const canUpdate = res.status === 'confirmed' || res.status === 'checked_in';
  const toAnswer = awaitsAnswer(res, todayStr());
  const expired  = isRequestExpired(res, todayStr());
  const owes     = canUpdate || res.status === 'checked_out';

  return (
    <div className="absolute inset-y-0 right-0 w-full max-w-[440px] bg-surface-card border-l border-surface-border shadow-2xl flex flex-col z-40">
      <div className="flex items-center justify-between px-5 py-4 border-b border-surface-border">
        <div className="flex items-center gap-2 min-w-0">
          <span className={cn('text-xs px-2 py-0.5 rounded-full font-medium shrink-0', reservationStyle(res))}>
            {reservationLabel(res)}
          </span>
          <h3 className="font-semibold text-content-primary truncate">Chambre {res.room?.number}</h3>
          {res.source === 'public' && (
            <span className={cn('text-xs px-2 py-0.5 rounded-full font-medium shrink-0 flex items-center gap-1', sourceBadgeStyle(res.source))}>
              <Globe className="w-3 h-3" />{sourceLabel(res.source)}
            </span>
          )}
        </div>
        <div className="flex items-center gap-1 shrink-0">
          {(canUpdate || toAnswer) && isManagerOrAbove && (
            <button
              title="Modifier la réservation"
              onClick={() => onEdit(res)}
              className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover"
            >
              <Pencil className="w-4 h-4" />
            </button>
          )}
          {res.guest?.phone && (
            <button
              title="Envoyer par WhatsApp"
              onClick={() => {
                if (!business) return;
                const msg = [
                  `*Réservation — ${business.name}*`,
                  `Client : ${res.guest?.full_name}`,
                  `Chambre : ${res.room?.number}`,
                  `Arrivée : ${fmt(res.check_in)}`,
                  `Départ : ${fmt(res.check_out)}`,
                  `Total : ${fmtMoney(res.total, currency)}`,
                  res.paid_amount > 0 ? `Payé : ${fmtMoney(res.paid_amount, currency)}` : '',
                  balance > 0 ? `Reste : ${fmtMoney(balance, currency)}` : '✅ Soldé',
                ].filter(Boolean).join('\n');
                triggerWhatsAppShare(res.guest?.phone, msg);
              }}
              className="p-1.5 rounded-lg text-green-500 hover:text-green-700 dark:hover:text-green-400 hover:bg-surface-hover"
            >
              <MessageCircle className="w-4 h-4" />
            </button>
          )}
          {res.paid_amount > 0 && (
            <button
              title="Imprimer reçu d'acompte"
              onClick={() => {
                if (!business) return;
                const html = generateHotelDepositReceipt(res, business);
                printHtml(html);
              }}
              className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover"
            >
              <Receipt className="w-4 h-4" />
            </button>
          )}
          <button
            title="Imprimer la facture finale"
            disabled={servicesLoading}
            onClick={() => {
              if (!business) return;
              const html = generateHotelInvoice(res, services, business);
              printHtml(html);
            }}
            className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover disabled:opacity-40"
          >
            <Printer className="w-4 h-4" />
          </button>
          <button onClick={onClose} className="p-1.5 rounded-lg text-content-secondary hover:text-content-primary hover:bg-surface-hover">
            <X className="w-4 h-4" />
          </button>
        </div>
      </div>

      <div className="flex-1 overflow-y-auto p-5 space-y-5">
        {toAnswer && (
          <div className="rounded-xl border border-status-warning/40 bg-badge-warning p-3 text-sm text-status-warning">
            <p className="font-semibold">Demande faite en ligne</p>
            <p className="text-xs mt-0.5">
              La chambre reste libre tant que vous n&apos;avez pas confirmé. Appelez le client si vous demandez un acompte.
            </p>
          </div>
        )}
        {expired && (
          <p className="rounded-xl border border-surface-border bg-surface-input p-3 text-xs text-content-secondary">
            Le jour d&apos;arrivée est passé sans réponse : cette demande ne peut plus être confirmée.
          </p>
        )}

        {/* Client */}
        <div className="flex items-start gap-3">
          <div className="w-10 h-10 rounded-full bg-surface-input flex items-center justify-center shrink-0 text-sm font-bold text-content-brand">
            {res.guest?.full_name?.charAt(0).toUpperCase() || '?'}
          </div>
          <div>
            <p className="text-sm font-semibold text-content-primary">{res.guest?.full_name}</p>
            {res.guest?.phone && <p className="text-xs text-content-secondary flex items-center gap-1"><Phone className="w-3 h-3" />{res.guest.phone}</p>}
            {res.guest?.nationality && <p className="text-xs text-content-primary">{res.guest.nationality}</p>}
            {res.guest?.id_number && (
              <p className="text-xs text-content-primary flex items-center gap-1"><BadgeCheck className="w-3 h-3" />{res.guest.id_type} {res.guest.id_number}</p>
            )}
          </div>
        </div>

        {/* Séjour */}
        <div className="card p-4 space-y-2">
          <div className="flex items-center justify-between text-sm">
            <span className="text-content-secondary flex items-center gap-1.5"><Calendar className="w-3.5 h-3.5" />Arrivée</span>
            <span className="font-medium text-content-primary">{fmt(res.check_in)}</span>
          </div>
          <div className="flex items-center justify-between text-sm">
            <span className="text-content-secondary flex items-center gap-1.5"><Calendar className="w-3.5 h-3.5" />Départ</span>
            <span className="font-medium text-content-primary">{fmt(res.check_out)}</span>
          </div>
          <div className="flex items-center justify-between text-sm">
            <span className="text-content-secondary flex items-center gap-1.5"><Users className="w-3.5 h-3.5" />Personnes</span>
            <span className="font-medium text-content-primary">{res.num_guests}</span>
          </div>
          <div className="flex items-center justify-between text-sm border-t border-surface-border pt-2">
            <span className="text-content-secondary">{nights} nuit{nights > 1 ? 's' : ''}{res.total_room === nights * res.price_per_night ? ` — ${fmtMoney(res.price_per_night, currency)}` : ' · tarif week-end compris'}</span>
            <span className="font-semibold text-content-primary">{fmtMoney(res.total_room, currency)}</span>
          </div>
        </div>

        {res.notes && (
          <div className="card p-4">
            <p className="text-xs text-content-secondary">{res.source === 'public' ? 'Demande du client' : 'Notes'}</p>
            <p className="text-sm text-content-primary whitespace-pre-line mt-0.5">{res.notes}</p>
          </div>
        )}

        {/* Prestations */}
        <div className={cn((toAnswer || expired || res.status === 'declined') && 'hidden')}>
          <p className="text-xs font-semibold text-content-secondary uppercase tracking-wide mb-2">Prestations</p>
          {servicesLoading && <p className="text-xs text-content-muted py-2">Chargement…</p>}
          {!servicesLoading && services.length === 0 && <p className="text-xs text-content-primary py-2">Aucune prestation</p>}
          {services.map((svc) => (
            <div key={svc.id} className="flex items-center justify-between py-1.5 border-b border-surface-border last:border-0">
              <div>
                <p className="text-sm text-content-primary">{svc.label}</p>
                <p className="text-xs text-content-primary">{fmt(svc.service_date)}</p>
              </div>
              <div className="flex items-center gap-2">
                <span className="text-sm font-medium text-content-primary">{fmtMoney(svc.amount, currency)}</span>
                {canUpdate && can('manage_reservations') && (
                  <button onClick={() => onDeleteService(svc, res.id)} className="p-1 text-content-primary hover:text-status-error">
                    <X className="w-3.5 h-3.5" />
                  </button>
                )}
              </div>
            </div>
          ))}
          {canUpdate && can('manage_reservations') && (
            <div className="flex gap-2 mt-2">
              <input
                className="input flex-1 h-8 text-sm"
                placeholder="Prestation…"
                value={svcForm.label}
                onChange={(e) => setSvcForm({ ...svcForm, label: e.target.value })}
              />
              <input
                className="input w-24 h-8 text-sm"
                type="number"
                placeholder="Montant"
                value={svcForm.amount}
                onChange={(e) => setSvcForm({ ...svcForm, amount: e.target.value })}
              />
              <button
                onClick={() => onAddService(res.id)}
                disabled={saving || !svcForm.label.trim() || !svcForm.amount}
                className="btn-primary h-8 px-3 text-sm flex items-center gap-1 shrink-0"
              >
                <Plus className="w-3.5 h-3.5" />
              </button>
            </div>
          )}
        </div>

        {/* Totaux */}
        <div className="card p-4 space-y-1.5">
          <div className="flex justify-between text-sm text-content-secondary">
            <span>Chambre</span><span>{fmtMoney(res.total_room, currency)}</span>
          </div>
          {res.total_services > 0 && (
            <div className="flex justify-between text-sm text-content-secondary">
              <span>Prestations</span><span>{fmtMoney(res.total_services, currency)}</span>
            </div>
          )}
          <div className="flex justify-between text-base font-bold text-content-primary border-t border-surface-border pt-2">
            <span>Total</span><span>{fmtMoney(res.total, currency)}</span>
          </div>
          {res.paid_amount > 0 && (
            <div className="flex justify-between text-sm text-status-success">
              <span>Payé</span><span>{fmtMoney(res.paid_amount, currency)}</span>
            </div>
          )}
          {balance > 0 && owes && (
            <div className="flex justify-between text-sm text-status-warning">
              <span>Reste à payer</span><span>{fmtMoney(balance, currency)}</span>
            </div>
          )}
        </div>

        {/* Encaissement partiel */}
        {canUpdate && balance > 0 && can('view_financials') && (
          <div>
            <p className="text-xs font-semibold text-content-secondary uppercase tracking-wide mb-2">Encaisser un acompte</p>
            <div className="flex gap-2">
              <input
                className="input flex-1 h-9 text-sm"
                type="number"
                min={0}
                max={balance}
                placeholder={`Reste: ${fmtMoney(balance, currency)}`}
                value={payForm.amount}
                onChange={(e) => setPayForm({ ...payForm, amount: e.target.value })}
              />
              <select className="input w-28 h-9 text-sm" value={payForm.method} onChange={(e) => setPayForm({ ...payForm, method: e.target.value as PayMethod })}>
                <option value="cash">Espèces</option>
                <option value="card">Carte</option>
                <option value="mobile_money">Mobile</option>
              </select>
              <button
                onClick={() => onAddPayment(res)}
                disabled={savingPay || !payForm.amount}
                className="btn-primary h-9 px-3 text-sm flex items-center gap-1 shrink-0"
              >
                <Check className="w-3.5 h-3.5" />
              </button>
            </div>
          </div>
        )}

        {/* Montant check-out */}
        {res.status === 'checked_in' && can('hotel_checkout') && (
          <div>
            <label className="label">Montant à encaisser au check-out</label>
            <div className="flex gap-2">
              <input
                className="input flex-1"
                type="number"
                min={0}
                placeholder={balance > 0 ? `Reste: ${fmtMoney(balance, currency)}` : '0'}
                value={checkoutPaid}
                onChange={(e) => setCheckoutPaid(e.target.value)}
              />
              <select className="input w-32" value={checkoutMethod} onChange={(e) => setCheckoutMethod(e.target.value as PayMethod)}>
                <option value="cash">Espèces</option>
                <option value="card">Carte</option>
                <option value="mobile_money">Mobile</option>
              </select>
            </div>
          </div>
        )}
      </div>

      <div className="px-5 py-4 border-t border-surface-border space-y-2 empty:hidden">
        {toAnswer && can('manage_reservations') && (
          <>
            <Button className="w-full" loading={answering === 'accept'} disabled={!!answering} onClick={() => onAnswer(res, true)}>
              <Check className="w-4 h-4" /> Confirmer la réservation
            </Button>
            <Button variant="danger" className="w-full" loading={answering === 'decline'} disabled={!!answering} onClick={() => onAnswer(res, false)}>
              Refuser la demande
            </Button>
          </>
        )}
        {res.source === 'public' && (res.status === 'confirmed' || res.status === 'declined') && res.guest?.phone && business && (
          <button
            onClick={() => triggerWhatsAppShare(res.guest?.phone, answerMessage(res, business.name, currency))}
            className="w-full h-11 rounded-xl bg-green-600 hover:bg-green-700 text-white text-sm font-medium flex items-center justify-center gap-2 transition-colors"
          >
            <MessageCircle className="w-4 h-4" /> Donner la réponse par WhatsApp
          </button>
        )}
        {res.status === 'confirmed' && can('hotel_checkin') && (
          <button
            onClick={() => onCheckIn(res)}
            className="w-full h-10 rounded-xl bg-green-700 hover:bg-green-600 text-content-primary text-sm font-medium flex items-center justify-center gap-2 transition-colors"
          >
            <LogIn className="w-4 h-4" /> Check-in
          </button>
        )}
        {res.status === 'checked_in' && can('hotel_checkout') && (
          <button
            onClick={() => onCheckOut(res)}
            className="w-full h-10 rounded-xl bg-brand-600 hover:bg-brand-500 text-content-primary text-sm font-medium flex items-center justify-center gap-2 transition-colors"
          >
            <LogOut className="w-4 h-4" /> Check-out &amp; encaisser
          </button>
        )}
        {res.status === 'confirmed' && can('hotel_cancel_res') && (
          <button
            onClick={() => onNoShow(res)}
            className="w-full h-9 rounded-xl border border-status-warning text-status-warning hover:bg-badge-warning text-sm flex items-center justify-center gap-2 transition-colors"
          >
            <UserX className="w-4 h-4" /> Marquer No-show
          </button>
        )}
        {can('hotel_cancel_res') && (res.status === 'confirmed' || res.status === 'checked_in') && (
          <button
            onClick={() => onCancel(res)}
            className="w-full h-9 rounded-xl border border-status-error text-status-error hover:bg-badge-error text-sm flex items-center justify-center gap-2 transition-colors"
          >
            <AlertCircle className="w-4 h-4" /> Annuler la réservation
          </button>
        )}
      </div>
    </div>
  );
}
