import { useState, useEffect, useCallback } from 'react';
import { Save, Loader2, Upload, ImageIcon, X, ToggleLeft, ToggleRight, Plus, Trash2, Clock } from 'lucide-react';
import type { EcheanceRule } from '@/lib/invoice-templates';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import {
  updateBusiness, mergeBrandConfig, uploadBusinessLogo, deleteBusinessLogo,
  getBusinessDescription, setBusinessDescription, getDeliveryFees, setDeliveryFees, BUSINESS_DESCRIPTION_MAX,
  getDeliveryZones, setDeliveryZones, getOpeningHours, setOpeningHours,
} from '@services/supabase/business';
import { normalizeSlug, isValidUrl } from './settings-utils';
import { toUserError } from '@/lib/user-error';
import { parseCoordinates } from '@/lib/shop-location';
import { MAX_DELIVERY_ZONES, parseDeliveryZones, type ZoneRow } from '@/lib/delivery-zones';
import { getBusinessLocation, setBusinessLocation } from '@services/supabase/business';
import { useConfirm } from '@/components/shared/ConfirmDialog';
import { isRestaurant, openingHoursError, type OpeningHours } from '@domain/opening-hours';
import { OpeningHoursField } from './OpeningHoursField';

const DEFAULT_ECHEANCE_RULES: EcheanceRule[] = [
  { max:    500_000, label: 'Paiement comptant'    },
  { max:  1_000_000, label: 'Échéance : 2 jours'  },
  { max:  2_500_000, label: 'Échéance : 5 jours'  },
  { max: 10_000_000, label: 'Échéance : 7 jours'  },
  { max: 20_000_000, label: 'Échéance : 10 jours' },
  { max: 50_000_000, label: 'Échéance : 16 jours' },
  {                  label: 'Échéance : 30 jours' },
];

export function BusinessSettingsSection({ readOnly = false }: { readOnly?: boolean }) {
  const { business, setBusiness } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const { askConfirm, ConfirmDialog } = useConfirm();

  const [saving, setSaving] = useState(false);
  const [uploadingLogo, setUploadingLogo] = useState(false);
  const [isDirty, setIsDirty] = useState(false);

  const [form, setForm] = useState({
    name:           business?.name ?? '',
    public_slug:    business?.public_slug ?? '',
    denomination:   business?.denomination ?? '',
    rib:            business?.rib ?? '',
    address:        business?.address ?? '',
    phone:          business?.phone ?? '',
    tax_rate:       String(business?.tax_rate ?? '0'),
    tax_inclusive:  business?.tax_inclusive ?? false,
    currency:       business?.currency ?? 'XOF',
    receipt_footer: business?.receipt_footer ?? '',
  });

  // Description de la vitrine (migration 181) : lue à part, le store auth ne l'a pas.
  // undefined = colonne absente ou pas encore chargée → champ caché.
  const [description, setDescription] = useState<string | undefined>(undefined);
  const [savedDescription, setSavedDescription] = useState<string | undefined>(undefined);

  useEffect(() => {
    if (!business?.id) return;
    let cancelled = false;
    getBusinessDescription(business.id)
      .then((value) => {
        if (cancelled) return;
        const text = value === undefined ? undefined : (value ?? '');
        setDescription(text);
        setSavedDescription(text);
      })
      .catch(() => { /* champ caché plutôt qu'un état faux */ });
    return () => { cancelled = true; };
  }, [business?.id]);

  // Frais de livraison des commandes en ligne (migration 212), même principe
  const [fees, setFees] = useState<{ fee: string; freeFrom: string } | undefined>(undefined);
  const [savedFees, setSavedFees] = useState<{ fee: string; freeFrom: string } | undefined>(undefined);
  const [feesDirty, setFeesDirty] = useState(false);

  useEffect(() => {
    if (!business?.id) return;
    let cancelled = false;
    setFees(undefined);
    setFeesDirty(false);
    getDeliveryFees(business.id)
      .then((value) => {
        if (cancelled || !value) return;
        const loaded = { fee: value.delivery_fee?.toString() ?? '', freeFrom: value.delivery_free_from?.toString() ?? '' };
        setFees(loaded);
        setSavedFees(loaded);
      })
      .catch(() => { /* champs cachés plutôt qu'un état faux */ });
    return () => { cancelled = true; };
  }, [business?.id]);

  const changeFees = (patch: Partial<{ fee: string; freeFrom: string }>) => {
    setFees((prev) => (prev ? { ...prev, ...patch } : prev));
    setFeesDirty(true);
    setIsDirty(true);
  };

  // Frais par distance (migration 216), même principe ; [] = montant unique
  const [zones, setZones] = useState<ZoneRow[] | undefined>(undefined);
  const [savedZones, setSavedZones] = useState<ZoneRow[] | undefined>(undefined);
  const [zonesDirty, setZonesDirty] = useState(false);

  useEffect(() => {
    if (!business?.id) return;
    let cancelled = false;
    setZones(undefined);
    setZonesDirty(false);
    getDeliveryZones(business.id)
      .then((value) => {
        if (cancelled || !value) return;
        const loaded = value.map((z) => ({ km: String(z.km), fee: String(z.fee) }));
        setZones(loaded);
        setSavedZones(loaded);
      })
      .catch(() => { /* champs cachés plutôt qu'un état faux */ });
    return () => { cancelled = true; };
  }, [business?.id]);

  const changeZones = (next: ZoneRow[]) => {
    setZones(next);
    setZonesDirty(true);
    setIsDirty(true);
  };

  // Position sur la carte (migration 214), même principe ; saisie « latitude, longitude »
  const [coords, setCoords] = useState<string | undefined>(undefined);
  const [savedCoords, setSavedCoords] = useState<string | undefined>(undefined);
  const point = parseCoordinates(coords ?? '');
  // Sans position de la boutique, pas de distance : montant unique
  const byDistance = !!zones?.length && !!point;

  useEffect(() => {
    if (!business?.id) return;
    let cancelled = false;
    setCoords(undefined);
    getBusinessLocation(business.id)
      .then((value) => {
        if (cancelled || value === undefined) return;
        const text = value ? `${value.latitude}, ${value.longitude}` : '';
        setCoords(text);
        setSavedCoords(text);
      })
      .catch(() => { /* champ caché plutôt qu'un état faux */ });
    return () => { cancelled = true; };
  }, [business?.id]);

  // Horaires (migration 264), même principe ; null = non indiqués
  const [hours, setHours] = useState<OpeningHours | null | undefined>(undefined);
  const [hoursDirty, setHoursDirty] = useState(false);

  useEffect(() => {
    if (!business?.id) return;
    let cancelled = false;
    setHours(undefined);
    setHoursDirty(false);
    getOpeningHours(business.id)
      .then((value) => { if (!cancelled) setHours(value); })
      .catch(() => { /* champ caché plutôt qu'un état faux */ });
    return () => { cancelled = true; };
  }, [business?.id]);

  const [echeanceEnabled, setEcheanceEnabled] = useState<boolean>(
    (business?.brand_config?.echeance_enabled as boolean | undefined) ?? false
  );
  const [echeanceRules, setEcheanceRules] = useState<EcheanceRule[]>(
    (business?.brand_config?.echeance_rules as EcheanceRule[] | undefined) ?? DEFAULT_ECHEANCE_RULES
  );

  useEffect(() => {
    if (business) {
      setForm({
        name:           business.name ?? '',
        public_slug:    business.public_slug ?? '',
        denomination:   business.denomination ?? '',
        rib:            business.rib ?? '',
        address:        business.address ?? '',
        phone:          business.phone ?? '',
        tax_rate:       String(business.tax_rate ?? '0'),
        tax_inclusive:  business.tax_inclusive ?? false,
        currency:       business.currency ?? 'XOF',
        receipt_footer: business.receipt_footer ?? '',
      });
      setEcheanceEnabled((business.brand_config?.echeance_enabled as boolean | undefined) ?? false);
      setEcheanceRules((business.brand_config?.echeance_rules as EcheanceRule[] | undefined) ?? DEFAULT_ECHEANCE_RULES);
    }
  }, [business]);

  const updateRule = useCallback((i: number, patch: Partial<EcheanceRule>) => {
    setEcheanceRules(prev => prev.map((r, idx) => {
      if (idx !== i) return r;
      const updated = { ...r, ...patch };
      // A non-last rule with max cleared would become a second fallback and shadow all
      // rules below it. Enforce max must be a positive number for non-last rules.
      if (patch.max !== undefined && patch.max !== null) {
        updated.max = patch.max > 0 ? patch.max : r.max;
      }
      return updated;
    }));
    setIsDirty(true);
  }, []);

  const addRule = useCallback(() => {
    setEcheanceRules(prev => {
      // Always insert a bounded rule (with a placeholder max) before the fallback.
      // If the array has only the fallback entry, still ensure the new rule has a max
      // so we don't create two max==null fallback entries.
      const last = prev[prev.length - 1];
      const prevMax = prev.length >= 2 ? (prev[prev.length - 2].max ?? 0) : 0;
      return [...prev.slice(0, -1), { max: prevMax + 1_000_000, label: '' }, last];
    });
    setIsDirty(true);
  }, []);

  const removeRule = useCallback((i: number) => {
    setEcheanceRules(prev => {
      // Never delete the last (fallback) entry
      if (i >= prev.length - 1) return prev;
      return prev.filter((_, idx) => idx !== i);
    });
    setIsDirty(true);
  }, []);

  const handleChange = (patch: Partial<typeof form>) => {
    setForm(prev => ({ ...prev, ...patch }));
    setIsDirty(true);
  };

  async function handleSave() {
    if (!business) return;
    
    // Validations
    const slug = normalizeSlug(form.public_slug);
    const tax = parseFloat(form.tax_rate);
    
    if (!form.name.trim()) { notifError('Le nom commercial est requis'); return; }
    if (isNaN(tax) || tax < 0 || tax > 100) { notifError('TVA invalide (0-100)'); return; }
    const fee      = fees?.fee.trim() ? Number(fees.fee) : null;
    const freeFrom = fees?.freeFrom.trim() ? Number(fees.freeFrom) : null;
    if (fee !== null && !(fee >= 0)) { notifError('Frais de livraison invalides'); return; }
    if (freeFrom !== null && !(freeFrom > 0)) { notifError('Montant de la livraison gratuite invalide : indiquez un montant ou laissez vide'); return; }
    // Sans frais, la livraison n'est pas proposée (migration 244) : distances ou « gratuite dès » seuls n'ont pas de sens
    if (fee === null && (freeFrom !== null || (zones ?? []).some((z) => z.km.trim() || z.fee.trim()))) {
      notifError('Indiquez vos frais de livraison (0 = gratuite) : sans eux, la livraison n\u2019est pas proposée à vos clients.'); return;
    }
    
    const parsedZones = byDistance ? parseDeliveryZones(zones ?? [], fee) : { zones: [] };
    if ('error' in parsedZones) { notifError(parsedZones.error); return; }

    if (coords?.trim() && !point) { notifError('Position invalide : copiez les deux nombres depuis Google Maps, ex. 14.69280, -17.44670'); return; }

    const hoursProblem = hours && hoursDirty ? openingHoursError(hours) : null;
    if (hoursProblem) { notifError(hoursProblem); return; }

    setSaving(true);
    try {
      await updateBusiness(business.id, {
        ...form,
        public_slug: slug,
        tax_rate: tax,
      });
      // Seules les options de cette page : les autres clés de brand_config (réglées
      // ailleurs, peut-être sur un autre poste) restent telles quelles dans la base
      const brand_config = await mergeBrandConfig(business.id, {
        echeance_enabled: echeanceEnabled,
        echeance_rules:   echeanceEnabled ? echeanceRules : null,
      });

      if (description !== undefined && description.trim() !== (savedDescription ?? '').trim()) {
        await setBusinessDescription(business.id, description);
        setSavedDescription(description.trim());
        setDescription(description.trim());
      }

      if (coords !== undefined && coords.trim() !== savedCoords) {
        await setBusinessLocation(business.id, point);
        setSavedCoords(coords.trim());
      }

      if (fees && feesDirty) {
        await setDeliveryFees(business.id, { delivery_fee: fee, delivery_free_from: freeFrom });
        setSavedFees(fees);
        setFeesDirty(false);
      }

      // Boutique retirée de la carte : les distances réglées sont gardées telles quelles
      if (zones && zonesDirty && (byDistance || zones.length === 0)) {
        await setDeliveryZones(business.id, parsedZones.zones);
        setSavedZones(zones);
        setZonesDirty(false);
      }

      if (hours !== undefined && hoursDirty) {
        await setOpeningHours(business.id, hours);
        setHoursDirty(false);
      }

      setBusiness({
        ...business,
        ...form,
        public_slug: slug,
        tax_rate: tax,
        brand_config,
      });
      
      setIsDirty(false);
      success('Paramètres de l\'établissement enregistrés');
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setSaving(false);
    }
  }

  async function handleUploadLogo(file: File) {
    if (!business) return;
    
    // Validation
    if (file.size > 2 * 1024 * 1024) { notifError('Fichier trop volumineux (max 2MB)'); return; }
    if (!file.type.startsWith('image/')) { notifError('Le fichier doit être une image'); return; }

    setUploadingLogo(true);
    try {
      const url = await uploadBusinessLogo(business.id, file);
      setBusiness({ ...business, logo_url: url });
      success('Logo mis à jour');
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setUploadingLogo(false);
    }
  }

  function handleDeleteLogo() {
    if (!business) return;
    askConfirm('Supprimer le logo ?', async () => {
      try {
        await deleteBusinessLogo(business.id);
        setBusiness({ ...business, logo_url: undefined });
        success('Logo supprimé');
      } catch (err) {
        notifError(toUserError(err));
      }
    });
  }

  return (
    // Lecture seule : tous les champs et boutons désactivés d'un coup (la base
    // refuse de toute façon la mise à jour hors propriétaire / admin / manager).
    <fieldset disabled={readOnly} className="space-y-4 min-w-0">
      {readOnly && (
        <p className="text-xs text-content-secondary p-3 rounded-xl bg-surface-input border border-surface-border">
          Consultation uniquement : seuls le propriétaire et les managers peuvent modifier ces informations.
        </p>
      )}
      <div className="grid grid-cols-2 gap-4">
        <div>
          <label className="label">Nom commercial *</label>
          <input
            type="text"
            value={form.name}
            onChange={(e) => handleChange({ name: e.target.value })}
            className="input"
          />
        </div>
        <div>
          <label className="label">Nom sur les reçus <span className="text-content-muted font-normal">(si différent)</span></label>
          <input
            type="text"
            value={form.denomination}
            onChange={(e) => handleChange({ denomination: e.target.value })}
            className="input"
            placeholder="Affiché sur les reçus et factures"
          />
        </div>
      </div>

      <div>
        <label className="label">RIB / Coordonnées bancaires</label>
        <textarea
          value={form.rib}
          onChange={(e) => handleChange({ rib: e.target.value })}
          className="input min-h-[80px] py-3"
          placeholder={'Ex : NINEA : 001234567 2N3\nRC : SN-DKR-2020-B-1234\nIBAN : ...'}
        />
        <p className="mt-1 text-xs text-content-muted">
          Affiché dans l&apos;en-tête de la facture distributeur (NINEA, registre de commerce, coordonnées bancaires…).
        </p>
      </div>

      <div className="grid grid-cols-2 gap-4">
        <div>
          <label className="label">Téléphone</label>
          <input
            type="tel"
            value={form.phone}
            onChange={(e) => handleChange({ phone: e.target.value })}
            className="input"
          />
        </div>
        <div>
          <label className="label">Devise</label>
          <select
            value={form.currency}
            onChange={(e) => {
              const newCur = e.target.value;
              if (business?.currency && newCur !== business.currency) {
                askConfirm(
                  'Changer la devise peut affecter la cohérence de vos anciens rapports de vente. Confirmer ?',
                  () => handleChange({ currency: newCur })
                );
                return;
              }
              handleChange({ currency: newCur });
            }}
            className="input"
          >
            <option value="XOF">XOF - Franc CFA</option>
            <option value="EUR">EUR - Euro</option>
            <option value="USD">USD - Dollar</option>
            <option value="GBP">GBP - Livre sterling</option>
            <option value="MAD">MAD - Dirham marocain</option>
            <option value="DZD">DZD - Dinar algérien</option>
            <option value="TND">TND - Dinar tunisien</option>
            <option value="MRU">MRU - Ouguiya mauritanien</option>
          </select>
        </div>
      </div>

      <div>
        <label className="label">Adresse</label>
        <input
          type="text"
          value={form.address}
          onChange={(e) => handleChange({ address: e.target.value })}
          className="input"
        />
      </div>

      {coords !== undefined && (
        <div>
          <label htmlFor="business-location" className="label">Position sur la carte</label>
          <input
            id="business-location"
            type="text"
            value={coords}
            onChange={(e) => { setCoords(e.target.value); setIsDirty(true); }}
            className="input"
            placeholder="Ex : 14.69280, -17.44670"
            aria-invalid={!!coords.trim() && !point}
          />
          {coords.trim() && !point ? (
            <p className="mt-1 text-xs text-status-error" role="alert">
              Copiez les deux nombres depuis Google Maps, ex. 14.69280, -17.44670.
            </p>
          ) : (
            <p className="mt-1 text-xs text-content-muted">
              Dans Google Maps, clic droit sur votre boutique, puis clic sur les chiffres pour les copier. Plus simple :
              « Ma boutique » dans l&apos;app ELM Boutique. Visible par tous vos clients, dans « Près de moi ».
              {point && (
                <>
                  {' '}
                  <a
                    href={`https://www.google.com/maps/search/?api=1&query=${point.latitude},${point.longitude}`}
                    target="_blank" rel="noreferrer" className="text-content-brand hover:underline"
                  >
                    Vérifier le point
                  </a>
                </>
              )}
            </p>
          )}
        </div>
      )}

      {description !== undefined && (
        <div>
          <label htmlFor="business-description" className="label">Description de la boutique</label>
          <textarea
            id="business-description"
            value={description}
            onChange={(e) => { setDescription(e.target.value); setIsDirty(true); }}
            className="input resize-y"
            rows={4}
            maxLength={BUSINESS_DESCRIPTION_MAX}
            placeholder="Ex : Pièces auto neuves et d'occasion, livraison à Dakar. Conseils et pose sur place."
          />
          <div className="mt-1 flex items-start justify-between gap-3 text-xs text-content-muted">
            <p>Affichée en haut de votre boutique en ligne, de votre page de prestations et dans l&apos;app ELM Boutique.</p>
            <span className="shrink-0 tabular-nums">{description.length}/{BUSINESS_DESCRIPTION_MAX}</span>
          </div>
        </div>
      )}

      {hours !== undefined && (
        <OpeningHoursField
          value={hours}
          restaurant={!!business && isRestaurant(business)}
          onChange={(next) => { setHours(next); setHoursDirty(true); setIsDirty(true); }}
        />
      )}

      {fees && zones && (
        <div className="space-y-2">
          <p className="label">Frais de livraison selon la distance</p>
          {!point ? (
            <p className="text-xs text-content-muted">
              Indiquez d&apos;abord la position de votre boutique, plus haut : la distance se compte depuis elle.
            </p>
          ) : (
            <>
              {zones.map((zone, i) => {
                const change = (patch: Partial<ZoneRow>) => changeZones(zones.map((z, j) => (j === i ? { ...z, ...patch } : z)));
                return (
                  <div key={i} className="flex items-center gap-2 text-sm text-content-secondary">
                    <label htmlFor={`zone-km-${i}`} className="shrink-0">Jusqu&apos;à</label>
                    <input
                      id={`zone-km-${i}`} type="number" min="0" step="any" inputMode="decimal"
                      value={zone.km} onChange={(e) => change({ km: e.target.value })}
                      className="input w-20" placeholder="3"
                    />
                    <label htmlFor={`zone-fee-${i}`} className="shrink-0">km :</label>
                    <input
                      id={`zone-fee-${i}`} type="number" min="0" step="any" inputMode="decimal"
                      value={zone.fee} onChange={(e) => change({ fee: e.target.value })}
                      className="input flex-1 min-w-0 max-w-40" placeholder="1000"
                    />
                    <span className="shrink-0">{form.currency}</span>
                    <button
                      type="button" onClick={() => changeZones(zones.filter((_, j) => j !== i))}
                      aria-label="Retirer cette distance"
                      className="h-11 w-11 shrink-0 flex items-center justify-center rounded-lg text-content-muted hover:text-status-error hover:bg-badge-error"
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                );
              })}
              {zones.length < MAX_DELIVERY_ZONES && (
                <button
                  type="button" onClick={() => changeZones([...zones, { km: '', fee: '' }])}
                  className="min-h-[44px] flex items-center gap-1.5 text-sm font-medium text-content-brand hover:underline"
                >
                  <Plus className="w-4 h-4" /> Ajouter une distance
                </button>
              )}
              <p className="text-xs text-content-muted">
                Le client voit son tarif en donnant sa position. Distances en ligne droite : la route est souvent plus
                longue d&apos;un tiers environ.
              </p>
            </>
          )}
        </div>
      )}

      {fees && (
        <div>
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div>
              <label htmlFor="delivery-fee" className="label">
                {byDistance ? 'Plus loin, ou sans position' : 'Frais de livraison'} ({form.currency})
              </label>
              <input
                id="delivery-fee"
                type="number" min="0" step="any" inputMode="decimal"
                value={fees.fee}
                onChange={(e) => changeFees({ fee: e.target.value })}
                className="input"
                placeholder="Ex : 1500"
              />
            </div>
            <div>
              <label htmlFor="delivery-free-from" className="label">Livraison gratuite à partir de</label>
              <input
                id="delivery-free-from"
                type="number" min="0" step="any" inputMode="decimal"
                value={fees.freeFrom}
                onChange={(e) => changeFees({ freeFrom: e.target.value })}
                className="input"
                placeholder="Ex : 20000"
              />
            </div>
          </div>
          <p className="mt-1 text-xs text-content-muted">
            {byDistance
              ? 'Appliqués au-delà de vos distances et aux clients qui ne donnent pas leur position ; obligatoires pour proposer la livraison. La livraison gratuite ne vaut que dans vos distances.'
              : 'Ajoutés au total des commandes en ligne à livrer : le client voit le total exact. 0 = livraison gratuite ; vide = pas de livraison, retrait en boutique seulement.'}
          </p>
        </div>
      )}

      <div>
        <label className="label">Slug public</label>
        <input
          type="text"
          value={form.public_slug}
          onChange={(e) => handleChange({ public_slug: e.target.value })}
          className="input"
          placeholder="mon-business"
        />
        <p className="mt-1 text-xs text-content-muted">
          Utilisé dans les liens publics. Lettres, chiffres et tirets uniquement.
        </p>
      </div>

      <div>
        <label className="label">TVA (%)</label>
        <input
          type="number"
          min="0"
          max="100"
          step="any"
          value={form.tax_rate}
          onChange={(e) => handleChange({ tax_rate: e.target.value })}
          className="input"
        />
        {parseFloat(form.tax_rate) > 0 && (
          <button
            type="button"
            onClick={() => handleChange({ tax_inclusive: !form.tax_inclusive })}
            className="mt-2 flex items-center gap-2 text-sm text-content-primary hover:text-content-primary transition-colors"
          >
            {form.tax_inclusive
              ? <ToggleRight className="w-5 h-5 text-content-brand" />
              : <ToggleLeft  className="w-5 h-5 text-content-muted" />}
            <span>
              TVA incluse dans les prix
              <span className="ml-1 text-xs text-content-muted">
                ({form.tax_inclusive ? 'prix TTC saisis - TVA déduite' : 'prix HT saisis - TVA ajoutée'})
              </span>
            </span>
          </button>
        )}
      </div>

      <div>
        <label className="label">Message pied de reçu</label>
        <textarea
          value={form.receipt_footer}
          onChange={(e) => handleChange({ receipt_footer: e.target.value })}
          className="input resize-none"
          rows={2}
          placeholder="Merci de votre visite !"
        />
      </div>

      {/* ── Échéance ─────────────────────────────────────────────────────── */}
      <div className="pt-4 border-t border-surface-border space-y-3">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2">
            <Clock className="w-4 h-4 text-content-secondary" />
            <span className="text-sm font-semibold text-content-primary">Échéance sur factures</span>
          </div>
          <button
            type="button"
            onClick={() => { setEcheanceEnabled(v => !v); setIsDirty(true); }}
            className="flex items-center gap-2 text-sm text-content-primary transition-colors"
          >
            {echeanceEnabled
              ? <ToggleRight className="w-6 h-6 text-content-brand" />
              : <ToggleLeft  className="w-6 h-6 text-content-muted" />}
            <span className={echeanceEnabled ? 'text-content-brand font-medium' : 'text-content-muted'}>
              {echeanceEnabled ? 'Activée' : 'Désactivée'}
            </span>
          </button>
        </div>

        {echeanceEnabled && (
          <div className="rounded-xl border border-surface-border overflow-hidden">
            <div className="bg-surface px-4 py-2 border-b border-surface-border">
              <p className="text-xs text-content-secondary">
                Règles appliquées du haut vers le bas. La dernière ligne (sans seuil) est le cas par défaut.
              </p>
            </div>

            <div className="divide-y divide-surface-border">
              {echeanceRules.map((rule, i) => {
                const isLast = i === echeanceRules.length - 1;
                return (
                  <div key={i} className="flex items-center gap-3 px-4 py-2.5">
                    <div className="flex items-center gap-2 flex-1">
                      {!isLast ? (
                        <>
                          <span className="text-xs text-content-muted shrink-0">Si total &lt;</span>
                          <input
                            type="number"
                            min="0"
                            step="1000"
                            value={rule.max ?? ''}
                            onChange={e => updateRule(i, { max: e.target.value ? Number(e.target.value) : undefined })}
                            className="input w-32 text-right text-sm"
                            placeholder="500000"
                          />
                          <span className="text-xs text-content-muted shrink-0">F →</span>
                        </>
                      ) : (
                        <span className="text-xs text-content-muted shrink-0 w-[calc(128px+6rem)]">Sinon →</span>
                      )}
                      <input
                        type="text"
                        value={rule.label}
                        onChange={e => updateRule(i, { label: e.target.value })}
                        className="input flex-1 text-sm"
                        placeholder="ex: Échéance : 7 jours"
                      />
                    </div>
                    {!isLast && (
                      <button
                        type="button"
                        onClick={() => removeRule(i)}
                        className="p-1.5 rounded-lg text-content-muted hover:text-status-error hover:bg-badge-error transition-colors"
                      >
                        <Trash2 className="w-3.5 h-3.5" />
                      </button>
                    )}
                  </div>
                );
              })}
            </div>

            <div className="px-4 py-2 border-t border-surface-border">
              <button
                type="button"
                onClick={addRule}
                className="flex items-center gap-1.5 text-xs text-content-brand hover:text-content-brand/80 font-medium transition-colors"
              >
                <Plus className="w-3.5 h-3.5" />
                Ajouter une règle
              </button>
            </div>
          </div>
        )}
      </div>

      <div className="pt-4 border-t border-surface-border">
        <label className="label flex items-center gap-1.5"><ImageIcon className="w-3.5 h-3.5" />Logo de l&apos;établissement</label>
        <div className="flex items-center gap-4">
          {business?.logo_url ? (
            <div className="w-20 h-20 rounded-2xl bg-surface-input border border-surface-border flex items-center justify-center overflow-hidden p-2">
              <img src={business.logo_url} alt="logo" className="max-w-full max-h-full object-contain" />
            </div>
          ) : (
            <div className="w-20 h-20 rounded-2xl bg-surface-input border border-surface-border flex items-center justify-center">
              <ImageIcon className="w-8 h-8 text-content-muted" />
            </div>
          )}
          <div className="flex flex-col gap-2">
            <label className="btn-secondary h-9 px-4 text-sm flex items-center gap-2 cursor-pointer">
              {uploadingLogo ? <Loader2 className="w-4 h-4 animate-spin" /> : <Upload className="w-4 h-4" />}
              {uploadingLogo ? 'Chargement…' : 'Choisir un fichier'}
              <input
                type="file"
                accept="image/jpeg,image/png,image/webp"
                className="hidden"
                disabled={uploadingLogo}
                onChange={(e) => { const f = e.target.files?.[0]; if (f) handleUploadLogo(f); }}
              />
            </label>
            {business?.logo_url && (
              <button
                onClick={handleDeleteLogo}
                className="text-xs text-status-error hover:text-status-error/80 font-medium flex items-center gap-1 px-1"
              >
                <X className="w-3 h-3" /> Supprimer le logo
              </button>
            )}
          </div>
        </div>
      </div>

      {!readOnly && <div className="pt-4 flex items-center gap-3">
        <button
          onClick={handleSave}
          disabled={saving || !isDirty}
          className="btn-primary flex items-center gap-2"
        >
          {saving ? <Loader2 className="w-4 h-4 animate-spin" /> : <Save className="w-4 h-4" />}
          {saving ? 'Enregistrement...' : 'Enregistrer les modifications'}
        </button>
        {isDirty && !saving && (
          <button
            onClick={() => {
              if (business) {
                setForm({
                  name:           business.name ?? '',
                  public_slug:    business.public_slug ?? '',
                  denomination:   business.denomination ?? '',
                  rib:            business.rib ?? '',
                  address:        business.address ?? '',
                  phone:          business.phone ?? '',
                  tax_rate:       String(business.tax_rate ?? '0'),
                  tax_inclusive:  business.tax_inclusive ?? false,
                  currency:       business.currency ?? 'XOF',
                  receipt_footer: business.receipt_footer ?? '',
                });
                setEcheanceEnabled((business.brand_config?.echeance_enabled as boolean | undefined) ?? false);
                setEcheanceRules((business.brand_config?.echeance_rules as EcheanceRule[] | undefined) ?? DEFAULT_ECHEANCE_RULES);
                setDescription(savedDescription);
                setCoords(savedCoords);
                setFees(savedFees);
                setFeesDirty(false);
                setZones(savedZones);
                setZonesDirty(false);
                setIsDirty(false);
              }
            }}
            className="text-xs text-content-muted hover:text-content-primary"
          >
            Annuler les changements
          </button>
        )}
        {isDirty && (
          <span className="text-[10px] bg-brand-500/10 text-content-brand px-2 py-0.5 rounded-full font-bold uppercase tracking-wider">
            Modifié
          </span>
        )}
      </div>}
      <ConfirmDialog />
    </fieldset>
  );
}
