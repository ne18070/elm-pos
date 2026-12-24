import { findPublicBusinessWithOptional } from './public-business-ref';

export interface PublicBusinessInfo {
  id: string;
  name: string;
  logo_url: string | null;
  currency: string;
  phone: string | null;
  address: string | null;
  /** Présentation saisie par le partenaire (migration 181) — absente avant */
  description?: string | null;
  /** Position sur la carte (migration 214) ; null = pas indiquée */
  latitude?: number | null;
  longitude?: number | null;
  timezone?: string | null;
  /** Horaires (migration 264) : à lire avec parseOpeningHours */
  opening_hours?: unknown;
}

export async function getPublicBusinessInfo(businessRef: string): Promise<PublicBusinessInfo | null> {
  return findPublicBusinessWithOptional<PublicBusinessInfo>(
    businessRef,
    'id, name, logo_url, currency, phone, address, timezone',
    ['description', 'latitude, longitude', 'opening_hours'],
  );
}
