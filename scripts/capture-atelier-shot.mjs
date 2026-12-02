#!/usr/bin/env node
/**
 * Capture de l'Atelier (/services) pour la landing (« Vous êtes : Atelier & services »).
 *
 * Usage (depuis la racine du repo) :
 *   ELM_EMAIL=... ELM_PASSWORD=... node scripts/capture-atelier-shot.mjs
 *   Options : ELM_BASE_URL (défaut https://www.elm-app.click), ELM_PATH (défaut /services)
 *
 * Le compte doit avoir un établissement avec le module Prestations et quelques ordres
 * de travail fictifs : l'image est publique, aucune donnée de vrai client ne doit y figurer.
 *
 * Écrit renderer/public/screenshots/34-atelier.webp (1600 × 1000, même format que les
 * autres captures de la landing) et 34-atelier.png (pleine résolution, pour vérifier — à supprimer ensuite, inutile dans le site).
 * Si Chromium manque : npx playwright install chromium
 */

import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import sharp from 'sharp';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const OUT = path.join(ROOT, 'renderer', 'public', 'screenshots');
const BASE = (process.env.ELM_BASE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
const ROUTE = process.env.ELM_PATH || '/services';
const { ELM_EMAIL: email, ELM_PASSWORD: password } = process.env;

if (!email || !password) {
  console.error('Renseignez ELM_EMAIL et ELM_PASSWORD (compte avec des données d’atelier fictives).');
  process.exit(1);
}

const browser = await chromium.launch({ headless: true });
try {
  // 1440 × 900 en ×2 : ratio 16/10, redimensionné en 1600 × 1000 comme les autres captures
  const context = await browser.newContext({
    viewport: { width: 1440, height: 900 },
    deviceScaleFactor: 2,
    colorScheme: 'dark',
  });
  // Thème sombre, comme les autres captures de la landing (store zustand 'elm-pos-theme')
  await context.addInitScript(() => {
    localStorage.setItem('elm-pos-theme', JSON.stringify({ state: { theme: 'dark' }, version: 0 }));
  });
  const page = await context.newPage();
  page.setDefaultTimeout(90_000);

  await page.goto(`${BASE}/login`, { waitUntil: 'domcontentloaded' });
  await page.fill('#email', email);
  await page.fill('#password', password);
  await page.click('button[type="submit"]');
  await page.waitForFunction(() => location.pathname !== '/login', null, { timeout: 60_000 }).catch(async () => {
    const msg = await page.locator('[role="alert"], .text-status-error').first().textContent().catch(() => null);
    throw new Error(`Connexion refusée${msg ? ` : ${msg.trim()}` : ''}`);
  });

  await page.goto(`${BASE}${ROUTE}`, { waitUntil: 'networkidle' });
  await page.waitForTimeout(3_000); // données + animations

  // Fenêtres d'accueil (Alertes, Nouveautés) et bandeau des notifications : hors capture
  for (let round = 0; round < 4; round++) {
    let closed = false;
    for (const name of [/^Compris$/, /^J.ai compris$/]) {
      const button = page.getByRole('button', { name }).first();
      if (await button.isVisible().catch(() => false)) {
        await button.click();
        closed = true;
        await page.waitForTimeout(600);
      }
    }
    if (!closed) break;
  }
  await page.keyboard.press('Escape');
  const banner = page.getByText(/Recevez une alerte quand un client/).first();
  if (await banner.isVisible().catch(() => false)) {
    await banner.locator('xpath=ancestor::div[.//button][1]').locator('button').last().click().catch(() => {});
  }
  await page.waitForTimeout(1_000);
  if (!page.url().includes(ROUTE.split('?')[0])) {
    throw new Error(`Redirigé vers ${page.url()} : ce compte n'a pas le module Prestations.`);
  }

  const png = path.join(OUT, '34-atelier.png');
  const webp = path.join(OUT, '34-atelier.webp');
  await page.screenshot({ path: png });
  await sharp(png).resize(1600, 1000).webp({ quality: 82 }).toFile(webp);
  console.log(`OK : ${path.relative(ROOT, webp)} (1600 × 1000) — vérifiez ${path.relative(ROOT, png)} avant de publier.`);
} finally {
  await browser.close();
}
