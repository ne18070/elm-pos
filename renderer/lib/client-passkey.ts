// Clés d'accès (passkeys) du compte client de l'app ELM Boutique (migration 200).
// Serveur uniquement : utilisé par /api/client-app/passkey/[step].
//
// Relying party = l'hôte principal du site, qui sert /.well-known sans
// redirection (Android y lit assetlinks.json, iOS apple-app-site-association).
// Le changer rend toutes les clés existantes inutilisables : même valeur que
// PASSKEY_RP_ID dans buyer_app/tool/configure_platforms.py.

export const CLIENT_PASSKEY_RP_ID = process.env.CLIENT_PASSKEY_RP_ID || 'www.elm-app.click';
export const CLIENT_PASSKEY_RP_NAME = 'ELM';

/**
 * Origines acceptées dans clientDataJSON :
 *  - iOS (et le web) : https://<rp id>
 *  - Android natif : android:apk-key-hash:<SHA-256 du certificat de signature, base64url>,
 *    une par certificat de ANDROID_SHA256_CERT_FINGERPRINTS (clé Play + clé d'importation /
 *    APK hors Play) — la même liste que /.well-known/assetlinks.json
 */
export function clientPasskeyOrigins(): string[] {
  const android = (process.env.ANDROID_SHA256_CERT_FINGERPRINTS ?? '')
    .split(',')
    .map((f) => f.trim().replace(/:/g, ''))
    .filter((hex) => /^[0-9a-fA-F]{64}$/.test(hex))
    .map((hex) => `android:apk-key-hash:${Buffer.from(hex, 'hex').toString('base64url')}`);
  return [`https://${CLIENT_PASSKEY_RP_ID}`, ...android];
}

/** uuid → 16 octets (identifiant WebAuthn de l'utilisateur = id du compte client) */
export function uuidToBytes(uuid: string): Uint8Array<ArrayBuffer> {
  return new Uint8Array(Buffer.from(uuid.replace(/-/g, ''), 'hex'));
}

export function toBase64Url(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString('base64url');
}

export function fromBase64Url(value: string): Uint8Array<ArrayBuffer> {
  return new Uint8Array(Buffer.from(value, 'base64url'));
}
