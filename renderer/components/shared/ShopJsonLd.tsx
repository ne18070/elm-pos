import { shopJsonLd } from '@/lib/share/metadata';
import type { ShopKind } from '@/lib/share/data';

/** Données structurées d'une boutique de l'annuaire, pour Google */
export async function ShopJsonLd({ kind, shopRef }: { kind: ShopKind; shopRef: string }) {
  const json = await shopJsonLd(kind, shopRef);
  return json ? <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: json }} /> : null;
}
