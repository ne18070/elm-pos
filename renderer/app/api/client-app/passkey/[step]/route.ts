import { NextRequest, NextResponse } from 'next/server';
import {
  generateAuthenticationOptions,
  generateRegistrationOptions,
  verifyAuthenticationResponse,
  verifyRegistrationResponse,
  type AuthenticationResponseJSON,
  type RegistrationResponseJSON,
} from '@simplewebauthn/server';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import {
  CLIENT_PASSKEY_RP_ID,
  CLIENT_PASSKEY_RP_NAME,
  clientPasskeyOrigins,
  fromBase64Url,
  toBase64Url,
  uuidToBytes,
} from '@/lib/client-passkey';

export const runtime = 'nodejs';

/**
 * Clé d'accès (passkey) du compte client de l'app ELM Boutique (migration 200).
 *
 *   register-options / register-verify   ajoute une clé au compte du téléphone
 *                                        (identifié par son secret, comme les RPC client_app_*)
 *   login-options / login-verify         un téléphone rejoint le compte de la clé choisie
 *                                        (nouveau téléphone, réinstallation)
 *
 * Vérification de l'utilisateur (empreinte, visage, code du téléphone) EXIGÉE :
 * la clé d'accès est une méthode forte (elle déconnecte les téléphones entrés
 * par SMS, migration 201) ; un téléphone déverrouillé ne doit pas suffire. Les
 * gestionnaires Google et iCloud la font toujours : aucun client légitime gêné.
 *
 * Pas de session Supabase : l'app acheteur reste anonyme. La clé service ne sert
 * qu'après vérification du secret ou de la signature WebAuthn.
 */

type Admin = ReturnType<typeof getSupabaseAdmin>;

const CHALLENGE_TTL_MS = 5 * 60 * 1000;

function error(message: string, status = 400) {
  return NextResponse.json({ error: message }, { status });
}

/** Limite par IP (comptes et clés à deviner) : 30 essais / 10 min et par étape */
async function allowed(admin: Admin, req: NextRequest, step: string): Promise<boolean> {
  const ip = req.headers.get('x-forwarded-for')?.split(',')[0]?.trim();
  if (!ip) return true;
  const { data } = await admin.rpc('check_rate_limit', {
    p_key: `client_passkey:${step}:${ip}`,
    p_max_count: 30,
    p_window_seconds: 600,
  });
  return data !== false;
}

/** Récupéré par SMS il y a moins de 14 jours (migration 201, même règle que les triggers) */
function underWatch(smsRecoveredAt: string | null | undefined): boolean {
  return !!smsRecoveredAt && Date.now() - new Date(smsRecoveredAt).getTime() < 14 * 24 * 60 * 60 * 1000;
}

/** Compte du téléphone (secret de l'app) ; null si inconnu */
async function accountOf(admin: Admin, secret: unknown): Promise<string | null> {
  if (typeof secret !== 'string' || secret.length < 32) return null;
  const { data, error: rpcError } = await admin.rpc('_client_app_account_id', { p_secret: secret });
  if (rpcError || typeof data !== 'string') return null;
  return data;
}

/** Défi à usage unique : lu puis supprimé, refusé s'il a expiré ou ne correspond pas */
async function consumeChallenge(
  admin: Admin,
  id: unknown,
  kind: 'register' | 'authenticate',
  accountId: string | null,
): Promise<string | null> {
  if (typeof id !== 'string') return null;
  const { data } = await admin
    .from('client_passkey_challenges')
    .delete()
    .eq('id', id)
    .eq('kind', kind)
    .select('challenge, account_id, expires_at')
    .maybeSingle();
  if (!data) return null;
  if (new Date(data.expires_at as string).getTime() < Date.now()) return null;
  if (kind === 'register' && data.account_id !== accountId) return null;
  return data.challenge as string;
}

async function saveChallenge(
  admin: Admin,
  kind: 'register' | 'authenticate',
  challenge: string,
  accountId: string | null,
): Promise<string | null> {
  // Ménage : défis expirés (jamais terminés) de plus d'une heure
  await admin
    .from('client_passkey_challenges')
    .delete()
    .lt('expires_at', new Date(Date.now() - 60 * 60 * 1000).toISOString());
  const { data } = await admin
    .from('client_passkey_challenges')
    .insert({
      kind,
      challenge,
      account_id: accountId,
      expires_at: new Date(Date.now() + CHALLENGE_TTL_MS).toISOString(),
    })
    .select('id')
    .single();
  return (data?.id as string | undefined) ?? null;
}

async function registerOptions(admin: Admin, body: Record<string, unknown>) {
  const accountId = await accountOf(admin, body.secret);
  if (!accountId) return error('Compte client introuvable', 404);

  const [{ data: account }, { data: existing }] = await Promise.all([
    admin.from('client_accounts').select('display_name, sms_recovered_at').eq('id', accountId).single(),
    admin.from('client_account_passkeys').select('credential_id, transports').eq('account_id', accountId),
  ]);
  if (underWatch(account?.sms_recovered_at as string | null | undefined)) {
    return error(
      'Compte récupéré par SMS il y a moins de 14 jours : les clés d’accès ne peuvent pas être ajoutées pour l’instant, par sécurité.',
      409,
    );
  }
  const name = (account?.display_name as string | undefined) || 'Client ELM';

  const options = await generateRegistrationOptions({
    rpName: CLIENT_PASSKEY_RP_NAME,
    rpID: CLIENT_PASSKEY_RP_ID,
    // Le nom du client, jamais son numéro : visible dans le gestionnaire de mots de passe
    userName: name,
    userDisplayName: name,
    userID: uuidToBytes(accountId),
    attestationType: 'none',
    // Une seule clé par gestionnaire : le téléphone refuse d'en créer une seconde
    excludeCredentials: (existing ?? []).map((p) => ({
      id: p.credential_id as string,
      transports: (p.transports as string[] | null) ?? undefined,
    })),
    authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
  });

  const challengeId = await saveChallenge(admin, 'register', options.challenge, accountId);
  if (!challengeId) return error('Enregistrement impossible', 500);
  return NextResponse.json({ challengeId, options });
}

async function registerVerify(admin: Admin, body: Record<string, unknown>) {
  const accountId = await accountOf(admin, body.secret);
  if (!accountId) return error('Compte client introuvable', 404);
  const expectedChallenge = await consumeChallenge(admin, body.challengeId, 'register', accountId);
  if (!expectedChallenge) return error('Demande expirée. Recommencez.', 410);

  let verification;
  try {
    verification = await verifyRegistrationResponse({
      response: body.credential as RegistrationResponseJSON,
      expectedChallenge,
      expectedOrigin: clientPasskeyOrigins(),
      expectedRPID: CLIENT_PASSKEY_RP_ID,
      requireUserVerification: true,
    });
  } catch (e) {
    console.warn('[client-passkey] register', e instanceof Error ? e.message : e);
    return error('Clé d’accès refusée.', 400);
  }
  if (!verification.verified) return error('Clé d’accès refusée.', 400);

  const { credential, aaguid, credentialBackedUp } = verification.registrationInfo;
  const label = typeof body.name === 'string' ? body.name.trim().slice(0, 80) : '';
  const { data: saved, error: insertError } = await admin
    .from('client_account_passkeys')
    .insert({
      account_id: accountId,
      credential_id: credential.id,
      public_key: toBase64Url(credential.publicKey),
      counter: credential.counter,
      transports: credential.transports ?? [],
      aaguid,
      backed_up: credentialBackedUp,
      name: label || 'Clé d’accès',
    })
    .select('id, name, backed_up, created_at')
    .single();
  if (insertError) {
    // Même clé déjà enregistrée (double toucher)
    if (insertError.code === '23505') return error('Cette clé d’accès est déjà enregistrée.', 409);
    if (insertError.hint === 'under_watch') return error(insertError.message, 409);
    return error('Enregistrement impossible', 500);
  }
  return NextResponse.json({ passkey: saved });
}

async function loginOptions(admin: Admin) {
  // Pas de liste de clés : le téléphone propose celles qu'il a pour ce domaine
  // (clés « découvrables »), le compte est connu une fois la clé choisie
  const options = await generateAuthenticationOptions({
    rpID: CLIENT_PASSKEY_RP_ID,
    userVerification: 'required',
  });
  const challengeId = await saveChallenge(admin, 'authenticate', options.challenge, null);
  if (!challengeId) return error('Connexion impossible', 500);
  return NextResponse.json({ challengeId, options });
}

async function loginVerify(admin: Admin, body: Record<string, unknown>) {
  if (typeof body.secret !== 'string' || body.secret.length < 32) return error('Téléphone non identifié');
  const response = body.credential as AuthenticationResponseJSON | undefined;
  if (!response || typeof response.id !== 'string') return error('Clé d’accès manquante');
  const expectedChallenge = await consumeChallenge(admin, body.challengeId, 'authenticate', null);
  if (!expectedChallenge) return error('Demande expirée. Recommencez.', 410);

  const { data: passkey } = await admin
    .from('client_account_passkeys')
    .select('id, account_id, credential_id, public_key, counter, transports')
    .eq('credential_id', response.id)
    .maybeSingle();
  if (!passkey) {
    // Clé supprimée du compte (ou compte supprimé) mais restée dans le gestionnaire
    return error('Cette clé d’accès n’est plus rattachée à un compte ELM. Utilisez un code de transfert ou de secours.', 404);
  }

  let verification;
  try {
    verification = await verifyAuthenticationResponse({
      response,
      expectedChallenge,
      expectedOrigin: clientPasskeyOrigins(),
      expectedRPID: CLIENT_PASSKEY_RP_ID,
      credential: {
        id: passkey.credential_id as string,
        publicKey: fromBase64Url(passkey.public_key as string),
        counter: Number(passkey.counter),
        transports: (passkey.transports as string[] | null) ?? undefined,
      },
      requireUserVerification: true,
    });
  } catch (e) {
    console.warn('[client-passkey] login', e instanceof Error ? e.message : e);
    return error('Clé d’accès refusée.', 400);
  }
  if (!verification.verified) return error('Clé d’accès refusée.', 400);

  await admin
    .from('client_account_passkeys')
    .update({ counter: verification.authenticationInfo.newCounter, last_used_at: new Date().toISOString() })
    .eq('id', passkey.id);

  const platform = body.platform === 'android' || body.platform === 'ios' ? body.platform : null;
  const fcmToken = typeof body.fcmToken === 'string' && body.fcmToken.length >= 20 ? body.fcmToken : null;
  // La clé d'accès est une méthode forte : elle l'emporte sur une récupération
  // par SMS (SIM détournée) — téléphones entrés par SMS déconnectés, SMS bloqué.
  // Rattachement et effets en une transaction (_client_app_strong_attach,
  // migration 201) : jamais l'un sans l'autre.
  const { data: attached, error: attachError } = await admin.rpc('_client_app_strong_attach', {
    p_secret: body.secret,
    p_account: passkey.account_id,
    p_fcm_token: fcmToken,
    p_platform: platform,
  });
  if (attachError) {
    // Ancien compte de ce téléphone récupéré par SMS il y a moins de 14 jours :
    // il ne peut pas être fusionné (migration 201), le message le dit
    if (attachError.hint === 'under_watch') return error(attachError.message, 409);
    console.warn('[client-passkey] attach', attachError.message);
    return error('Connexion impossible', 500);
  }
  return NextResponse.json(attached as object);
}

export async function POST(req: NextRequest, { params }: { params: { step: string } }) {
  const body = (await req.json().catch(() => null)) as Record<string, unknown> | null;
  if (!body || typeof body !== 'object') return error('Requête invalide');

  const admin = getSupabaseAdmin();
  if (!(await allowed(admin, req, params.step))) {
    return error('Trop de tentatives. Réessayez dans quelques minutes.', 429);
  }

  switch (params.step) {
    case 'register-options':
      return registerOptions(admin, body);
    case 'register-verify':
      return registerVerify(admin, body);
    case 'login-options':
      return loginOptions(admin);
    case 'login-verify':
      return loginVerify(admin, body);
    default:
      return error('Étape inconnue', 404);
  }
}
