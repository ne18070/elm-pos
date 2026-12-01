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
}

export async function getPublicBusinessInfo(businessRef: string): Promise<PublicBusinessInfo | null> {
  return findPublicBusinessWithOptional<PublicBusinessInfo>(
    businessRef,
    'id, name, logo_url, currency, phone, address',
    ['description'],
  );
}
