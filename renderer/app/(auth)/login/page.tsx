'use client';

import { useState, useEffect } from 'react';
import { useRouter } from 'next/navigation';
import { ShoppingCart, Loader2, Eye, EyeOff, X, CheckCircle2 } from 'lucide-react';
import { useAuthStore } from '@/store/auth';
import { useSubscriptionStore } from '@/store/subscription';
import { supabase } from '@/lib/supabase';
import { getMyBusinesses } from '@services/supabase/business';
import { getSubscription, getPlans, getPaymentSettings } from '@services/supabase/subscriptions';
import { getCurrentSession } from '@services/supabase/cash-sessions';
import { autoRecordPresence } from '@services/supabase/staff';
import { useCashSessionStore } from '@/store/cashSession';
import { cn } from '@/lib/utils';
import { getDefaultRoute } from '@/lib/getDefaultRoute';
import { trackAuth } from '@/lib/analytics';
import { isCapacitor } from '@/lib/platform';
import { SUSPENDED_MESSAGE, consumeSuspended, isBannedError } from '@/lib/org-suspension';
import { getReturnTo } from '@/lib/return-to';

export default function LoginPage() {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [erreur, setErreur] = useState('');
  const [chargement, setChargement] = useState(false);
  const [showPassword, setShowPassword] = useState(false);

  // Déconnexion forcée par l'AuthProvider : organisation bloquée depuis le backoffice
  useEffect(() => {
    if (consumeSuspended()) setErreur(SUSPENDED_MESSAGE);
  }, []);
  const [showForgotModal, setShowForgotModal] = useState(false);

  const { setUser, setBusiness, setBusinesses } = useAuthStore();
  const { setSubscription, setPlans, setPaymentSettings, setLoaded } = useSubscriptionStore();
  const { setSession: setCashSession, setLoaded: setCashLoaded } = useCashSessionStore();
  const router = useRouter();

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setErreur('');
    setChargement(true);
    console.log('[Login] Starting login for:', email);

    try {
      const { data, error: authError } = await supabase.auth.signInWithPassword({
        email: email.trim().toLowerCase(),
        password,
      });

      if (authError) {
        console.error('[Login] Auth error:', authError);
        trackAuth('login_failed', { reason: authError.message, email_domain: email.split('@')[1] });
        // Compte banni par le blocage de son organisation (/api/admin/organization-block)
        setErreur(isBannedError(authError) ? SUSPENDED_MESSAGE : authError.message);
        setChargement(false);
        return;
      }

      if (!data.user) {
        setErreur("Échec de l'authentification");
        setChargement(false);
        return;
      }

      console.log('[Login] Auth success, loading profile...');

      // Timeout pour le RPC profile
      const profilePromise = supabase.rpc('get_or_create_profile');
      const timeoutPromise = new Promise((_, reject) => setTimeout(() => reject(new Error('Timeout profile')), 10000));
      
      const { data: profileRows, error: profileError } = await Promise.race([profilePromise, timeoutPromise]) as any;

      const profile = profileRows?.[0] ?? null;

      if (profileError || !profile) {
        console.error('[Login] Profile error:', profileError);
        setErreur('Impossible de charger le profil utilisateur');
        setChargement(false);
        return;
      }

      console.log('[Login] Profile loaded:', profile.full_name, 'is_superadmin:', profile.is_superadmin);

      if ((profile as { is_blocked?: boolean }).is_blocked) {
        await supabase.auth.signOut();
        setErreur('Votre compte a été bloqué. Contactez votre administrateur.');
        setChargement(false);
        return;
      }

      if ((profile as { is_superadmin?: boolean }).is_superadmin) {
        console.log('[Login] Redirecting superadmin to /backoffice');
        setUser(profile as never);
        setLoaded(true);
        router.replace('/backoffice');
        // On ne met pas setChargement(false) ici car on redirige
        return;
      }

      setUser(profile as never);

      // Le reste du chargement (business, sub, etc.)
      try {
        let activeBusiness: { features?: string[] } | null = null;
        if (profile.business_id) {
          const { data: business } = await supabase
            .from('businesses')
            .select('*')
            .eq('id', profile.business_id)
            .single();
          if (business) {
            setBusiness(business as never);
            activeBusiness = business as { features?: string[] };
          }
        }

        const memberships = await getMyBusinesses().catch(() => []);
        setBusinesses(memberships);
        if (!activeBusiness && memberships.length > 0) {
          activeBusiness = memberships[0].business;
        }

        const activeBizId = profile.business_id as string | null;
        if (activeBizId) {
          const [subResult, plans, paySettings, cashSession] = await Promise.all([
            // Échec de lecture ≠ « aucun abonnement » (sinon redirection vers /billing)
            getSubscription(data.user.id, activeBizId).then(
              (s) => ({ ok: true as const, sub: s }),
              () => ({ ok: false as const }),
            ),
            getPlans().catch(() => []),
            getPaymentSettings().catch(() => null),
            getCurrentSession(activeBizId).catch(() => null),
          ]);
          if (subResult.ok) setSubscription(subResult.sub);
          else useSubscriptionStore.getState().markSubscriptionUnavailable();
          setPlans(plans);
          setPaymentSettings(paySettings);
          setCashSession(cashSession);
          autoRecordPresence(activeBizId, data.user.id).catch(() => {});
        }
        
        setLoaded(true);
        setCashLoaded(true);
        console.log('[Login] Redirecting user to default route');
        // Lien partagé (ex. livraison envoyée au magasinier) : on y retourne
        router.replace(getReturnTo() ?? getDefaultRoute(profile.role, activeBusiness as any));
      } catch (innerErr) {
        console.error('[Login] Inner loading error (non-blocking):', innerErr);
        router.replace('/orders'); // Fallback
      }
    } catch (err: any) {
      console.error('[Login] Unexpected error:', err);
      setErreur(err.message === 'Timeout profile' ? "Le serveur met trop de temps à répondre. Réessayez." : "Une erreur inattendue s'est produite");
      setChargement(false);
    }
  }

  const [version, setVersion] = useState<string>('');

  useEffect(() => {
    // AuthProvider handles session cleanup on redirect to /login — no signOut needed here.
  }, []);

  useEffect(() => {
    let isMounted = true;
    const getVersion = async () => {
      try {
        if (window.electronAPI?.app?.getVersion) {
          const v = await window.electronAPI.app.getVersion();
          if (isMounted) setVersion(v);
        }
      } catch (err) {
        console.warn('IPC Version error:', err);
      }
    };
    getVersion();
    return () => { isMounted = false; };
  }, []);

  return (
    <div className={cn(
      'min-h-screen flex items-center justify-center p-4',
      isCapacitor && 'pt-[max(2rem,env(safe-area-inset-top))] pb-[max(2rem,env(safe-area-inset-bottom))]'
    )}>
      {/* Grille de fond — masquée sur mobile natif */}
      {!isCapacitor && (
        <div
          className="fixed inset-0 opacity-[0.03]"
          style={{
            backgroundImage:
              'linear-gradient(rgba(255,255,255,0.1) 1px, transparent 1px), linear-gradient(90deg, rgba(255,255,255,0.1) 1px, transparent 1px)',
            backgroundSize: '40px 40px',
          }}
        />
      )}

      <div className="w-full max-w-sm relative z-10">
        {/* Logo */}
        <div className="flex flex-col items-center mb-8">
          <div className={cn(
            'bg-white rounded-2xl flex items-center justify-center p-3 shadow-2xl overflow-hidden border-2 border-white/20 mb-6',
            isCapacitor ? 'w-28 h-28' : 'w-24 h-24'
          )}>
            <img src="/logo.png" alt="ELM Logo" className="w-full h-full object-contain" />
          </div>
          <p className="text-content-secondary text-sm mt-1">Connectez-vous à votre compte</p>
          {!isCapacitor && (
            <p className="text-xs text-content-muted mt-2">
              Pas encore de compte ?{' '}
              <a href="/signup" className="text-content-brand hover:text-content-brand transition-colors">
                Créer un compte
              </a>
            </p>
          )}
        </div>

        {/* Carte */}
        <div className="card p-6">
          <form onSubmit={handleSubmit} className="space-y-4">
            <div>
              <label htmlFor="email" className="label">Adresse e-mail</label>
              <input
                id="email"
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                placeholder="vous@exemple.com"
                className="input"
                required
                autoComplete="email"
                autoFocus
              />
            </div>

            <div>
              <div className="flex items-center justify-between mb-1">
                <label htmlFor="password" className="label mb-0">Mot de passe</label>
                <button
                  type="button"
                  onClick={() => setShowForgotModal(true)}
                  className="text-xs text-content-brand hover:text-content-brand transition-colors"
                >
                  Mot de passe oublié ?
                </button>
              </div>
              <div className="relative">
                <input
                  id="password"
                  type={showPassword ? 'text' : 'password'}
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  placeholder="••••••••"
                  className="input pr-10"
                  required
                  autoComplete="current-password"
                />
                <button
                  type="button"
                  onClick={() => setShowPassword((v) => !v)}
                  className="absolute right-3 top-1/2 -translate-y-1/2 text-content-secondary hover:text-content-primary"
                >
                  {showPassword ? <EyeOff className="w-4 h-4" /> : <Eye className="w-4 h-4" />}
                </button>
              </div>
            </div>

            {erreur && (
              <div className="rounded-xl bg-badge-error border border-status-error px-4 py-3 text-sm text-status-error">
                {erreur}
              </div>
            )}

            <button
              type="submit"
              disabled={chargement}
              className={cn('btn-primary w-full flex items-center justify-center gap-2 h-11')}
            >
              {chargement && <Loader2 className="w-4 h-4 animate-spin" />}
              {chargement ? 'Connexion...' : 'Se connecter'}
            </button>
          </form>
        </div>

        {showForgotModal && (
          <ForgotPasswordModal onClose={() => setShowForgotModal(false)} />
        )}

        <div className="text-center mt-8 space-y-2">
          <p className="text-[10px] font-medium text-content-muted tracking-widest uppercase">
            ELM - Entreprise Lifecycle Management v{version || '1.0.0'}
          </p>
          {!isCapacitor && (
            <p className="text-xs text-slate-700">
              <a href="/privacy" className="hover:text-content-secondary transition-colors">
                Politique de confidentialité
              </a>
            </p>
          )}
        </div>
      </div>
    </div>
  );
}

function ForgotPasswordModal({ onClose }: { onClose: () => void }) {
  const [email, setEmail] = useState('');
  const [loading, setLoading] = useState(false);
  const [success, setSuccess] = useState(false);
  const [error, setError] = useState('');

  async function handleReset(e: React.FormEvent) {
    e.preventDefault();
    setLoading(true);
    setError('');
    try {
      const { error: resetError } = await supabase.auth.resetPasswordForEmail(email.trim().toLowerCase(), {
        redirectTo: `${window.location.origin}/reset-password`,
      });
      if (resetError) throw resetError;
      setSuccess(true);
    } catch (err: any) {
      setError(err.message || "Une erreur est survenue");
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="fixed inset-0 z-[100] flex items-center justify-center p-4 bg-black/60 backdrop-blur-sm">
      <div className="card w-full max-w-sm p-6 relative">
        <button onClick={onClose} className="absolute right-4 top-4 text-content-muted hover:text-content-primary">
          <X className="w-5 h-5" />
        </button>

        <h2 className="text-xl font-bold text-content-primary mb-2">Mot de passe oublié</h2>
        
        {success ? (
          <div className="text-center py-6">
            <div className="w-12 h-12 bg-green-500/10 rounded-full flex items-center justify-center mx-auto mb-4">
              <CheckCircle2 className="w-6 h-6 text-status-success" />
            </div>
            <p className="text-content-primary text-sm mb-6">
              Un e-mail de réinitialisation a été envoyé à <strong>{email}</strong>. 
              Veuillez vérifier votre boîte de réception.
            </p>
            <button onClick={onClose} className="btn-primary w-full">Fermer</button>
          </div>
        ) : (
          <form onSubmit={handleReset} className="space-y-4 mt-4">
            <p className="text-content-secondary text-sm">
              Saisissez votre adresse e-mail pour recevoir un lien de réinitialisation.
            </p>
            
            <div>
              <label className="label">Adresse e-mail</label>
              <input
                type="email"
                required
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                placeholder="vous@exemple.com"
                className="input"
                autoFocus
              />
            </div>

            {error && (
              <div className="text-xs text-status-error bg-badge-error border border-status-error p-3 rounded-lg">
                {error}
              </div>
            )}

            <button
              type="submit"
              disabled={loading}
              className="btn-primary w-full flex items-center justify-center gap-2"
            >
              {loading && <Loader2 className="w-4 h-4 animate-spin" />}
              {loading ? 'Envoi...' : 'Envoyer le lien'}
            </button>
          </form>
        )}
      </div>
    </div>
  );
}
