'use client';

import { useNotificationStore } from '@/store/notifications';
import { useState, useEffect } from 'react';
import {
  Store, Utensils, Car, Gavel, Hotel, LayoutGrid, Wrench,
  ChevronRight, CheckCircle2, Loader2, GraduationCap, UsersRound
} from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { trackEvent } from '@/lib/analytics';
import { getDefaultRoute } from '@/lib/getDefaultRoute';
import { businessRequestId, clearBusinessRequest } from '@/lib/business-request';
import { useAuthStore } from '@/store/auth';
import { createBusinessWithTrial, switchBusiness } from '@services/supabase/business';

const SECTORS = [
  {
    id:    'boutique',
    label: 'Boutique / Retail',
    desc:  'Caisse, stock, catégories',
    icon:  Store,
    color: 'text-status-info',
    bg:    'bg-badge-info',
  },
  {
    id:    'restaurant',
    label: 'Restaurant / Café',
    desc:  'Tables, menu du jour, caisse',
    icon:  Utensils,
    color: 'text-status-warning',
    bg:    'bg-badge-warning',
  },
  {
    id:    'services',
    label: 'Services / Atelier',
    desc:  'Garage, salon, réparation : prestations, rendez-vous',
    icon:  Wrench,
    color: 'text-status-warning',
    bg:    'bg-badge-warning',
  },
  {
    id:    'location',
    label: 'Location Véhicules',
    desc:  'Flotte, contrats, clients',
    icon:  Car,
    color: 'text-status-success',
    bg:    'bg-badge-success',
  },
  {
    id:    'juridique',
    label: 'Cabinet Juridique',
    desc:  'Dossiers, honoraires, clients',
    icon:  Gavel,
    color: 'text-status-info',
    bg:    'bg-badge-info',
  },
  {
    id:    'hotel',
    label: 'Hôtel / Hébergement',
    desc:  'Chambres, réservations, check-in',
    icon:  Hotel,
    color: 'text-status-info',
    bg:    'bg-badge-info',
  },
  {
    id:    'education',
    label: 'Éducation / École',
    desc:  'Élèves, classes, scolarité, notes',
    icon:  GraduationCap,
    color: 'text-status-info',
    bg:    'bg-badge-info',
  },
  {
    id:    'rh',
    label: 'RH / SIRH uniquement',
    desc:  'Employés, présences, paie, congés — sans caisse',
    icon:  UsersRound,
    color: 'text-status-success',
    bg:    'bg-badge-success',
  },
  {
    id:    'autre',
    label: 'Autre activité',
    desc:  'Configuration personnalisée',
    icon:  LayoutGrid,
    color: 'text-content-secondary',
    bg:    'bg-surface-input',
  },
];

export default function OnboardingPage() {
  const [step,         setStep]        = useState<'sector' | 'loading' | 'success'>('sector');
  const [progress,     setProgress]    = useState(0);
  const [loadingText,  setLoadingText] = useState('Configuration...');
  // Métier choisi sur la landing (« Vous êtes… », gardé par /signup) : mis en
  // tête et signalé — la création reste un choix explicite de l'utilisateur.
  const [preferred,    setPreferred]   = useState<string | null>(null);

  useEffect(() => { trackEvent('onboarding_started'); }, []);

  // Inscription faite dans l'app ELM Boutique : nom et activité sont dans le compte
  // (métadonnées), pas dans le localStorage de ce navigateur
  const [appSignup, setAppSignup] = useState<{ name: string | null; sector: string | null } | null>(null);

  useEffect(() => {
    try {
      const sector = localStorage.getItem('temp_sector');
      if (sector && SECTORS.some((s) => s.id === sector)) setPreferred(sector);
    } catch { /* navigation privée */ }
    supabase.auth.getUser().then(({ data }) => {
      const meta = data.user?.user_metadata ?? {};
      if (meta.signup_source !== 'app') return;
      const sector = typeof meta.business_sector === 'string' ? meta.business_sector : null;
      setAppSignup({
        name: typeof meta.business_name === 'string' && meta.business_name.trim() ? meta.business_name.trim() : null,
        sector,
      });
      if (sector && SECTORS.some((s) => s.id === sector)) setPreferred(sector);
    }).catch(() => {});
  }, []);

  const sectors = preferred
    ? [...SECTORS.filter((s) => s.id === preferred), ...SECTORS.filter((s) => s.id !== preferred)]
    : SECTORS;

  async function handleSelectSector(sectorId: string) {
    const bizName = localStorage.getItem('temp_biz_name') || appSignup?.name || 'Mon Commerce';
    setStep('loading');
    setProgress(10);

    try {
      trackEvent('sector_selected', { sector: sectorId });

      const { data: { session } } = await supabase.auth.getSession();
      const userId = session?.user?.id;
      if (!userId) throw new Error('Session expirée');

      // Création, essai gratuit et email de bienvenue en une transaction (migration 256).
      // L'identifiant reste dans ce navigateur jusqu'au succès : un nouvel essai après une
      // coupure retrouve l'établissement déjà créé au lieu d'en créer un second.
      setLoadingText('Création de votre environnement…');
      const bizId = await createBusinessWithTrial(bizName, sectorId, businessRequestId(userId));
      trackEvent('trial_started', { bizId, sector: sectorId });
      setProgress(60);

      setLoadingText('Personnalisation de votre espace…');
      // Pas de données de démonstration pour un compte venu de l'app (comme l'app elle-même) :
      // l'établissement est listé dans l'annuaire public, rien de fictif ne doit y apparaître.
      // Sans effet si l'établissement en a déjà (nouvel essai).
      if (!appSignup) {
        const { error: seedError } = await supabase.rpc('seed_demo_data', { p_biz_id: bizId, p_sector: sectorId });
        if (seedError) console.warn('[Onboarding] Données de démonstration non créées :', seedError.message);
      }

      // L'établissement existe avec son essai : la prochaine création sera une autre
      clearBusinessRequest(userId);
      trackEvent('provisioning_success', { bizId, sector: sectorId });
      setProgress(100);

      // Transition vers le succès
      setStep('success');
      setLoadingText('Tout est prêt !');
      localStorage.removeItem('temp_biz_name');
      localStorage.removeItem('temp_sector');
      // Le jeton se rafraîchit de lui-même : un échec ici n'annule pas la création
      await supabase.auth.refreshSession().catch(() => {});

      const { data: business }: any = await supabase
        .from('businesses')
        .select('*')
        .eq('id', bizId)
        .single();

      // Boutique de CET appareil (onglet + session, migration 259) : le rechargement
      // ci-dessous l'ouvre, même si le navigateur gardait une autre boutique
      if (business) useAuthStore.getState().setBusiness(business);
      await switchBusiness(bizId).catch(() => {});

      const route = getDefaultRoute('owner', business);

      // Navigation "dure" (pas router.push) : AuthProvider ne réagit qu'au montage/
      // focus/onAuthStateChange, pas à une navigation client-side. Sans reload complet,
      // le business/l'abonnement fraîchement créés restent absents du store (celui-ci a
      // été peuplé au signup, avant la création), et le dashboard layout nous renvoie
      // vers /billing en boucle en le croyant "sans abonnement".
      setTimeout(() => {
        window.location.href = `${route}?first_visit=true`;
      }, 1500);

    } catch (err: any) {
      console.error('[Onboarding]', err);
      trackEvent('provisioning_failed', { error: err.message, sector: sectorId });
      useNotificationStore.getState().error('Une erreur est survenue. Veuillez réessayer ou contacter le support.');
      setStep('sector');
      setProgress(0);
    }
  }

  /* ── Success ────────────────────────────────────────────────── */
  if (step === 'success') {
    return (
      <div className="min-h-screen bg-surface flex flex-col items-center justify-center p-6 text-center animate-in fade-in zoom-in duration-500">
        <div className="w-24 h-24 mb-8 bg-badge-success border border-status-success rounded-full flex items-center justify-center shadow-[0_0_30px_rgba(34,197,94,0.3)]">
          <CheckCircle2 className="w-12 h-12 text-status-success animate-in zoom-in spin-in-90 duration-700" />
        </div>
        <h2 className="text-3xl font-black text-content-primary mb-3">C'est prêt !</h2>
        <p className="text-content-secondary text-lg mb-8">Votre espace ELM est configuré et personnalisé.</p>
        <div className="flex items-center gap-3 px-6 py-3 bg-white rounded-2xl border border-surface-border shadow-sm">
          <Loader2 className="w-4 h-4 text-brand-500 animate-spin" />
          <span className="text-sm font-semibold text-content-primary">Redirection vers votre tableau de bord...</span>
        </div>
      </div>
    );
  }

  /* ── Loading ─────────────────────────────────────────────────── */
  if (step === 'loading') {
    return (
      <div className="min-h-screen bg-surface flex flex-col items-center justify-center p-6 text-center">
        <div className="relative w-24 h-24 mb-8">
          <svg className="w-full h-full -rotate-90" viewBox="0 0 96 96">
            <circle
              cx="48" cy="48" r="40"
              stroke="currentColor" strokeWidth="5" fill="transparent"
              className="text-surface-border"
            />
            <circle
              cx="48" cy="48" r="40"
              stroke="currentColor" strokeWidth="5" fill="transparent"
              strokeDasharray={251.2}
              strokeDashoffset={251.2 - (251.2 * progress) / 100}
              strokeLinecap="round"
              className="text-brand-500 transition-all duration-500 ease-out"
            />
          </svg>
          <div className="absolute inset-0 flex items-center justify-center">
            <img src="/logo.png" alt="ELM" className="w-10 h-10 object-contain" />
          </div>
        </div>

        <h2 className="text-xl font-bold text-content-primary mb-3">{loadingText}</h2>

        <div className="w-48 h-1 bg-surface-border rounded-full overflow-hidden">
          <div
            className="h-full bg-brand-500 transition-all duration-500 ease-out"
            style={{ width: `${progress}%` }}
          />
        </div>
      </div>
    );
  }

  /* ── Sector picker ───────────────────────────────────────────── */
  return (
    <div className="min-h-screen bg-surface flex flex-col items-center py-12 px-4">
      <div className="max-w-2xl w-full">
        <div className="text-center mb-12">
          <div className="inline-flex items-center gap-2 px-3 py-1 rounded-full bg-badge-info border border-status-info/30 text-status-info text-[10px] font-bold uppercase tracking-widest mb-6">
            Étape 2/2
          </div>
          <h1 className="text-4xl font-black text-content-primary mb-3">
            Quel est votre métier ?
          </h1>
          <p className="text-content-secondary text-lg">
            Nous adaptons l'interface ELM à votre activité.
          </p>
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
          {sectors.map((s) => (
            <button
              key={s.id}
              onClick={() => handleSelectSector(s.id)}
              className={`flex items-center gap-4 p-6 rounded-2xl border bg-surface-card hover:border-brand-500 hover:shadow-card transition-all text-left group relative overflow-hidden ${
                s.id === preferred ? 'border-brand-500 ring-2 ring-brand-500/30' : 'border-surface-border'
              }`}
            >
              {s.id === preferred && (
                <span className="absolute top-2 right-3 text-[10px] font-bold uppercase tracking-wider text-content-brand">
                  Votre choix
                </span>
              )}
              <div className={`w-14 h-14 rounded-xl flex items-center justify-center shrink-0 ${s.bg} ${s.color} transition-transform group-hover:scale-110`}>
                <s.icon className="w-7 h-7" />
              </div>

              <div className="flex-1 min-w-0">
                <p className="font-bold text-content-primary group-hover:text-content-brand transition-colors">
                  {s.label}
                </p>
                <p className="text-xs text-content-muted mt-0.5 truncate">{s.desc}</p>
              </div>

              <ChevronRight className="w-5 h-5 text-content-muted group-hover:text-content-brand group-hover:translate-x-0.5 transition-all shrink-0" />

              {/* Barre décorative bas de carte */}
              <div className="absolute bottom-0 left-0 h-0.5 bg-brand-500 transition-all duration-300 w-0 group-hover:w-full" />
            </button>
          ))}
        </div>

        <p className="text-center text-xs text-content-muted mt-12">
          Besoin d'aide ?{' '}
          <a
            href="https://wa.me/221772211126"
            className="text-content-brand hover:underline"
          >
            Contactez-nous sur WhatsApp
          </a>
        </p>
      </div>
    </div>
  );
}
