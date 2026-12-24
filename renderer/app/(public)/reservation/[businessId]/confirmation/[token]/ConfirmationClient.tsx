'use client';

import { useState, useEffect, useCallback } from 'react';
import { useParams } from 'next/navigation';
import {
  CheckCircle2, BedDouble, Calendar, Users, MessageCircle,
  Loader2, AlertCircle, ArrowLeft, Hotel, Phone, Clock,
  Banknote, Hourglass, XCircle, Star, Wifi, Wind, Tv, Coffee, Car,
} from 'lucide-react';
import { getPublicReservation, type PublicReservationDetail } from '@services/supabase/hotel-public';
import { nightsBetween } from '@domain/hotel-stay';
import { formatCurrency } from '@/lib/utils';
import { normalizeWhatsAppPhone } from '@/lib/whatsapp-direct';

const ROOM_TYPE_LABELS: Record<string, string> = {
  simple:    'Chambre Simple',
  double:    'Chambre Double',
  twin:      'Lits Jumeaux',
  suite:     'Suite',
  familiale: 'Familiale',
};

const AMENITY_ICONS: Record<string, React.ReactNode> = {
  'WiFi':        <Wifi    className="w-3.5 h-3.5" />,
  'Climatiseur': <Wind    className="w-3.5 h-3.5" />,
  'TV':          <Tv      className="w-3.5 h-3.5" />,
  'Minibar':     <Coffee  className="w-3.5 h-3.5" />,
  'Parking':     <Car     className="w-3.5 h-3.5" />,
  'Piscine':     <Star    className="w-3.5 h-3.5" />,
};

function fmtDate(d: string) {
  return new Date(d + 'T12:00:00').toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
}

type Tone = 'wait' | 'ok' | 'ko';
const TONES: Record<Tone, { badge: string; circle: string; icon: React.ReactNode }> = {
  wait: { badge: 'bg-amber-50 border-amber-200 text-amber-700', circle: 'bg-amber-50 border-amber-100', icon: <Hourglass className="w-8 h-8 text-amber-600" /> },
  ok:   { badge: 'bg-green-50 border-green-200 text-green-700', circle: 'bg-green-50 border-green-100', icon: <CheckCircle2 className="w-8 h-8 text-green-600" /> },
  ko:   { badge: 'bg-red-50 border-red-200 text-red-600',       circle: 'bg-red-50 border-red-100',     icon: <XCircle className="w-8 h-8 text-red-600" /> },
};

const STATUS_CONFIG: Record<string, { label: string; tone: Tone; title: string; text: string }> = {
  requested:   { label: 'En attente',   tone: 'wait', title: 'Demande envoyée',         text: "L'hôtel doit encore la confirmer : la chambre n'est pas réservée avant sa réponse. Gardez cette page, sa réponse s'affichera ici." },
  expired:     { label: 'Sans réponse', tone: 'ko',   title: "L'hôtel n'a pas répondu",  text: "Votre jour d'arrivée est passé sans confirmation : la chambre n'a pas été réservée." },
  declined:    { label: 'Refusée',      tone: 'ko',   title: 'Demande refusée',         text: "L'hôtel ne peut pas vous recevoir à ces dates. Essayez d'autres dates ou contactez-le." },
  confirmed:   { label: 'Confirmée',    tone: 'ok',   title: 'Réservation confirmée !', text: 'Votre chambre est réservée. Montrez cette page à votre arrivée.' },
  checked_in:  { label: 'En cours',     tone: 'ok',   title: 'Bon séjour !',            text: 'Votre arrivée est enregistrée.' },
  checked_out: { label: 'Terminée',     tone: 'ok',   title: 'Séjour terminé',          text: 'Merci de votre visite.' },
  cancelled:   { label: 'Annulée',      tone: 'ko',   title: 'Réservation annulée',     text: "Cette réservation n'est plus valable. Contactez l'hôtel pour toute question." },
  no_show:     { label: 'Non présenté', tone: 'ko',   title: 'Réservation close',       text: "L'hôtel a indiqué que vous ne vous êtes pas présenté." },
};

export default function ReservationConfirmationPage() {
  const { businessId, token } = useParams<{ businessId: string; token: string }>();

  const [data,    setData]    = useState<PublicReservationDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error,   setError]   = useState<string | null>(null);

  const load = useCallback(() => {
    if (!token) return;
    getPublicReservation(token)
      .then((d) => {
        if (d) { setData(d); setError(null); }
        else setError("Réservation introuvable ou lien invalide.");
      })
      // Une coupure n'efface pas ce qui est déjà affiché
      .catch(() => setError("Connexion impossible. Vérifiez votre réseau : votre demande n'est pas perdue."))
      .finally(() => setLoading(false));
  }, [token]);

  // Réponse de l'hôtel : relue au retour sur la page et chaque minute tant qu'on l'attend
  const waiting = !data || (data.status === 'requested' && !data.expired);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    const refresh = () => { if (document.visibilityState === 'visible') load(); };
    document.addEventListener('visibilitychange', refresh);
    const timer = waiting ? setInterval(refresh, 60_000) : undefined;
    return () => { document.removeEventListener('visibilitychange', refresh); clearInterval(timer); };
  }, [load, waiting]);

  if (loading) {
    return (
      <div data-theme="light" className="min-h-screen bg-slate-50 flex items-center justify-center">
        <Loader2 className="w-10 h-10 animate-spin text-brand-600" />
      </div>
    );
  }

  if (!data) {
    return (
      <div data-theme="light" className="min-h-screen bg-slate-50 flex items-center justify-center p-6">
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-8 text-center max-w-sm w-full space-y-4">
          <AlertCircle className="w-12 h-12 text-status-error mx-auto" />
          <p className="font-semibold text-slate-800">{error}</p>
          <button onClick={load} className="block w-full py-3 rounded-xl border border-slate-200 text-slate-700 font-semibold text-sm">
            Réessayer
          </button>
          <a
            href={`/reservation/${businessId}`}
            className="block w-full py-3 rounded-xl bg-brand-600 text-white font-semibold text-sm text-center"
          >
            Retour à l'hôtel
          </a>
        </div>
      </div>
    );
  }

  const nights    = nightsBetween(data.check_in, data.check_out);
  const currency  = data.currency;
  const status    = STATUS_CONFIG[data.expired ? 'expired' : data.status] ?? STATUS_CONFIG['requested'];
  const tone      = TONES[status.tone];
  const upcoming  = !data.expired && (data.status === 'requested' || data.status === 'confirmed' || data.status === 'checked_in');
  const balance   = Math.max(0, data.total - data.paid_amount);
  const shortId   = data.id.slice(0, 8).toUpperCase();

  return (
    <div data-theme="light" className="min-h-screen bg-slate-50 pb-16">

      {/* Header */}
      <header className="bg-white border-b border-slate-100 shadow-sm sticky top-0 z-10">
        <div className="max-w-lg mx-auto px-4 py-4 flex items-center gap-3">
          <a
            href={`/reservation/${businessId}`}
            className="p-2 rounded-full hover:bg-slate-100 transition-colors"
          >
            <ArrowLeft className="w-5 h-5 text-content-muted" />
          </a>
          <div className="flex items-center gap-2">
            {data.logo_url ? (
              <img src={data.logo_url} alt={data.business_name} className="w-8 h-8 rounded-lg object-cover" />
            ) : (
              <div className="w-8 h-8 rounded-lg bg-brand-600 flex items-center justify-center">
                <Hotel className="w-4 h-4 text-content-primary" />
              </div>
            )}
            <h1 className="font-bold text-slate-900">{data.business_name}</h1>
          </div>
        </div>
      </header>

      <main className="max-w-lg mx-auto px-4 py-6 space-y-4">

        {/* Statut */}
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-6 text-center space-y-3">
          <div className={`w-16 h-16 rounded-full flex items-center justify-center mx-auto border-4 ${tone.circle}`}>
            {tone.icon}
          </div>
          <div>
            <h2 className="font-black text-xl text-slate-900">{status.title}</h2>
            <p className="text-content-muted text-sm mt-1">
              {status.text}
            </p>
          </div>
          <div className="flex items-center justify-center gap-3">
            <div className="inline-flex items-center gap-2 bg-slate-50 border border-slate-200 rounded-xl px-4 py-2">
              <BedDouble className="w-4 h-4 text-content-secondary" />
              <span className="font-mono font-bold text-slate-800 text-sm">#{shortId}</span>
            </div>
            <span className={`inline-flex px-3 py-1.5 rounded-xl text-xs font-bold border ${tone.badge}`}>
              {status.label}
            </span>
          </div>
        </div>

        {/* Détail séjour */}
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-4">
          <h3 className="font-semibold text-slate-700 flex items-center gap-2 text-sm">
            <Calendar className="w-4 h-4 text-brand-500" />
            Détail du séjour
          </h3>

          {/* Chambre */}
          <div className="flex items-center gap-3 p-3 bg-slate-50 rounded-xl">
            <div className="w-10 h-10 bg-brand-100 rounded-xl flex items-center justify-center shrink-0">
              <BedDouble className="w-5 h-5 text-brand-600" />
            </div>
            <div className="flex-1 min-w-0">
              <p className="font-bold text-slate-800">Chambre {data.room_number}</p>
              <p className="text-xs text-content-muted">
                {ROOM_TYPE_LABELS[data.room_type] ?? data.room_type}
                {data.room_floor ? ` · Étage ${data.room_floor}` : ''}
              </p>
            </div>
            <p className="font-black text-brand-600 text-lg shrink-0">
              {formatCurrency(data.total, currency)}
            </p>
          </div>

          {/* Dates */}
          <div className="grid grid-cols-2 gap-3">
            <div className="p-3 bg-green-50 rounded-xl border border-green-100">
              <p className="text-xs font-semibold text-green-600 mb-0.5">Arrivée</p>
              <p className="font-bold text-slate-800 text-sm leading-snug">{fmtDate(data.check_in)}</p>
              <p className="text-xs text-content-muted mt-0.5">Check-in à partir de 14h</p>
            </div>
            <div className="p-3 bg-red-50 rounded-xl border border-red-100">
              <p className="text-xs font-semibold text-status-error mb-0.5">Départ</p>
              <p className="font-bold text-slate-800 text-sm leading-snug">{fmtDate(data.check_out)}</p>
              <p className="text-xs text-content-muted mt-0.5">Check-out avant 12h</p>
            </div>
          </div>

          <div className="flex items-center justify-between text-sm px-1">
            <span className="text-content-muted flex items-center gap-1.5">
              <Clock className="w-4 h-4" />
              {nights} nuit{nights > 1 ? 's' : ''}
            </span>
            <span className="text-content-muted flex items-center gap-1.5">
              <Users className="w-4 h-4" />
              {data.num_guests} personne{data.num_guests > 1 ? 's' : ''}
            </span>
            <span className="text-content-muted flex items-center gap-1.5">
              <Banknote className="w-4 h-4" />
              {Number(data.total_room) === nights * Number(data.price_per_night)
                ? `${formatCurrency(data.price_per_night, currency)}/nuit`
                : 'Tarif week-end compris'}
            </span>
          </div>

          {/* Équipements */}
          {data.room_amenities?.length > 0 && (
            <div className="pt-1">
              <p className="text-xs font-semibold text-content-muted mb-2">Équipements inclus</p>
              <div className="flex flex-wrap gap-1.5">
                {data.room_amenities.map((a) => (
                  <span key={a} className="flex items-center gap-1 text-xs text-content-muted bg-slate-50 border border-slate-100 px-2 py-0.5 rounded-full">
                    {AMENITY_ICONS[a] ?? <Star className="w-3 h-3" />}
                    {a}
                  </span>
                ))}
              </div>
            </div>
          )}
        </div>

        {/* Infos voyageur */}
        <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 space-y-3">
          <h3 className="font-semibold text-slate-700 text-sm">Vos informations</h3>
          <div className="grid grid-cols-2 gap-3 text-sm">
            <div>
              <p className="text-xs text-content-secondary">Nom</p>
              <p className="font-semibold text-slate-800">{data.guest_name}</p>
            </div>
            <div>
              <p className="text-xs text-content-secondary">Téléphone</p>
              <p className="font-semibold text-slate-800">{data.guest_phone ?? '—'}</p>
            </div>
          </div>
          {data.notes && (
            <div className="pt-2 border-t border-slate-100">
              <p className="text-xs text-content-secondary">Demandes spéciales</p>
              <p className="text-sm text-slate-700 mt-0.5">{data.notes}</p>
            </div>
          )}
        </div>

        {/* Paiement */}
        {upcoming && balance > 0 && (
        <div className="bg-amber-50 rounded-2xl border border-amber-100 p-5 flex items-start gap-3">
          <Banknote className="w-6 h-6 text-status-warning shrink-0" />
          <div>
            <p className="font-semibold text-amber-800 text-sm">Paiement</p>
            <p className="text-xs text-amber-700 mt-0.5">
              {data.status === 'requested' ? 'Rien à payer avant la réponse de l\'hôtel. Total du séjour : ' : 'Reste à régler à l\'hôtel : '}
              <strong>{formatCurrency(balance, currency)}</strong>
            </p>
            {data.deposit_info && <p className="text-xs text-amber-700 mt-1.5 whitespace-pre-line">{data.deposit_info}</p>}
            {data.cancellation_policy && <p className="text-xs text-amber-700 mt-1.5 whitespace-pre-line">{data.cancellation_policy}</p>}
          </div>
        </div>
        )}

        {/* Contact hôtel */}
        {data.business_phone && (
          <div className="bg-white rounded-2xl shadow-sm border border-slate-100 p-5 flex items-center justify-between gap-4">
            <div>
              <p className="font-semibold text-slate-800 text-sm">Une question ?</p>
              <p className="text-xs text-content-secondary mt-0.5">Contactez {data.business_name}</p>
            </div>
            <a
              href={`https://wa.me/${normalizeWhatsAppPhone(data.business_phone)}?text=${encodeURIComponent(`Bonjour, je vous écris au sujet de ma ${data.status === 'requested' ? 'demande de réservation' : 'réservation'} #${shortId} (${data.guest_name}).`)}`}
              target="_blank"
              rel="noopener noreferrer"
              className="flex items-center gap-2 bg-green-600 hover:bg-green-500 text-white px-4 py-2.5 rounded-xl text-sm font-semibold transition-colors shrink-0"
            >
              <MessageCircle className="w-4 h-4" />
              WhatsApp
            </a>
          </div>
        )}

        <a
          href={`/reservation/${businessId}`}
          className="block w-full text-center py-3.5 rounded-xl border-2 border-slate-200 text-content-muted font-semibold text-sm hover:border-brand-400 hover:text-brand-600 transition-colors"
        >
          ← Retour à l'hôtel
        </a>

        <p className="text-center text-xs text-content-muted pb-4">
          Réservation #{shortId} · {new Date(data.created_at).toLocaleDateString('fr-FR', { day: 'numeric', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit' })}
        </p>
      </main>
    </div>
  );
}
