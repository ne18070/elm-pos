/* eslint-disable @next/next/no-img-element, jsx-a11y/alt-text -- dessin d'image (satori), pas une page */
import { ImageResponse } from 'next/og';
import type { ReactElement, ReactNode } from 'react';
import jpeg from 'jpeg-js';
import { PNG } from 'pngjs';
import { ARCHIVO_BOLD, ARCHIVO_MEDIUM, ELM_LOGO } from './assets';
import type { ShareItem, ShareShop } from './data';

/**
 * Vignettes 1200×630 des liens partagés. WhatsApp les montre souvent en tout petit :
 * peu de mots, très gros, fond clair.
 * JPEG : WhatsApp n'affiche pas une image trop lourde (une photo en PNG dépasse 1 Mo).
 */
const W = 1200;
const H = 630;
const NAVY = '#23396b';
const BLUE = '#0284c7';
const MUTED = '#5b6478';
const MAX_BYTES = 8_000_000;

/** Photo ou logo de NOTRE stockage seulement (une boutique peut enregistrer n'importe quelle
 *  adresse), en PNG ou JPEG : le moteur de dessin ne lit pas le reste. Sinon null. */
async function loadImage(url: string | null): Promise<string | null> {
  if (!url) return null;
  try {
    const base = process.env.NEXT_PUBLIC_SUPABASE_URL;
    if (!base || new URL(url).origin !== new URL(base).origin) return null;
    const res = await fetch(url, { signal: AbortSignal.timeout(6000), redirect: 'error', next: { revalidate: 86400 } });
    if (!res.ok || Number(res.headers.get('content-length') ?? 0) > MAX_BYTES) return null;
    const bytes = Buffer.from(await res.arrayBuffer());
    const type = bytes[0] === 0xff && bytes[1] === 0xd8 ? 'image/jpeg'
      : bytes.subarray(1, 4).toString('latin1') === 'PNG' ? 'image/png' : null;
    return type && bytes.length <= MAX_BYTES ? `data:${type};base64,${bytes.toString('base64')}` : null;
  } catch {
    return null;
  }
}

function clip(text: string, max: number): string {
  return text.length <= max ? text : `${text.slice(0, max - 1).replace(/\s+\S*$/, '')}…`;
}

/** La taille du titre suit sa longueur */
const titleSize = (text: string, big: number) => (text.length <= 14 ? big : text.length <= 28 ? big * 0.8 : big * 0.62);

function Elm() {
  return (
    <div style={{ display: 'flex', alignItems: 'center', gap: 18 }}>
      <img src={ELM_LOGO} width={76} height={76} />
      <div style={{ display: 'flex', fontSize: 32, color: MUTED }}>ELM Boutique</div>
    </div>
  );
}

function Pill({ children }: { children: string }) {
  return (
    <div style={{ display: 'flex', alignSelf: 'flex-start', background: BLUE, color: '#ffffff', borderRadius: 999, padding: '14px 34px', fontSize: 38, fontWeight: 800 }}>
      {children}
    </div>
  );
}

/** Texte à gauche ; à droite la photo bord à bord, sinon le logo entier */
function Split({ photo, logo, children }: { photo: string | null; logo: string | null; children: ReactNode }) {
  return (
    <div style={{ width: W, height: H, display: 'flex', background: '#ffffff', fontFamily: 'Archivo', color: NAVY }}>
      <div style={{ display: 'flex', flexDirection: 'column', justifyContent: 'space-between', width: 660, padding: '44px 40px 40px 64px' }}>
        {children}
        <Elm />
      </div>
      <div style={{ display: 'flex', width: 540, height: H, alignItems: 'center', justifyContent: 'center', background: '#e0f0fa' }}>
        {photo
          ? <img src={photo} width={540} height={H} style={{ objectFit: 'cover' }} />
          : <img src={logo ?? ELM_LOGO} width={380} height={380} style={{ objectFit: 'contain' }} />}
      </div>
    </div>
  );
}

export async function shopCard(shop: ShareShop, services: boolean): Promise<Response> {
  const [photo, logo] = await Promise.all([services ? null : loadImage(shop.cover), loadImage(shop.logo)]);
  const name = clip(shop.name, 50);
  // Un nom long prend trois lignes : l'adresse laisse la place (elle est aussi dans le texte du lien)
  const address = shop.address && name.length <= 28 ? clip(shop.address, 34) : null;
  return render(
    <Split photo={photo} logo={logo}>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 20 }}>
        {photo && logo ? <img src={logo} width={96} height={96} style={{ objectFit: 'contain' }} /> : null}
        <div style={{ display: 'flex', fontSize: titleSize(name, 96), fontWeight: 800, lineHeight: 1.05 }}>{name}</div>
        {address ? <div style={{ display: 'flex', fontSize: 34, color: MUTED }}>{address}</div> : null}
        <Pill>{services ? 'Faire une demande' : 'Commander en ligne'}</Pill>
      </div>
    </Split>,
  );
}

export async function itemCard(shop: ShareShop, item: ShareItem): Promise<Response> {
  const photo = await loadImage(item.photo);
  const logo = photo ? null : await loadImage(shop.logo);
  const name = clip(item.name, 60);
  return render(
    <Split photo={photo} logo={logo}>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 26 }}>
        <div style={{ display: 'flex', fontSize: 34, color: MUTED }}>{clip(shop.name, 34)}</div>
        <div style={{ display: 'flex', fontSize: titleSize(name, 84), fontWeight: 800, lineHeight: 1.08 }}>{name}</div>
        {/* L'espace fine des milliers n'est pas dans la police embarquée */}
        <Pill>{item.price.replace(/\u202f/g, '\u00a0')}</Pill>
      </div>
    </Split>,
  );
}

/** Vignettes fixes : l'app (acheteur) et ELM (commerçant) */
function Banner({ title, subtitle, pill }: { title: string; subtitle: string; pill: string }) {
  return (
    <div style={{ width: W, height: H, display: 'flex', background: '#ffffff', fontFamily: 'Archivo', color: NAVY }}>
      <div style={{ display: 'flex', width: 440, height: H, alignItems: 'center', justifyContent: 'center', background: '#e0f0fa' }}>
        <img src={ELM_LOGO} width={340} height={340} />
      </div>
      <div style={{ display: 'flex', flexDirection: 'column', justifyContent: 'center', gap: 30, width: 760, padding: '0 50px 0 60px' }}>
        <div style={{ display: 'flex', fontSize: 78, fontWeight: 800, lineHeight: 1.06 }}>{title}</div>
        <div style={{ display: 'flex', fontSize: 38, color: MUTED, lineHeight: 1.3 }}>{subtitle}</div>
        <Pill>{pill}</Pill>
      </div>
    </div>
  );
}

export const appCard = () => render(
  <Banner title="Commandez près de chez vous" subtitle="Boutiques et services, dans l’app ELM Boutique" pill="Télécharger gratuitement" />,
);

export const elmCard = () => render(
  <Banner title="Gérez votre commerce simplement" subtitle="Caisse, stock, comptabilité et livraisons" pill="Essai gratuit 7 jours" />,
);

async function render(card: ReactElement): Promise<Response> {
  const png = await new ImageResponse(card, {
    width: W, height: H,
    fonts: [
      { name: 'Archivo', data: Buffer.from(ARCHIVO_MEDIUM, 'base64'), weight: 500 },
      { name: 'Archivo', data: Buffer.from(ARCHIVO_BOLD, 'base64'), weight: 800 },
    ],
  }).arrayBuffer();
  const { data, width, height } = PNG.sync.read(Buffer.from(png));
  const jpg = jpeg.encode({ data, width, height }, 85).data;
  return new Response(new Uint8Array(jpg), { headers: { 'Content-Type': 'image/jpeg' } });
}
