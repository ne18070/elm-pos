import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/analytics.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'partner_alert_cleanup.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart' show showPartnerToast;
import 'product_share_action.dart';

/// « À la une » (migration 260) : chaque jour, UN produit ou UNE prestation à partager
/// en Statut WhatsApp, en haut de la liste Produits (ou Prestations, pour un
/// établissement sans produits). Choisi par le serveur : même élément pour toute
/// l'équipe et dans le résumé du matin. « Un autre » l'écarte pour la journée, sur ce
/// téléphone. Une fois partagé, la carte se réduit à une ligne jusqu'au lendemain.
class DailyPickCard extends StatefulWidget {
  const DailyPickCard({super.key, required this.repository, required this.business, this.products, this.services});

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Listes déjà chargées par l'onglet ; null = la carte lit celle qui manque
  final List<PartnerProduct>? products;
  final List<PartnerServiceItem>? services;

  @override
  State<DailyPickCard> createState() => _DailyPickCardState();
}

class _DailyPickCardState extends State<DailyPickCard> {
  DailyPick? _pick;
  List<PartnerProduct> _loadedProducts = const [];
  List<PartnerServiceItem> _loadedServices = const [];
  bool _loaded = false;
  Set<String> _skipped = {};
  String? _sharedId;
  bool _sharing = false;

  List<PartnerProduct> get _products => widget.products ?? _loadedProducts;
  List<PartnerServiceItem> get _services => widget.services ?? _loadedServices;

  String get _skipKey => 'daily_pick_skip_${widget.business.id}';

  /// Jour local de la boutique (serveur), sinon celui du téléphone
  String get _day {
    final day = _pick?.day ?? '';
    if (day.isNotEmpty) return day;
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final business = widget.business;
    DailyPick? pick;
    var products = const <PartnerProduct>[];
    var services = const <PartnerServiceItem>[];
    try {
      final results = await Future.wait<Object?>([
        widget.repository.dailyPick(business.id),
        widget.products == null && business.sellsProducts
            ? widget.repository.products(business.id)
            : Future.value(const <PartnerProduct>[]),
        widget.services == null && business.hasServices
            ? widget.repository.serviceItems(business.id)
            : Future.value(const <PartnerServiceItem>[]),
      ]);
      pick = results[0] as DailyPick?;
      products = results[1] as List<PartnerProduct>;
      services = results[2] as List<PartnerServiceItem>;
    } catch (_) {
      // Hors ligne : règle locale sur ce que l'onglet a déjà
    }
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _pick = pick;
      _loadedProducts = products;
      _loadedServices = services;
      _skipped = _readSkipped(prefs.getString(_skipKey));
      _loaded = true;
    });
  }

  /// « AAAA-MM-JJ|id,id » : écartés aujourd'hui seulement
  Set<String> _readSkipped(String? raw) {
    if (raw == null) return {};
    final parts = raw.split('|');
    if (parts.length != 2 || parts.first != _day) return {};
    return parts.last.split(',').where((id) => id.isNotEmpty).toSet();
  }

  PickedOffer? _current([Set<String>? skipped]) => dailyPickFrom(
        products: _products,
        services: _services,
        day: _day,
        pick: _pick,
        skipped: skipped ?? _skipped,
      );

  Future<void> _skip(String id) async {
    Analytics.dailyPickSkipped();
    var skipped = {..._skipped, id};
    // Tous écartés : on recommence le tour
    if (_current(skipped) == null) skipped = {};
    setState(() => _skipped = skipped);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_skipKey, '$_day|${skipped.join(',')}');
  }

  Future<bool> _shareOffer(BuildContext buttonContext, PickedOffer offer) {
    final product = offer.product;
    return product != null
        ? shareProductOf(buttonContext, widget.business, product, source: ShareSource.dailyPick)
        : shareServiceOf(buttonContext, widget.business, offer.service!, source: ShareSource.dailyPick);
  }

  Future<void> _share(BuildContext buttonContext, PickedOffer offer) async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final shared = await _shareOffer(buttonContext, offer);
      if (!shared || !mounted) return;
      setState(() => _sharedId = offer.id);
      unawaited(widget.repository.recordOfferShare(widget.business.id, offer.kind, offer.id, daily: true));
      unawaited(PartnerAlertCleanup.dismissMorningSummary(widget.business.id));
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    final offer = _current();
    if (offer == null) {
      return _NoCandidate(hasProducts: _products.any((p) => p.isActive));
    }
    final shared = offer.sharedToday || _sharedId == offer.id;
    return shared ? _sharedRow(context, offer) : _card(context, offer);
  }

  String _priceLabel(PickedOffer offer) {
    final currency = widget.business.currency;
    final product = offer.product;
    if (product != null) return '${product.priceVaries ? 'Dès ' : ''}${formatCurrency(product.fromPrice, currency)}';
    final service = offer.service!;
    return service.price > 0 ? formatCurrency(service.price, currency) : 'Prix sur devis';
  }

  Widget _picture(PickedOffer offer, ColorScheme scheme) {
    final url = offer.product?.imageUrl ?? widget.business.logoUrl;
    if ((url ?? '').trim().isNotEmpty) return ProductImage(url: url);
    // Prestation sans logo : même icône que le visuel partagé
    return Container(
      color: scheme.surfaceContainer,
      alignment: Alignment.center,
      child: Icon(Icons.design_services_outlined, color: scheme.outline),
    );
  }

  Widget _card(BuildContext context, PickedOffer offer) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final onCard = scheme.onPrimaryContainer;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.wb_sunny_outlined, size: 20, color: onCard),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'À la une aujourd’hui',
                    style: theme.textTheme.titleSmall?.copyWith(color: onCard, fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton(
                  onPressed: _sharing ? null : () => _skip(offer.id),
                  child: const Text('Un autre'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox.square(dimension: 64, child: _picture(offer, scheme)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        offer.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(color: onCard),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_priceLabel(offer)}${offer.isNew ? ' · Nouveauté' : ''}',
                        style: theme.textTheme.bodyMedium?.copyWith(color: onCard, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Builder(
                builder: (buttonContext) => FilledButton.icon(
                  onPressed: _sharing ? null : () => _share(buttonContext, offer),
                  icon: _sharing
                      ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.share_rounded),
                  label: const Text('Partager en statut WhatsApp'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                offer.kind == OfferKind.product
                    ? 'Vos clients voient la photo, le prix et le lien pour commander.'
                    : 'Vos clients voient le prix et le lien pour faire leur demande.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: onCard),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sharedRow(BuildContext context, PickedOffer offer) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      color: scheme.successContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
        child: Row(
          children: [
            Icon(Icons.check_circle_rounded, color: scheme.onSuccessContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'À la une, partagé : ${offer.name}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSuccessContainer),
              ),
            ),
            Builder(
              builder: (buttonContext) => TextButton(
                onPressed: _sharing
                    ? null
                    : () async {
                        final shared = await _shareOffer(buttonContext, offer);
                        if (shared && context.mounted) showPartnerToast(context, 'Partagé à nouveau.');
                      },
                child: const Text('Repartager'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Produits en ligne, mais aucun partageable (sans photo ou épuisés) et pas de
/// prestation : dire quoi faire
class _NoCandidate extends StatelessWidget {
  const _NoCandidate({required this.hasProducts});

  final bool hasProducts;

  @override
  Widget build(BuildContext context) {
    if (!hasProducts) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          Icon(Icons.wb_sunny_outlined, size: 18, color: theme.colorScheme.outline),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Ajoutez une photo à un produit en stock : chaque jour, l’un d’eux vous sera proposé '
              '« À la une », à partager en statut WhatsApp.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// Réglage « Résumé du matin » (écran Notifications de l'espace partenaire) : par
/// compte et par boutique. Caché tant que le serveur ne répond pas (migration absente,
/// hors ligne).
class MorningSummarySwitch extends StatefulWidget {
  const MorningSummarySwitch({super.key, required this.repository, required this.business});

  final PartnerRepository repository;
  final PartnerBusiness business;

  @override
  State<MorningSummarySwitch> createState() => _MorningSummarySwitchState();
}

class _MorningSummarySwitchState extends State<MorningSummarySwitch> {
  bool? _enabled;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final enabled = await widget.repository.morningSummaryEnabled(widget.business.id);
      if (mounted) setState(() => _enabled = enabled);
    } catch (_) {
      // Hors ligne : le réglage n'est pas affiché
    }
  }

  Future<void> _set(bool value) async {
    setState(() {
      _saving = true;
      _enabled = value;
    });
    try {
      final saved = await widget.repository.setMorningSummary(widget.business.id, value);
      Analytics.morningSummaryToggled(saved);
      if (mounted) setState(() => _enabled = saved);
    } catch (_) {
      if (!mounted) return;
      setState(() => _enabled = !value);
      showPartnerToast(context, 'Réglage non enregistré. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    if (enabled == null) return const SizedBox.shrink();
    return Card(
      child: SwitchListTile(
        value: enabled,
        onChanged: _saving ? null : _set,
        title: const Text('Résumé du matin'),
        subtitle: Text(
          'Vers 8 h : les ventes d’hier, ce qui attend ${widget.business.name} '
          'et l’élément « À la une » à partager.',
        ),
      ),
    );
  }
}
