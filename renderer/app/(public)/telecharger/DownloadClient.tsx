'use client';

import { useEffect, useState } from 'react';
import { Download, Loader2, ShieldCheck, Smartphone, RefreshCw, ChevronDown } from 'lucide-react';
import { APP_STORE_URL, ANDROID_RELEASES_URL, PLAY_STORE_URL, PLAY_IS_CLOSED_TEST, type AndroidAbi, type AndroidRelease } from '@/lib/mobile-app';
import { getPublicSiteUrl } from '@/lib/public-links';
import { GooglePlayIcon } from '@/components/shared/GooglePlayIcon';

type Device = 'android' | 'ios' | 'desktop';

function detectDevice(): Device {
  const ua = navigator.userAgent;
  if (/android/i.test(ua)) return 'android';
  if (/iphone|ipad|ipod/i.test(ua) || (/macintosh/i.test(ua) && navigator.maxTouchPoints > 1)) return 'ios';
  return 'desktop';
}

/**
 * Architecture du téléphone : le navigateur ne la donne pas dans le user-agent Android,
 * seule l'indication « bitness » (Chrome) permet de repérer un ancien téléphone 32 bits.
 * Par défaut : 64 bits, le cas de quasi tous les téléphones depuis 2017.
 */
async function detectAndroidAbi(): Promise<AndroidAbi> {
  try {
    const uaData = (navigator as Navigator & {
      userAgentData?: { getHighEntropyValues(hints: string[]): Promise<{ bitness?: string }> };
    }).userAgentData;
    const { bitness } = (await uaData?.getHighEntropyValues(['bitness'])) ?? {};
    if (bitness === '32') return 'armeabi-v7a';
  } catch { /* indication indisponible */ }
  return 'arm64-v8a';
}

const formatSize = (bytes: number) => `${(bytes / 1024 / 1024).toFixed(1).replace('.', ',')} Mo`;
const formatDate = (iso: string) =>
  new Date(iso).toLocaleDateString('fr-FR', { day: 'numeric', month: 'long', year: 'numeric' });

export default function DownloadClient() {
  const [device, setDevice] = useState<Device>('desktop');
  const [release, setRelease] = useState<AndroidRelease | null>(null);
  const [status, setStatus] = useState<'loading' | 'ready' | 'unavailable'>('loading');
  const [abi, setAbi] = useState<AndroidAbi>('arm64-v8a');

  useEffect(() => {
    setDevice(detectDevice());
    detectAndroidAbi().then(setAbi);
    fetch(`${ANDROID_RELEASES_URL}/latest.json`, { cache: 'no-store' })
      .then((res) => (res.ok ? res.json() : Promise.reject(res.status)))
      .then((data: AndroidRelease) => {
        setRelease(data);
        setStatus('ready');
      })
      .catch(() => setStatus('unavailable'));
  }, []);

  // APK de l'architecture du téléphone, sinon l'APK par défaut (64 bits)
  const apkFor = (target: AndroidAbi) =>
    release?.apks?.[target] ?? (release ? { file: release.apk, size_bytes: release.size_bytes } : null);
  const apk = apkFor(abi);
  const apkUrl = (file: string) =>
    `${ANDROID_RELEASES_URL}/${file}?download=elm-boutique-${release?.version ?? ''}.apk`;
  const legacyApk = abi === 'arm64-v8a' ? release?.apks?.['armeabi-v7a'] : undefined;
  const pageUrl = `${getPublicSiteUrl()}/telecharger`;

  return (
    <div data-theme="light" className="min-h-screen bg-surface text-content-primary">
      <main className="max-w-md mx-auto px-4 py-10 pb-[max(2.5rem,env(safe-area-inset-bottom))] space-y-8">
        <header className="text-center space-y-3">
          <div className="w-20 h-20 mx-auto rounded-2xl bg-white border border-surface-border p-2 shadow-sm">
            <img src="/logo.png" alt="ELM" className="w-full h-full object-contain" />
          </div>
          <h1 className="text-2xl font-bold">ELM Boutique</h1>
          <p className="text-content-secondary">
            Commandez auprès des boutiques et services ELM, suivez vos demandes et recevez une
            notification à chaque étape.
          </p>
        </header>

        {/* Android : Google Play d'abord (mises à jour automatiques), APK en secours */}
        {device !== 'ios' && (
          <section className="bg-surface-card border border-surface-border rounded-2xl p-5 space-y-4">
            <div className="flex items-center gap-2">
              <Smartphone className="w-5 h-5 text-content-brand" />
              <h2 className="font-semibold">Android</h2>
            </div>

            <a
              href={PLAY_STORE_URL}
              className="flex items-center justify-center gap-2 w-full h-12 rounded-xl bg-brand-600 hover:bg-brand-700 text-white font-semibold transition-colors"
            >
              <GooglePlayIcon className="w-5 h-5" />
              Télécharger sur Google Play
            </a>
            {PLAY_IS_CLOSED_TEST && (
              <p className="text-xs text-content-muted text-center">
                L&apos;app est en phase de test : touchez <strong>Devenir testeur</strong>, puis
                <strong> télécharger sur Google Play</strong>.
              </p>
            )}
            <div className="flex gap-3 p-3 rounded-xl bg-badge-info text-sm">
              <RefreshCw className="w-4 h-4 text-status-info shrink-0 mt-0.5" />
              <p className="text-content-secondary">
                Installée depuis Google Play, l&apos;app se met à jour toute seule.
              </p>
            </div>

            <details className="group rounded-xl border border-surface-border">
              <summary className="flex items-center justify-between gap-2 min-h-[44px] px-3 cursor-pointer list-none text-sm text-content-secondary">
                <span>Pas de Google Play ? Installer le fichier APK</span>
                <ChevronDown className="w-4 h-4 shrink-0 transition-transform group-open:rotate-180" />
              </summary>
              <div className="px-3 pb-4 pt-1 space-y-4">

            {status === 'loading' && (
              <div className="h-12 flex items-center justify-center">
                <Loader2 className="w-5 h-5 animate-spin text-content-muted" />
              </div>
            )}

            {status === 'unavailable' && (
              <p className="text-sm text-content-secondary">
                Le fichier APK n&apos;est pas disponible pour le moment. Installez l&apos;app depuis
                Google Play, ou commandez depuis le lien de votre boutique.
              </p>
            )}

            {status === 'ready' && release && apk && (
              <>
                <a
                  href={apkUrl(apk.file)}
                  className="flex items-center justify-center gap-2 w-full h-12 rounded-xl border border-surface-border bg-surface-input hover:bg-surface-hover text-content-primary font-semibold transition-colors"
                >
                  <Download className="w-5 h-5" />
                  Télécharger l&apos;APK ({formatSize(apk.size_bytes)})
                </a>
                <p className="text-xs text-content-muted text-center">
                  Version {release.version} · publiée le {formatDate(release.published_at)}
                </p>

                <ol className="space-y-2 text-sm text-content-secondary list-decimal list-inside">
                  <li>Touchez <strong>Télécharger l&apos;APK</strong>, puis ouvrez le fichier téléchargé.</li>
                  <li>
                    Si Android le demande, autorisez votre navigateur à{' '}
                    <strong>installer des applications inconnues</strong>, puis revenez en arrière.
                  </li>
                  <li>Touchez <strong>Installer</strong>, puis <strong>Ouvrir</strong>.</li>
                </ol>

                {legacyApk && (
                  <p className="text-xs text-content-muted text-center">
                    L&apos;installation échoue (« application non compatible ») ?{' '}
                    <a href={apkUrl(legacyApk.file)} className="text-content-brand underline">
                      Version pour ancien téléphone (32 bits)
                    </a>
                  </p>
                )}

                <p className="text-xs text-content-muted">
                  Installée par APK, l&apos;app vous propose elle-même chaque nouvelle version. Une app
                  installée par APK ne peut pas ensuite être mise à jour par Google Play (et inversement) :
                  désinstallez-la d&apos;abord pour changer.
                </p>
              </>
            )}
              </div>
            </details>
          </section>
        )}

        {/* iPhone / iPad */}
        {device !== 'android' && (
          <section className="bg-surface-card border border-surface-border rounded-2xl p-5 space-y-3">
            <div className="flex items-center gap-2">
              <Smartphone className="w-5 h-5 text-content-brand" />
              <h2 className="font-semibold">iPhone et iPad</h2>
            </div>
            {APP_STORE_URL ? (
              <a
                href={APP_STORE_URL}
                className="flex items-center justify-center gap-2 w-full h-12 rounded-xl bg-brand-600 hover:bg-brand-700 text-white font-semibold transition-colors"
              >
                Télécharger sur l&apos;App Store
              </a>
            ) : (
              <p className="text-sm text-content-secondary">
                L&apos;app arrive très bientôt sur l&apos;App Store.
              </p>
            )}
          </section>
        )}

        {/* Ordinateur : QR code vers cette page */}
        {device === 'desktop' && (
          <section className="text-center space-y-3">
            <p className="text-sm text-content-secondary">
              Scannez ce code avec votre téléphone pour installer l&apos;app :
            </p>
            <img
              src={`https://api.qrserver.com/v1/create-qr-code/?size=240x240&margin=8&data=${encodeURIComponent(pageUrl)}`}
              alt="QR code de la page de téléchargement"
              width={240}
              height={240}
              className="mx-auto rounded-xl border border-surface-border bg-white"
            />
          </section>
        )}

        <p className="flex items-center justify-center gap-2 text-xs text-content-muted">
          <ShieldCheck className="w-4 h-4" />
          App officielle ELM, signée par ELM.
        </p>
      </main>
    </div>
  );
}

