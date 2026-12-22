import { supabase } from './client';
import { switchBusiness } from './business';
// eslint-disable-next-line @typescript-eslint/no-explicit-any
import { logAction } from './logger';
import { q } from './q';
import type { Product, Category, StockMovement } from '../../types';

// ─── Categories ───────────────────────────────────────────────────────────────

export async function getCategories(businessId: string): Promise<Category[]> {
  return q<Category[]>(
    supabase.from('categories').select('*').eq('business_id', businessId).order('sort_order'),
  );
}

export async function createCategory(
  category: Omit<Category, 'id' | 'created_at'>
): Promise<Category> {
  return q<Category>(supabase.from('categories').insert(category).select().single());
}

export async function updateCategory(
  id: string,
  updates: Partial<Category>
): Promise<Category> {
  return q<Category>(
    supabase.from('categories').update(updates).eq('id', id).select().single(),
  );
}

export async function deleteCategory(id: string): Promise<void> {
  await q(supabase.from('categories').delete().eq('id', id));
}

// ─── Products ─────────────────────────────────────────────────────────────────

export interface GetProductsOptions {
  /** Inclure les produits archivés (is_active = false). Défaut : false. */
  includeInactive?: boolean;
}

export async function getProducts(
  businessId: string,
  opts: GetProductsOptions = {},
): Promise<Product[]> {
  let query = supabase
    .from('products')
    .select('*, category:categories(*)')
    .eq('business_id', businessId);

  if (!opts.includeInactive) {
    query = query.eq('is_active', true);
  }

  return q<Product[]>(query.order('name') as never);
}

export async function getProductByBarcode(
  businessId: string,
  barcode: string
): Promise<Product | null> {
  // `.limit(1)` plutôt que `.single()` : robuste si d'anciennes données
  // contiennent encore un code-barres en doublon (l'index unique ne couvre
  // que les écritures futures).
  const { data, error } = await supabase
    .from('products')
    .select('*, category:categories(*)')
    .eq('business_id', businessId)
    .eq('barcode', barcode)
    .eq('is_active', true)
    .order('updated_at', { ascending: false })
    .limit(1);

  if (error || !data || data.length === 0) return null;
  return data[0] as unknown as Product;
}

/** Détecte une violation d'unicité du code-barres remontée par Postgres. */
function isBarcodeConflict(err: unknown): boolean {
  const msg = (err instanceof Error ? err.message : String(err)).toLowerCase();
  return msg.includes('idx_products_barcode_unique')
    || (msg.includes('duplicate key') && msg.includes('barcode'));
}

const BARCODE_CONFLICT_MESSAGE =
  'Ce code-barres est déjà utilisé par un autre produit actif.';

/**
 * Établissement que la RLS (get_user_business_id) autorise en écriture pour CETTE
 * requête : celui de l'en-tête x-business-id si le compte en est membre, sinon celui
 * de la session (migration 259), sinon le profil. Celui d'un produit affiché peut
 * être périmé (store persisté depuis une autre session/un autre compte).
 */
async function getActiveBusinessId(): Promise<string | null> {
  const { data, error } = await supabase.rpc('get_user_business_id');
  if (error) throw new Error(error.message);
  return (data as string | null | undefined) ?? null;
}

const OTHER_BUSINESS_MESSAGE =
  "Ce produit appartient à un autre établissement que celui de votre session. Déconnectez-vous puis reconnectez-vous.";

/**
 * Établissement affiché (celui du produit modifié/supprimé) ≠ établissement actif :
 * la RLS ignorerait l'écriture. On le choisit pour cette session (switchBusiness,
 * sans toucher au profil des autres postes ; refusé si non membre), puis on vérifie
 * qu'il est bien retenu — l'en-tête de la boutique affichée l'emporte sinon.
 */
async function alignActiveBusiness(shownBizId: string | null | undefined): Promise<void> {
  if (!shownBizId) return;
  const activeBizId = await getActiveBusinessId().catch(() => null);
  if (!activeBizId || shownBizId === activeBizId) return;
  try {
    await switchBusiness(shownBizId, { profileBusinessId: activeBizId });
  } catch {
    throw new Error(OTHER_BUSINESS_MESSAGE);
  }
  const after = await getActiveBusinessId().catch(() => shownBizId);
  if (after !== shownBizId) throw new Error(OTHER_BUSINESS_MESSAGE);
}

export async function createProduct(
  product: Omit<Product, 'id' | 'created_at' | 'updated_at' | 'category'>
): Promise<Product> {
  // Toujours l'établissement actif de la RLS : sinon elle refuse (« pas les droits »)
  // dès que le store affiche un autre établissement
  const activeBizId = await getActiveBusinessId().catch(() => null);
  const businessId = activeBizId ?? product.business_id;
  const payload = businessId === product.business_id
    ? product
    // Catégorie choisie dans la liste d'un autre établissement : on ne la garde pas
    : { ...product, business_id: businessId, category_id: undefined };

  let created: Product;
  try {
    created = await q<Product>(
      supabase
        .from('products')
        .insert(payload as never)
        .select('*, category:categories(*)')
        .single() as never,
    );
  } catch (err) {
    if (isBarcodeConflict(err)) throw new Error(BARCODE_CONFLICT_MESSAGE);
    throw err;
  }
  logAction({
    business_id: created.business_id,
    action:      'product.created',
    entity_type: 'product',
    entity_id:   created.id,
    metadata:    { name: created.name, price: created.price },
  });
  return created;
}

export interface UpdateProductOptions {
  /** Motif de l'ajustement de stock (inventaire, casse, vol, correction…). */
  stockAdjustmentReason?: string;
}

export async function updateProduct(
  id: string,
  updates: Partial<Omit<Product, 'id' | 'created_at' | 'category'>>,
  opts: UpdateProductOptions = {},
): Promise<Product> {
  // Un produit ne change jamais d'établissement : le business_id venu du store
  // navigateur (peut-être périmé) n'est pas renvoyé
  const { business_id: shownBizId, ...rest } = updates;
  updates = rest;
  await alignActiveBusiness(shownBizId);

  // Valeurs AVANT modification pour tracer les champs suivis (stock, prix…)
  const TRACKED: (keyof Product)[] = ['stock', 'price', 'track_stock'];
  let before: Partial<Product> = {};
  if (TRACKED.some((k) => k in updates)) {
    const { data } = await supabase
      .from('products')
      .select('stock, price, track_stock')
      .eq('id', id)
      .single();
    before = (data ?? {}) as Partial<Product>;
  }

  let updated: Product;
  try {
    updated = await q<Product>(
      supabase
        .from('products')
        .update({ ...updates, updated_at: new Date().toISOString() } as never)
        .eq('id', id)
        .select('*, category:categories(*)')
        .single() as never,
    );
  } catch (err) {
    if (isBarcodeConflict(err)) throw new Error(BARCODE_CONFLICT_MESSAGE);
    throw err;
  }

  // Diff des champs suivis réellement changés → { from, to }
  const changes: Record<string, { from: unknown; to: unknown }> = {};
  for (const k of TRACKED) {
    if (!(k in updates)) continue;
    const from = (before as Record<string, unknown>)[k as string];
    const to   = (updated as unknown as Record<string, unknown>)[k as string];
    if (from !== to) changes[k as string] = { from: from ?? null, to: to ?? null };
  }

  logAction({
    business_id: updated.business_id,
    action:      'product.updated',
    entity_type: 'product',
    entity_id:   id,
    metadata:    { name: updated.name, fields: Object.keys(updates), changes },
  });

  // Ajustement manuel de stock → écriture comptable (valorisée au coût moyen).
  // On EXCLUT le premier renseignement du stock (activation du suivi ou stock
  // initialement NULL) : ce n'est pas une « variation de stock » mais un solde
  // d'ouverture, à saisir via une entrée de stock.
  const wasTrackingWithKnownStock =
    before.track_stock === true && before.stock !== null && before.stock !== undefined;

  if (changes.stock && wasTrackingWithKnownStock) {
    // Awaité (le modal affiche déjà un spinner) pour garantir la tentative
    // d'écriture ; en cas d'échec on trace durablement sans bloquer la
    // sauvegarde du produit (déjà enregistrée).
    const { error } = await supabase.rpc('record_stock_adjustment', {
      p_product_id: id,
      p_qty_before: Number(changes.stock.from ?? 0),
      p_qty_after:  Number(changes.stock.to ?? 0),
      p_reason:     opts.stockAdjustmentReason || undefined,
    });
    if (error) {
      console.warn('[stock] écriture d’ajustement échouée :', error.message);
      supabase.from('monitoring_vitals').insert({
        level: 'error',
        category: 'accounting',
        message: `record_stock_adjustment failed: ${error.message}`,
        context: {
          product_id: id,
          from: Number(changes.stock.from ?? 0),
          to: Number(changes.stock.to ?? 0),
        },
        url: typeof window !== 'undefined' ? window.location.pathname : 'server',
      } as never).then(null, () => {});
    }
  }

  return updated;
}

export async function deleteProduct(id: string, shownBizId?: string | null): Promise<void> {
  // Même réalignement que updateProduct : sinon la RLS ignore l'écriture
  await alignActiveBusiness(shownBizId);

  // Soft delete — on trace qui archive quoi (les créations/màj sont déjà tracées).
  const { data } = await supabase
    .from('products')
    .select('business_id, name')
    .eq('id', id)
    .maybeSingle();

  // Un UPDATE bloqué par la RLS ne renvoie pas d'erreur, juste 0 ligne : on relit
  // l'id pour ne pas annoncer « supprimé » alors que rien n'a changé
  const archived = await q<{ id: string }[]>(
    supabase
      .from('products')
      .update({ is_active: false, updated_at: new Date().toISOString() } as never)
      .eq('id', id)
      .select('id') as never,
  );
  if (!archived?.length) throw new Error(OTHER_BUSINESS_MESSAGE);

  const row = data as { business_id?: string; name?: string } | null;
  if (row?.business_id) {
    logAction({
      business_id: row.business_id,
      action:      'product.deleted',
      entity_type: 'product',
      entity_id:   id,
      metadata:    { name: row.name },
    });
  }
}

/** Réactive un produit archivé. */
export async function restoreProduct(id: string): Promise<void> {
  const { data } = await supabase
    .from('products')
    .select('business_id, name')
    .eq('id', id)
    .maybeSingle();

  await q(
    supabase
      .from('products')
      .update({ is_active: true, updated_at: new Date().toISOString() } as never)
      .eq('id', id),
  );

  const row = data as { business_id?: string; name?: string } | null;
  if (row?.business_id) {
    logAction({
      business_id: row.business_id,
      action:      'product.updated',
      entity_type: 'product',
      entity_id:   id,
      metadata:    { name: row.name, fields: ['is_active'], changes: { is_active: { from: false, to: true } } },
    });
  }
}

export async function decrementStock(productId: string, quantity: number): Promise<void> {
  await q(supabase.rpc('decrement_stock', { p_product_id: productId, p_quantity: quantity }));
}

// ─── Historique des mouvements de stock ──────────────────────────────────────

export async function getStockMovements(
  productId: string,
  limit = 200,
): Promise<StockMovement[]> {
  // Tri par « seq » (ordre total monotone) et non « created_at » : toutes les
  // lignes d'une même transaction partagent le même created_at, ce qui rendait
  // l'ordre non déterministe et déclenchait de faux écarts / ruptures de chaîne
  // dans StockHistoryModal. Voir migration 125.
  const { data, error } = await supabase
    .from('stock_movements')
    .select('*')
    .eq('product_id', productId)
    .order('seq', { ascending: false })
    .limit(limit);

  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as StockMovement[];
}

/** Le stock a bougé (vente, appro…) entre l'affichage et l'ajustement. */
export class StockChangedError extends Error {
  constructor(public readonly currentStock: number) {
    super(`Le stock a changé entre-temps (actuellement ${currentStock}). Vérifiez la quantité puis réessayez.`);
    this.name = 'StockChangedError';
  }
}

/**
 * Ajustement manuel du stock d'un produit.
 *
 * `expected` = quantité que l'utilisateur avait sous les yeux. Si le stock a
 * changé depuis (vente passée pendant l'édition), la RPC refuse au lieu
 * d'écraser la vente → StockChangedError avec le stock actuel. Le motif est
 * journalisé et l'écriture comptable passée dans la même transaction.
 */
export async function adjustStock(
  productId: string,
  expected: number,
  newQty: number,
  reason?: string,
): Promise<number> {
  const { data, error } = await supabase.rpc('adjust_stock', {
    p_product_id: productId,
    p_expected:   expected,
    p_new_qty:    newQty,
    p_reason:     reason || undefined,
  });
  if (error) {
    const m = /STOCK_A_CHANGE:(-?[\d.]+)/.exec(error.message);
    if (m) throw new StockChangedError(Number(m[1]));
    throw new Error(error.message);
  }
  return Number(data);
}
