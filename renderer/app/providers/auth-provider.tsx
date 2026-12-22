'use client';

import { useEffect, useCallback, useRef } from 'react';
import { useRouter, usePathname } from 'next/navigation';
import { useAuthStore } from '@/store/auth';
import { useSubscriptionStore } from '@/store/subscription';
import { supabase } from '@/lib/supabase';
import { supabaseUrl, supabaseAnonKey } from '@services/supabase/client';
import { isElectron, setSyncAuth } from '@/lib/ipc';
import { getMyBusinesses, isBusinessBlocked, switchBusiness, withActiveMembership } from '@services/supabase/business';
import { getSubscription, getPlans, getPaymentSettings } from '@services/supabase/subscriptions';
import { getCurrentSession } from '@services/supabase/cash-sessions';
import { getMyPermissions } from '@services/supabase/permissions';
import { useCashSessionStore } from '@/store/cashSession';
import { usePermissionsStore } from '@/store/permissions';
import { setMonitoringUser, trackAuth } from '@/lib/analytics';
import { markSuspended, isBannedError } from '@/lib/org-suspension';
import { loginUrlWithReturn } from '@/lib/return-to';
import { useOrganizationBlockGuard } from '@/hooks/useOrganizationBlockGuard';

const PUBLIC_PATHS = ['/', '/login', '/signup', '/onboarding', '/reset-password', '/display', '/subscribe', '/privacy', '/conditions', '/c', '/upload', '/boutique', '/payer', '/track', '/reservation', '/location', '/juridique', '/voitures', '/proprietaire', '/services', '/tech-service', '/delete-account', '/delete-data', '/developers', '/telecharger'];
const isPublic = (path: string) => PUBLIC_PATHS.some(p => path === p || path.startsWith(p + '/'));

export function AuthProvider({ children }: { children: React.ReactNode }) {
  const { setUser, setBusiness, setBusinesses, setLoading, clear } = useAuthStore();
  const { setSubscription, setPlans, setPaymentSettings, setLoaded } = useSubscriptionStore();
  const { setOverrides, reset: resetPermissions } = usePermissionsStore();
  const { setSession: setCashSession, setLoaded: setCashLoaded } = useCashSessionStore();
  const router = useRouter();
  const pathname = usePathname();
  // Ref pour lire le pathname courant dans les callbacks sans les en faire dépendre.
  // Évite de re-créer checkSession (et de relancer l'useEffect) à chaque navigation.
  const pathnameRef = useRef(pathname);
  useEffect(() => { pathnameRef.current = pathname; }, [pathname]);

  // Prevents concurrent checkSession calls from racing on the Supabase auth lock
  const checkingRef = useRef(false);

  const loadAllData = useCallback(async (sessionUser: { id: string }, profile: any) => {
    setUser(profile as never);
    // Alimenter le cache monitoring — élimine les appels getUser() sur chaque log d'erreur
    setMonitoringUser(sessionUser.id, profile.business_id ?? null);

    // Superadmin → uniquement le backoffice
    if (profile.is_superadmin) {
      setLoading(false);
      setLoaded(true);
      if (!pathnameRef.current.startsWith('/backoffice') && !isPublic(pathnameRef.current)) router.replace('/backoffice');
      return;
    }

    // Charger l'établissement actif : celui de l'onglet, sinon le dernier choisi sur
    // CET appareil (store persisté — nouvel onglet, caisse redémarrée). Le profil ne
    // suit plus chaque appareil (migration 259) : il ne sert qu'en dernier recours.
    const storedBusiness = (() => {
      try {
        const raw = sessionStorage.getItem('elm-pos-active-business');
        return raw ? JSON.parse(raw) : null;
      } catch {
        return null;
      }
    })() ?? useAuthStore.getState().business;

    // Charger tous les établissements
    let fallbackBizId: string | null = null;
    try {
      const allMemberships = await getMyBusinesses();
      // Établissements d'une organisation bloquée depuis le backoffice : inaccessibles.
      // Le compte est aussi banni côté Auth, mais une session ouverte reste valide jusqu'à
      // l'expiration de son jeton — on la coupe ici.
      const blockedFlags = await Promise.all(
        allMemberships.map((m) => isBusinessBlocked(m.business.id).catch(() => false)),
      );
      const memberships = allMemberships.filter((_, i) => !blockedFlags[i]);
      if (allMemberships.length > 0 && memberships.length === 0) {
        markSuspended();
        await supabase.auth.signOut().catch(() => {});
        clear();
        setLoaded(true);
        setLoading(false);
        router.replace('/login');
        return;
      }
      setBusinesses(memberships);
      // Use only businesses returned by getMyBusinesses; ignore stale tab state.
      const selectedMembership =
        memberships.find((m) => m.business.id === storedBusiness?.id) ??
        memberships.find((m) => m.business.id === profile.business_id) ??
        memberships[0] ??
        null;

      if (selectedMembership) {
        setBusiness(selectedMembership.business as never);
        fallbackBizId = selectedMembership.business.id;
        // Établissement de CETTE session (migration 259) : ce que suivent le Realtime
        // (sans en-tête) et la RLS, sans changer la boutique des autres postes du
        // compte — à chaque chargement, retour sur l'onglet, reconnexion (sans effet
        // s'il n'a pas changé). Deux onglets du même navigateur partagent la session :
        // le dernier revenu au premier plan l'emporte pour le Realtime.
        try {
          await switchBusiness(selectedMembership.business.id, { profileBusinessId: profile.business_id });
        } catch { /* non membre ou hors ligne : comportement précédent */ }
        // Rôle et établissement de la boutique affichée — plus forcément ceux du
        // profil enregistré, qui ne suit plus chaque appareil
        profile = withActiveMembership(profile, selectedMembership);
        setUser(profile as never);
      } else {
        setBusiness(null);
      }
    } catch { /* non critique */ }

    // Charger abonnement + plans + paramètres paiement + permissions
    const activeBizId = fallbackBizId ?? profile.business_id;
    setMonitoringUser(sessionUser.id, activeBizId ?? null);

    if (activeBizId) {
      try {
        const [subResult, plans, paySettings, cashSession, overrides] = await Promise.all([
          // Échec de lecture ≠ « aucun abonnement » : on garde la dernière valeur
          // connue plutôt que de renvoyer un client à jour vers /billing
          getSubscription(sessionUser.id, activeBizId).then(
            (s) => ({ ok: true as const, sub: s }),
            () => ({ ok: false as const }),
          ),
          getPlans(),
          getPaymentSettings(),
          getCurrentSession(activeBizId),
          getMyPermissions(activeBizId),
        ]);
        const sub = subResult.ok ? subResult.sub : null;
        if (subResult.ok) setSubscription(subResult.sub);
        else useSubscriptionStore.getState().markSubscriptionUnavailable();
        setPlans(plans);
        setPaymentSettings(paySettings);
        setCashSession(cashSession);
        setOverrides(overrides);
        
        if (sub && window.electronAPI?.invoke) {
          window.electronAPI.invoke('subscription:save', {
            business_id:   activeBizId,
            status:        sub.status,
            expires_at:    sub.expires_at ?? null,
            trial_ends_at: sub.trial_ends_at ?? null,
          }).catch(() => {});
        }
      } catch { /* non critique */ }
    }
    setLoaded(true);
    setCashLoaded(true);
    setLoading(false);
  }, [setUser, setBusiness, setBusinesses, setLoading, setLoaded, setSubscription, setPlans, setPaymentSettings, setCashSession, setOverrides, setCashLoaded, clear, router]);

  const checkSession = useCallback(async () => {
    if (checkingRef.current) return;
    checkingRef.current = true;
    try {
    // getUser() validates the JWT server-side — catches session_not_found & revoked sessions
    const { data: { user: authUser }, error: userError } = await supabase.auth.getUser();

    if (!authUser || userError) {
      // Compte banni par le blocage de son organisation : /login dira pourquoi
      if (isBannedError(userError)) markSuspended();
      await supabase.auth.signOut().catch(() => {});
      clear();
      resetPermissions();
      setLoaded(true);
      setLoading(false);
      if (!isPublic(pathnameRef.current)) router.replace('/login');
      return;
    }

    // Still read the full session from cache (free, already validated above)
    const { data: { session } } = await supabase.auth.getSession();

    if (!session?.user) {
      setLoaded(true);
      setLoading(false);
      if (!isPublic(pathnameRef.current)) {
        clear();
        resetPermissions();
        // Garde la page demandée (lien partagé) pour y revenir après connexion
        router.replace(loginUrlWithReturn());
      }
      return;
    }

    const { data: profile } = await supabase
      .from('users')
      .select('*')
      .eq('id', session.user.id)
      .maybeSingle();

    if (!profile) {
      // Trigger may not have fired yet — try RPC fallback
      const { data: rows } = await supabase.rpc('get_or_create_profile');
      const fallbackProfile = rows?.[0] ?? null;
      if (!fallbackProfile) {
        clear();
        setLoading(false);
        if (!isPublic(pathnameRef.current)) router.replace('/login');
        return;
      }
      await loadAllData(session.user, { ...fallbackProfile, email: authUser.email ?? fallbackProfile.email });
      return;
    }

    // authUser.email is authoritative — public.users.email may lag if the DB trigger
    // hasn't been applied yet (migration 090_sync_email_on_auth_update.sql)
    await loadAllData(session.user, { ...profile, email: authUser.email ?? profile.email });
    } finally {
      checkingRef.current = false;
    }
  }, [clear, loadAllData, resetPermissions, router, setLoaded, setLoading]);

  // Organisation bloquée pendant la session : rechargement immédiat (bascule ou déconnexion)
  useOrganizationBlockGuard(() => { checkSession().catch(() => {}); });

  useEffect(() => {
    checkSession();

    // Debounce focus/online: coalesce rapid events into a single checkSession call
    // to avoid hammering the auth lock on every window switch.
    let focusTimer: ReturnType<typeof setTimeout> | null = null;
    const onFocus = () => {
      if (focusTimer) clearTimeout(focusTimer);
      focusTimer = setTimeout(() => { checkSession().catch(() => {}); }, 300);
    };

    window.addEventListener('focus', onFocus);
    window.addEventListener('online', onFocus);

    const { data: { subscription } } = supabase.auth.onAuthStateChange(
      async (event, session) => {
        if (event === 'SIGNED_IN' && session?.user) {
          trackAuth('login', { user_agent: navigator.userAgent, method: 'password' });
        }

        if (event === 'SIGNED_OUT' || (!session && !isPublic(pathname))) {
          trackAuth('logout', { reason: event === 'SIGNED_OUT' ? 'explicit' : 'session_expired' });
        }

        if (event === 'USER_UPDATED' && session?.user) {
          // Sync auth email → public.users (belt-and-suspenders: migration 090 does this server-side too)
          try {
            await supabase
              .from('users')
              .update({ email: session.user.email })
              .eq('id', session.user.id);
          } catch { /* non critique */ }
          // Use the session from the event directly — avoids a redundant getUser()
          // network call (and its auth lock acquisition) on top of the one autoRefreshToken
          // just completed.
          if (!checkingRef.current) {
            const { data: profile } = await supabase
              .from('users')
              .select('*')
              .eq('id', session.user.id)
              .maybeSingle();
            if (profile) await loadAllData(session.user, { ...profile, email: session.user.email ?? profile.email });
          }
        }

        if ((event === 'SIGNED_OUT' || !session) && !isPublic(pathnameRef.current)) {
          clear();
          resetPermissions();
          router.replace('/login');
        }
      }
    );

    return () => {
      subscription.unsubscribe();
      window.removeEventListener('focus', onFocus);
      window.removeEventListener('online', onFocus);
      if (focusTimer) clearTimeout(focusTimer);
    };
  // checkSession est stable (ses deps sont des actions Zustand + router — jamais recréés).
  // Ne pas mettre pathname ici : évite de relancer checkSession() à chaque navigation.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [checkSession]);

  // Synchro hors ligne (Electron) : le main rejoue la file des ventes avec la
  // session de l'utilisateur connecté — il n'a aucune autre clé. INITIAL_SESSION
  // à l'abonnement, puis chaque TOKEN_REFRESHED, SIGNED_IN et SIGNED_OUT (null).
  useEffect(() => {
    if (!isElectron) return;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      setSyncAuth(session
        ? { url: supabaseUrl, anonKey: supabaseAnonKey, accessToken: session.access_token }
        : null);
    });
    return () => subscription.unsubscribe();
  }, []);

  return <>{children}</>;
}
