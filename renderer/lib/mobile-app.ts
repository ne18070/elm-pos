/**
 * App mobile acheteur « ELM Boutique » (Flutter, buyer_app/) — liens profonds et stores.
 *
 * Les liens partagés https://www.elm-app.click/boutique/<ref>, /services/<ref> et /track/<jeton>
 * (QR codes, WhatsApp…) ouvrent l'app si elle est installée (Universal Links iOS / App Links
 * Android, fichiers servis sous /.well-known/), sinon la page web, qui propose l'app
 * (AppDownloadBanner).
 *
 * Android : fiche Google Play (canal principal, mises à jour par Play), et APK publié
 * par la CI dans le bucket Supabase public « app-releases » (migration 159) pour les
 * téléphones sans Google Play — les deux depuis la page /telecharger.
 */
export const MOBILE_APP_BUNDLE_ID = 'com.elmapp.mobile';

/** Team ID Apple (Membership) — préfixe de l'App ID dans apple-app-site-association */
export const APPLE_TEAM_ID = process.env.APPLE_TEAM_ID || 'H3USZB5KY7';

/** Chemins ouverts dans l'app — garder aligné avec buyer_app/tool/configure_platforms.py */
export const MOBILE_APP_PATHS = ['/boutique/*', '/services/*', '/track/*'];

/**
 * Où obtenir l'app :
 *   Android : page /telecharger du site (APK), ou NEXT_PUBLIC_ANDROID_DOWNLOAD_URL pour la remplacer
 *             (ex. page Play Store un jour)
 *   iOS     : fiche App Store ; NEXT_PUBLIC_IOS_APP_STORE_URL pour la remplacer
 */
const SITE_URL = (process.env.NEXT_PUBLIC_SITE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
export const ANDROID_DOWNLOAD_URL = process.env.NEXT_PUBLIC_ANDROID_DOWNLOAD_URL || `${SITE_URL}/telecharger`;
export const APP_STORE_URL = process.env.NEXT_PUBLIC_IOS_APP_STORE_URL || 'https://apps.apple.com/app/elm-boutique/id6822231983';

/**
 * Google Play. L'app est en TEST FERMÉ : la fiche publique n'est visible que des
 * testeurs inscrits, donc le bouton mène au lien d'inscription au test (la personne
 * devient testeur puis installe depuis Play). À la sortie publique, remplacer par
 * PLAY_LISTING_URL (ou définir NEXT_PUBLIC_ANDROID_PLAY_URL).
 */
export const PLAY_LISTING_URL = `https://play.google.com/store/apps/details?id=${MOBILE_APP_BUNDLE_ID}`;
const PLAY_CLOSED_TEST_URL =
  'https://play.google.com/apps/test/RQ7qHUPXQ4s/ahAO29uNSjCRs3eBeeNttq6SiaY4bH4ztBFUQUW-N5fmP2uslqfgRTp_8tdjg6I4bzO6OoMKEW1dvCnLUWNvETmD9B';
export const PLAY_STORE_URL = process.env.NEXT_PUBLIC_ANDROID_PLAY_URL || PLAY_CLOSED_TEST_URL;

/** Lien de test fermé (page « Devenir testeur ») plutôt que fiche publique */
export const PLAY_IS_CLOSED_TEST = PLAY_STORE_URL.includes('/apps/test');

/**
 * Où envoyer un utilisateur Android qui veut installer l'app (bandeau des pages
 * boutique, landing, repli de « Ouvrir dans l'app ») : en test fermé, /telecharger
 * (explique « Devenir testeur », APK en secours) ; une fois publique, la fiche Play.
 */
export const ANDROID_INSTALL_URL = PLAY_IS_CLOSED_TEST ? ANDROID_DOWNLOAD_URL : PLAY_STORE_URL;

/** APK Android et son manifeste latest.json, déposés par .github/workflows/mobile-android.yml */
export const ANDROID_RELEASES_URL = `${(process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/$/, '')}/storage/v1/object/public/app-releases/android`;

export type AndroidAbi = 'arm64-v8a' | 'armeabi-v7a' | 'x86_64';

/** android/latest.json — un APK par architecture (--split-per-abi, limite de 50 Mo par fichier) */
export interface AndroidRelease {
  version: string;
  build: number;
  /** APK par défaut (64 bits) */
  apk: string;
  size_bytes: number;
  apks?: Partial<Record<AndroidAbi, { file: string; size_bytes: number }>>;
  published_at: string;
}

/** Identifiant numérique App Store (Smart App Banner de Safari), extrait de APP_STORE_URL */
export const APP_STORE_ID = APP_STORE_URL.match(/id(\d+)/)?.[1] ?? '';

/**
 * Android : ouvre l'app si elle est installée, sinon la page de téléchargement (browser_fallback_url).
 * https://developer.chrome.com/docs/android/intents
 */
export function androidIntentUrl(pageUrl: string): string {
  const url = new URL(pageUrl);
  const fallback = encodeURIComponent(ANDROID_INSTALL_URL);
  return `intent://${url.host}${url.pathname}${url.search}#Intent;scheme=https;package=${MOBILE_APP_BUNDLE_ID};S.browser_fallback_url=${fallback};end`;
}
