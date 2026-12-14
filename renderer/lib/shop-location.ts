/** Itinéraire vers la boutique (position de la migration 214), null si elle manque */
export function shopDirectionsUrl(
  shop: { latitude?: number | null; longitude?: number | null } | null | undefined,
): string | null {
  return shop?.latitude != null && shop.longitude != null
    ? `https://www.google.com/maps/dir/?api=1&destination=${shop.latitude},${shop.longitude}`
    : null;
}

/** « 14.69280, -17.44670 » (copié depuis Google Maps) ; null si ce n'est pas un point valide */
export function parseCoordinates(text: string): { latitude: number; longitude: number } | null {
  const m = text.trim().match(/^\(?(-?\d{1,2}(?:\.\d+)?)\s*[,;\s]\s*(-?\d{1,3}(?:\.\d+)?)\)?$/);
  if (!m) return null;
  const latitude = Number(m[1]);
  const longitude = Number(m[2]);
  if (Math.abs(latitude) > 90 || Math.abs(longitude) > 180 || (latitude === 0 && longitude === 0)) return null;
  return { latitude, longitude };
}
