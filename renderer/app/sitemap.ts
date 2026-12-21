import type { MetadataRoute } from 'next';
import { supabasePublic as db } from '@services/supabase/public-client';
import { isStaticExport } from '@/lib/share/data';

const BASE_URL = 'https://www.elm-app.click';

// Une boutique ajoutée à l'annuaire apparaît dans l'heure
export const revalidate = 3600;

interface DirectoryRow {
  id: string; public_slug: string | null; has_products: boolean; has_services: boolean;
}

/** Boutiques de l'annuaire, avec la même adresse que leur page canonique (lib/share) */
async function directory(): Promise<MetadataRoute.Sitemap> {
  if (isStaticExport) return [];
  const pages: MetadataRoute.Sitemap = [];
  const size = 100; // maximum de la RPC
  try {
    for (let offset = 0; offset < 20_000; offset += size) {
      const { data, error } = await db.rpc('list_directory_businesses', { p_limit: size, p_offset: offset });
      if (error) throw new Error(error.message);
      const rows = (data ?? []) as DirectoryRow[];
      for (const b of rows) {
        const ref = encodeURIComponent(b.public_slug || b.id);
        if (b.has_products) pages.push({ url: `${BASE_URL}/boutique/${ref}`, changeFrequency: 'weekly', priority: 0.7 });
        if (b.has_services) pages.push({ url: `${BASE_URL}/services/${ref}`, changeFrequency: 'weekly', priority: 0.7 });
      }
      if (rows.length < size) break;
    }
  } catch (e) {
    // Un plan incomplet vaut mieux qu'une erreur : il est relu dans l'heure
    console.error('[sitemap]', e instanceof Error ? e.message : e);
  }
  return pages;
}

export default async function sitemap(): Promise<MetadataRoute.Sitemap> {
  return [
    { url: BASE_URL, changeFrequency: 'weekly', priority: 1.0 },
    { url: `${BASE_URL}/subscribe`, changeFrequency: 'monthly', priority: 0.9 },
    { url: `${BASE_URL}/telecharger`, changeFrequency: 'monthly', priority: 0.8 },
    ...(await directory()),
    { url: `${BASE_URL}/privacy`, changeFrequency: 'yearly', priority: 0.3 },
    { url: `${BASE_URL}/conditions`, changeFrequency: 'yearly', priority: 0.3 },
  ];
}
