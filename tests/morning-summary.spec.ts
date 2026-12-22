import { test, expect } from '@playwright/test';
import { morningSummaryText, weekComparison, type MorningSummary } from '../renderer/lib/morning-summary';

// Intl insère des espaces insécables : comparer sur des espaces simples
const plain = (s: string | undefined) => (s ?? '').replace(/[\u00a0\u202f]/g, ' ');

const base: MorningSummary = {
  business_id: 'b1',
  business_name: 'Awa Couture',
  currency: 'XOF',
  day: '2026-12-23',
  yesterday: '2026-12-22',
  sales_total: 0,
  sales_count: 0,
  last_week_total: 0,
  orders_todo: 0,
  appointments_todo: 0,
  reviews_todo: 0,
  problems_todo: 0,
  pick: null,
};

test.describe('résumé du matin des boutiques', () => {
  test('ventes d’hier en titre, comparées au même jour de la semaine passée', () => {
    const text = morningSummaryText(
      { ...base, sales_total: 87500, sales_count: 12, last_week_total: 70000, orders_todo: 3 },
      true,
    );
    expect(plain(text?.title)).toBe('☀️ Hier : 87 500 F CFA · 12 ventes');
    expect(text?.body).toBe('+25 % par rapport à mardi dernier · 3 commandes à traiter.');
    expect(text?.appPath).toBe('/partenaire/commandes?business=b1');
  });

  test('sans le droit de voir les ventes : aucun montant', () => {
    const text = morningSummaryText(
      { ...base, sales_total: 87500, sales_count: 12, last_week_total: 70000, pick: { kind: 'product', id: 'p1', name: 'Robe wax' } },
      false,
    );
    expect(text?.title).toBe('☀️ Bonjour, Awa Couture');
    expect(plain(text?.body)).not.toMatch(/87 500|%/);
    expect(text?.body).toBe('À la une aujourd’hui : « Robe wax », à partager en statut WhatsApp.');
    // Lien direct du produit : 1.3.0 ouvre sa fiche (« Partager »), les nouvelles versions la carte
    expect(text?.appPath).toBe('/boutique/b1?produit=p1&a_la_une=1');
  });

  test('pas de vente hier : « À la une » est proposé pour relancer (prestation comprise)', () => {
    const text = morningSummaryText({ ...base, pick: { kind: 'service', id: 's1', name: 'Vidange' } }, true);
    expect(text?.title).toBe('☀️ Bonjour, Awa Couture');
    expect(text?.body).toBe('Pas de vente hier : partagez « Vidange » en statut WhatsApp aujourd’hui.');
    expect(text?.appPath).toBe('/services/b1?prestation=s1&a_la_une=1');
  });

  test('singuliers et pluriels', () => {
    const text = morningSummaryText(
      { ...base, sales_total: 5000, sales_count: 1, appointments_todo: 1, reviews_todo: 2, problems_todo: 1 },
      true,
    );
    expect(plain(text?.title)).toBe('☀️ Hier : 5 000 F CFA · 1 vente');
    expect(text?.body).toBe('1 rendez-vous à confirmer · 1 problème client à régler · 2 avis sans réponse.');
    expect(text?.appPath).toBe('/partenaire/commandes?business=b1');
  });

  test('rien à dire : pas de push', () => {
    expect(morningSummaryText(base, true)).toBeNull();
    expect(morningSummaryText({ ...base, sales_total: 5000, sales_count: 1 }, false)).toBeNull();
  });

  test('boutique sans vente : un coup de pouce, qui ouvre le bon écran', () => {
    const empty = morningSummaryText({ ...base, tip: 'first_offer' }, true);
    expect(empty?.title).toBe('☀️ Bonjour, Awa Couture');
    expect(empty?.body).toMatch(/^Votre boutique est encore vide/);
    // « livraisons » : chemin que 1.3.0 ouvre sans changer d'onglet ; « ecran » pour les nouvelles versions
    expect(empty?.appPath).toBe('/partenaire/livraisons?business=b1&ecran=catalogue');

    expect(morningSummaryText({ ...base, tip: 'add_phone' }, false)?.appPath).toBe('/partenaire/livraisons?business=b1&ecran=ma-boutique');
    const invite = morningSummaryText({ ...base, tip: 'invite_clients' }, true);
    expect(invite?.appPath).toBe('/partenaire/livraisons?business=b1&ecran=inviter');
    expect(invite?.body).toContain('« Inviter mes clients »');
    expect(morningSummaryText({ ...base, tip: 'share_shop' }, true)?.body).toContain('« Partager sur WhatsApp »');

    const share = morningSummaryText({ ...base, tip: 'share_pick', pick: { kind: 'product', id: 'p1', name: 'Robe wax' } }, true);
    expect(share?.body).toBe('Faites-vous connaître : partagez « Robe wax » en statut WhatsApp aujourd’hui, avec le lien pour commander.');
    expect(share?.appPath).toBe('/boutique/b1?produit=p1&a_la_une=1');
  });

  test('coup de pouce : ce qui attend la boutique passe d’abord', () => {
    const text = morningSummaryText({ ...base, tip: 'add_photo', appointments_todo: 1 }, true);
    expect(text?.body).toBe('1 rendez-vous à confirmer. Vos produits n’ont pas encore de photo. Touchez un produit pour en ajouter une : un produit avec photo se vend bien mieux.');
    expect(text?.appPath).toBe('/partenaire/rendez-vous?business=b1');
  });

  test('ventes seulement : lien neutre, l’espace s’ouvre sur la boutique', () => {
    const text = morningSummaryText({ ...base, sales_total: 5000, sales_count: 1 }, true);
    expect(text?.appPath).toBe('/partenaire/livraisons?business=b1');
  });

  test('comparaison', () => {
    expect(weekComparison(100, 0, '2026-12-22')).toBeNull();
    expect(weekComparison(100, 100, '2026-12-22')).toBe('Comme mardi dernier');
    expect(weekComparison(50, 100, '2026-12-22')).toBe('-50 % par rapport à mardi dernier');
  });
});
