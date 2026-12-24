import 'dart:async';

import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/directory.dart';
import '../models/service.dart';
import '../services/analytics.dart';
import '../services/product_share.dart';
import '../state/cart.dart' show cartRestoreMessage;
import '../state/service_cart.dart';
import '../utils/format.dart';
import '../widgets/call_shop.dart';
import '../widgets/common.dart';
import '../widgets/favorite_button.dart';
import '../widgets/moderation.dart';
import '../widgets/opening_hours_widgets.dart';
import 'appointment_screens.dart';
import 'service_request_screen.dart';
import '../widgets/review_widgets.dart';
import '../widgets/shop_location.dart';

/// Catalogue de prestations d'une entreprise — équivalent de /services/[businessId] sur le web.
class ServiceScreen extends StatefulWidget {
  const ServiceScreen({
    super.key,
    required this.businessId,
    required this.repository,
    required this.store,
    this.openServiceId,
  });

  final String businessId;
  final BoutiqueRepository repository;
  final LocalStore store;

  /// Lien direct partagé (`?prestation=<id>`) : fiche ouverte dès le catalogue chargé
  final String? openServiceId;

  @override
  State<ServiceScreen> createState() => _ServiceScreenState();
}

class _ServiceScreenState extends State<ServiceScreen> {
  final _cart = ServiceCart();
  BoutiqueInfo? _info;
  List<ServiceItem> _catalog = [];
  bool _loading = true;
  String? _error;
  String? _categoryId;

  /// Prestations affichées depuis le téléphone (réseau indisponible) : date de cette version
  DateTime? _offlineSince;
  DateTime? _cachedAt;

  /// Établissement bloqué par l'acheteur, ouvert par un lien : rien n'est chargé
  BoutiqueInfo? _blocked;

  @override
  void initState() {
    super.initState();
    Analytics.shopOpened(services: true);
    _load();
  }

  @override
  void dispose() {
    _cart.dispose();
    super.dispose();
  }

  Future<void> _load({bool showSpinner = true}) async {
    // Dernière version vue affichée tout de suite, remplacée par celle du réseau
    if (_info == null) await _showCached();
    if (!mounted) return;
    setState(() {
      _loading = showSpinner && _info == null;
      _error = null;
    });
    try {
      final info = await widget.repository.findBoutique(widget.businessId);
      if (info == null) {
        if (mounted) {
          setState(() {
            _info = null;
            _offlineSince = null;
            _error = 'Cet établissement n’existe plus ou son lien a changé.';
          });
        }
        return;
      }
      if (await widget.store.isBlocked(info.id)) {
        if (mounted) setState(() => _blocked = info);
        return;
      }
      unawaited(_checkClosed(info.id));
      final catalog = await widget.repository.serviceCatalog(info.id);
      await widget.store.rememberBoutique(info, kind: VisitKind.service);
      if (!mounted) return;
      setState(() {
        _info = info;
        _catalog = catalog;
        _offlineSince = null;
      });
      if (_cartRestored) {
        _cart.refresh(catalog);
      } else {
        await _restoreCart();
        if (!mounted) return;
      }
      _openLinkedService();
    } catch (_) {
      if (!mounted) return;
      if (_info != null) {
        setState(() => _offlineSince = _cachedAt ?? DateTime.now());
        // Hors ligne : demande gardée remise avec les prestations du téléphone
        unawaited(_restoreCart());
      } else {
        setState(() => _error = 'Impossible de charger les services. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showCached() async {
    final info = await widget.repository.cachedBoutique(widget.businessId);
    if (info == null || await widget.store.isBlocked(info.value.id)) return;
    final catalog = await widget.repository.cachedServiceCatalog(info.value.id);
    if (catalog == null || !mounted) return;
    setState(() {
      _info = info.value;
      _catalog = catalog.value;
      _cachedAt = catalog.savedAt;
      _loading = false;
    });
  }

  List<ServiceCategory> get _categories {
    final seen = <String, ServiceCategory>{};
    for (final item in _catalog) {
      if (item.category != null) seen[item.category!.id] = item.category!;
    }
    return seen.values.toList();
  }

  List<ServiceItem> get _filtered =>
      _categoryId == null ? _catalog : _catalog.where((i) => i.categoryId == _categoryId).toList();

  /// Demande gardée sur le téléphone déjà remise en place (une seule fois)
  bool _cartRestored = false;

  /// Prestations choisies à la dernière visite remises avec le catalogue chargé ;
  /// ensuite chaque changement est gardé. Écouté seulement après la remise : une
  /// demande encore vide n'efface jamais celle qui est gardée.
  Future<void> _restoreCart() async {
    if (_cartRestored || _info == null) return;
    _cartRestored = true;
    final businessId = _info!.id;
    try {
      final saved = await widget.store.savedCart(businessId, VisitKind.service);
      if (!mounted) return;
      if (saved.isNotEmpty) {
        final message = cartRestoreMessage(_cart.restore(saved, _catalog), request: true);
        if (message != null) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
      }
    } catch (_) {
      // Demande gardée illisible : on repart de zéro
    }
    if (!mounted) return;
    _cart.addListener(() => unawaited(
          widget.store.saveCart(businessId, VisitKind.service, _cart.toSaved()).catchError((Object _) {}),
        ));
    if (!_cart.isEmpty) unawaited(widget.store.saveCart(businessId, VisitKind.service, _cart.toSaved()));
  }

  bool _linkedServiceHandled = false;

  /// Une seule fois, après le chargement réseau (le cache peut dater d'avant la prestation)
  void _openLinkedService() {
    final id = widget.openServiceId;
    if (id == null || _linkedServiceHandled) return;
    _linkedServiceHandled = true;
    final item = _catalog.where((i) => i.id == id).firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (item != null) {
        _showDetails(item);
      } else {
        // Masquée ou supprimée : la liste des prestations reste ouverte
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cette prestation n’est plus proposée. Voici les autres services.')),
        );
      }
    });
  }

  /// Fiche d'une prestation : description complète, ajout à la demande, partage
  Future<void> _showDetails(ServiceItem item) async {
    final info = _info!;
    final duration = item.durationLabel;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                Text(item.name, style: theme.textTheme.titleLarge),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(
                      item.priceLabel(info.currency),
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (duration != null) ...[
                      const SizedBox(width: 12),
                      Icon(Icons.schedule, size: 16, color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Text(duration, style: theme.textTheme.bodyMedium),
                    ],
                  ],
                ),
                if ((item.description ?? '').isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(item.description!),
                ],
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: () {
                    _cart.add(item);
                    Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('Ajouter à ma demande'),
                ),
                const SizedBox(height: 8),
                // Builder : le contexte du bouton sert d'ancre à la feuille de partage (iPad)
                Builder(
                  builder: (buttonContext) => OutlinedButton.icon(
                    onPressed: () => _shareService(buttonContext, item),
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('Partager (WhatsApp, Statut…)'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Visuel (logo de l'établissement) + description + lien direct de la prestation
  Future<void> _shareService(BuildContext buttonContext, ServiceItem item) {
    final info = _info!;
    return ProductShare.share(
      buttonContext,
      source: ShareSource.storefront,
      ShareItem.service(
        ref: info.publicRef,
        id: item.id,
        name: item.name,
        price: item.price,
        currency: info.currency,
        shopName: info.name,
        durationLabel: item.durationLabel,
        description: item.description,
        logoUrl: info.logoUrl,
      ),
    );
  }

  /// Ne prend plus de demandes en ligne (migration 253) : annoncé, et dit au moment d'envoyer
  bool _closed = false;

  Future<void> _checkClosed(String businessId) async {
    final open = await widget.repository.takesOrders(businessId);
    if (mounted && _closed == open) setState(() => _closed = !open);
  }

  /// true : fermé, le client vient d'en être informé
  bool _refuseClosed() {
    if (!_closed) return false;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text(ShopClosedBanner.message)));
    return true;
  }

  Future<void> _openAppointment() async {
    final info = _info;
    if (info == null || _refuseClosed()) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AppointmentRequestScreen(
          info: info,
          catalog: _catalog,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  ModerationSubject get _subject =>
      ModerationSubject(businessId: _info!.id, businessName: _info!.name, logoUrl: _info!.logoUrl);

  Future<void> _unblock() async {
    await widget.store.unblockBusiness(_blocked!.id);
    if (!mounted) return;
    setState(() => _blocked = null);
    await _load();
  }

  Future<void> _openRequest() async {
    if (_refuseClosed()) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ServiceRequestScreen(
          info: _info!,
          cart: _cart,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.services);
    final info = _info;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: info == null
            ? null
            : Row(
                children: [
                  BoutiqueLogo(url: info.logoUrl, size: 36),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(info.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        Text('Services', style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
                  ),
                ],
              ),
        actions: [
          if (info != null) FavoriteButton(store: widget.store, info: info, kind: VisitKind.service),
          if ((info?.phone ?? info?.phone2 ?? '').isNotEmpty)
            IconButton(
              tooltip: 'Appeler',
              icon: const Icon(Icons.call_outlined),
              onPressed: () => callShop(context, info!.phone, info.phone2),
            ),
          if (info != null)
            ModerationMenuButton(
              repository: widget.repository,
              store: widget.store,
              subject: _subject,
              onBlocked: () => Navigator.of(context).pop(),
            ),
        ],
      ),
      body: _buildBody(),
      bottomNavigationBar: ListenableBuilder(
        listenable: _cart,
        builder: (context, _) {
          if (_cart.isEmpty || info == null) return const SizedBox.shrink();
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton(
                onPressed: _openRequest,
                child: Row(
                  children: [
                    const Icon(Icons.assignment_outlined),
                    const SizedBox(width: 8),
                    Text('Demander (${_cart.count})'),
                    const Spacer(),
                    Text(serviceTotalLabel(_cart.total, info.currency, hasQuote: _cart.hasQuoteItems)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const ListSkeleton();
    if (_blocked != null) return BlockedBusinessView(name: _blocked!.name, onUnblock: _unblock);
    if (_error != null || _info == null) {
      return ErrorView(
        message: _error ?? 'Établissement introuvable.',
        onRetry: _load,
        secondary: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Retour'),
        ),
      );
    }
    if (_catalog.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'Cet établissement ne propose pas encore de services en ligne.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final categories = _categories;
    final items = _filtered;
    return RefreshIndicator(
      onRefresh: () => _load(showSpinner: false),
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (_offlineSince != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: OfflineBanner(
                savedAt: _offlineSince!,
                detail: 'Connexion nécessaire pour envoyer une demande.',
                onRetry: () => _load(showSpinner: false),
              ),
            ),
          if (_closed) const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 0), child: ShopClosedBanner()),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: ShopIdentity(
              name: _info!.name,
              logoUrl: _info!.logoUrl,
              description: _info!.description,
              activity: [
                for (final name in topCategoryNames(_catalog.map((i) => i.category?.name)))
                  for (final c in categories.where((c) => c.name.trim() == name).take(1))
                    ShopActivity(id: c.id, label: c.name),
              ],
              selectedId: _categoryId,
              onSelected: (id) => setState(() => _categoryId = id),
              rating: ReviewSummaryLine(
                repository: widget.repository,
                businessId: _info!.id,
                businessName: _info!.name,
              ),
              details: [
                if ((_info!.address ?? '').isNotEmpty) _info!.address!,
                _catalog.length == 1 ? '1 prestation' : '${_catalog.length} prestations',
              ],
            ),
          ),
          if (_info!.opening != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OpeningHoursLine(opening: _info!.opening!),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _openAppointment,
                  icon: const Icon(Icons.event_available_outlined, size: 18),
                  label: const Text('Prendre rendez-vous'),
                ),
                if (_info!.location != null)
                  ShopLocationButton(name: _info!.name, point: _info!.location!, address: _info!.address),
              ],
            ),
          ),
          if (categories.isNotEmpty)
            SizedBox(
              height: 56,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                children: [
                  ChoiceChip(
                    label: const Text('Tout'),
                    selected: _categoryId == null,
                    onSelected: (_) => setState(() => _categoryId = null),
                  ),
                  for (final c in categories) ...[
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: Text(c.name),
                      selected: _categoryId == c.id,
                      onSelected: (_) => setState(() => _categoryId = c.id),
                    ),
                  ],
                ],
              ),
            ),
          for (final item in items)
            _ServiceTile(item: item, currency: _info!.currency, cart: _cart, onTap: () => _showDetails(item)),
        ],
      ),
    );
  }
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile({required this.item, required this.currency, required this.cart, required this.onTap});

  final ServiceItem item;
  final String currency;
  final ServiceCart cart;

  /// Fiche de la prestation (description complète, partage)
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final duration = item.durationLabel;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                  if ((item.description ?? '').isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Text(
                        item.priceLabel(currency),
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (duration != null) ...[
                        const SizedBox(width: 12),
                        Icon(Icons.schedule, size: 14, color: theme.colorScheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(duration, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            ListenableBuilder(
              listenable: cart,
              builder: (context, _) {
                final qty = cart.quantityOf(item);
                if (qty == 0) {
                  return IconButton.filledTonal(
                    tooltip: 'Ajouter',
                    onPressed: () => cart.add(item),
                    icon: const Icon(Icons.add),
                  );
                }
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Retirer un',
                      onPressed: () => cart.decrement(item),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    Text('$qty', style: theme.textTheme.titleMedium),
                    IconButton(
                      tooltip: 'Ajouter un',
                      onPressed: () => cart.add(item),
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
        ),
      ),
    );
  }
}
