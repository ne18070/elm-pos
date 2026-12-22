import { test, expect } from '@playwright/test';
import { productThumbUrl } from '../renderer/lib/product-thumb';

// Même cas que buyer_app/test/product_thumbnail_test.dart : la règle est partagée
const base = 'https://x.supabase.co/storage/v1/object/public/product-images/biz/1717';

test.describe('miniature des photos produit', () => {
  test('photo du bucket : miniature JPEG à côté', () => {
    expect(productThumbUrl(`${base}.jpg`)).toBe(`${base}_thumb.jpg`);
    expect(productThumbUrl(`${base}.JPEG`)).toBe(`${base}_thumb.jpg`);
    expect(productThumbUrl(`${base}.png`)).toBe(`${base}_thumb.jpg`);
    expect(productThumbUrl(`${base}.webp?t=3`)).toBe(`${base}_thumb.jpg`);
  });

  test('autre image : pas de miniature', () => {
    expect(productThumbUrl(null)).toBeNull();
    expect(productThumbUrl(`${base}_thumb.jpg`)).toBeNull();
    expect(productThumbUrl(`${base}.gif`)).toBeNull();
    expect(productThumbUrl('https://x.supabase.co/storage/v1/object/public/business-logos/biz/logo.jpg')).toBeNull();
    expect(productThumbUrl('https://exemple.com/photo.jpg')).toBeNull();
  });
});
