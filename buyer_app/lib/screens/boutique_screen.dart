import 'dart:async';

import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/directory.dart';
import '../models/my_order.dart';
import '../services/product_share.dart';
import '../state/reorder.dart';
import '../state/cart.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../widgets/call_shop.dart';
import '../widgets/common.dart';
import '../widgets/favorite_button.dart';
import '../widgets/moderation.dart';
import 'checkout_screen.dart';
import '../widgets/review_widgets.dart';
import '../widgets/shop_location.dart';

enum _SortKey {
  standard('Par défaut'),
  priceAsc('Prix croissant'),
  priceDesc('Prix décroissant'),
  name('A → Z');

  const _SortKey(this.label);
  final String label;
}

/// Catalogue d'une boutique — équivalent de /boutique/[businessId] sur le web.
class BoutiqueScreen extends StatefulWidget {
  const BoutiqueScreen({
    super.key,
    required this.boutiqueId,
    required this.repository,
    required this.store,
    this.reorder,
    this.openProductId,
  });

  final String boutiqueId;
  final BoutiqueRepository repository;
  final LocalStore store;

  /// « Commander à nouveau » : articles à remettre dans le panier une fois le
  /// catalogue chargé (prix et stock actuels)
  final List<MyOrderItem>? reorder;

  /// Lien produit partagé (`?produit=<id>`) : fiche ouverte dès le catalogue chargé
  final String? openProductId;

  @override
  State<BoutiqueScreen> createState() => _BoutiqueScreenState();
}

class _BoutiqueScreenState extends State<BoutiqueScreen> {
  final _cart = Cart();
  BoutiqueInfo? _info;
  List<BoutiqueProduct> _products = [];
  bool _loading = true;
  String? _error;

  /// Catalogue affiché depuis le téléphone (réseau indisponible) : date de cette version
  DateTime? _offlineSince;
  DateTime? _cachedAt;

  /// Boutique bloquée par l'acheteur, ouverte par un lien : rien n'est chargé
  BoutiqueInfo? _blocked;

  String _search = '';
  String? _categoryId;
  _SortKey _sort = _SortKey.standard;
  bool _showOutOfStock = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cart.dispose();
    super.dispose();
  }

  /// [showSpinner] à false pour le tirer-pour-rafraîchir : le catalogue reste affiché.
  Future<void> _load({bool showSpinner = true}) async {
    // 1er affichage : la dernière version vue s'affiche tout de suite, le réseau la
    // remplace ensuite (pas de squelette sur une 3G lente, consultable hors ligne)
    if (_info == null) await _showCached();
    if (!mounted) return;
    setState(() {
      _loading = showSpinner && _info == null;
      _error = null;
    });
    try {
      final info = await widget.repository.findBoutique(widget.boutiqueId);
      if (info == null) {
        if (mounted) {
          setState(() {
            _info = null;
            _offlineSince = null;
            _error = 'Cette boutique n’existe plus ou son lien a changé.';
          });
        }
        return;
      }
      if (await widget.store.isBlocked(info.id)) {
        if (mounted) setState(() => _blocked = info);
        return;
      }
      unawaited(_checkClosed(info.id));
      final products = await widget.repository.products(info.id);
      await widget.store.rememberBoutique(info);
      if (!mounted) return;
      setState(() {
        _info = info;
        _products = products;
        _offlineSince = null;
      });
      if (_cartRestored) {
        // Prix et stock du moment ; un prix changé sous les yeux du client est dit
        final changes = _cart.refresh(products);
        if (changes.isNotEmpty) _showSnack('Prix modifiés :\n${priceChangeLines(changes, info.currency)}');
      } else {
        await _restoreCart();
        if (!mounted) return;
      }
      _applyReorder();
      _openLinkedProduct();
    } catch (_) {
      if (!mounted) return;
      if (_info != null) {
        // Catalogue déjà affiché (cache ou chargement précédent) : on le garde
        setState(() => _offlineSince = _cachedAt ?? DateTime.now());
        // Hors ligne : panier gardé remis avec le catalogue du téléphone
        unawaited(_restoreCart());
      } else {
        setState(() => _error = 'Impossible de charger la boutique. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showCached() async {
    final info = await widget.repository.cachedBoutique(widget.boutiqueId);
    if (info == null || await widget.store.isBlocked(info.value.id)) return;
    final products = await widget.repository.cachedProducts(info.value.id);
    if (products == null || !mounted) return;
    setState(() {
      _info = info.value;
      _products = products.value;
      _cachedAt = products.savedAt;
      _loading = false;
    });
  }

  /// Panier gardé sur le téléphone déjà remis en place (une seule fois)
  bool _cartRestored = false;

  /// Panier de la dernière visite remis avec le catalogue chargé ; ensuite chaque
  /// changement du panier est gardé sur le téléphone. Écouté seulement après la
  /// remise : un panier encore vide n'efface jamais celui qui est gardé.
  Future<void> _restoreCart() async {
    if (_cartRestored || _info == null) return;
    _cartRestored = true;
    final businessId = _info!.id;
    try {
      final saved = await widget.store.savedCart(businessId, VisitKind.boutique);
      if (!mounted) return;
      if (saved.isNotEmpty) {
        final message = cartRestoreMessage(_cart.restore(saved, _products));
        // « Commander à nouveau » annonce déjà ce qui manque
        if (message != null && widget.reorder == null) _showSnack(message);
      }
    } catch (_) {
      // Panier gardé illisible : on repart d'un panier vide
    }
    if (!mounted) return;
    _cart.addListener(() => unawaited(
          widget.store.saveCart(businessId, VisitKind.boutique, _cart.toSaved()).catchError((Object _) {}),
        ));
    // Articles ajoutés avant la remise (rare) : gardés eux aussi
    if (!_cart.isEmpty) unawaited(widget.store.saveCart(businessId, VisitKind.boutique, _cart.toSaved()));
  }

  void _showSnack(String message) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
  }

  bool _reorderApplied = false;

  /// Remet les articles d'une ancienne commande dans le panier : même produit (et
  /// même variante), sinon même nom ; au prix et dans la limite du stock actuels.
  void _applyReorder() {
    final items = widget.reorder;
    if (items == null || items.isEmpty || _reorderApplied) return;
    _reorderApplied = true;
    var added = 0;
    final missing = <String>[];
    for (final item in items) {
      final result = matchReorderItem(item, _products);
      if (result == null) {
        missing.add(item.name);
        continue;
      }
      var placed = 0;
      for (var i = 0; i < (item.quantity < 1 ? 1 : item.quantity); i++) {
        if (!_cart.add(result.product, result.variant)) break;
        placed++;
      }
      if (placed == 0) {
        missing.add(item.name);
      } else {
        added += placed;
      }
    }
    final message = added == 0
        ? 'Ces articles ne sont plus disponibles dans cette boutique.'
        : missing.isEmpty
            ? '$added article${added > 1 ? 's' : ''} ajouté${added > 1 ? 's' : ''} au panier'
            : '$added article${added > 1 ? 's' : ''} ajouté${added > 1 ? 's' : ''} · '
                'plus disponible : ${missing.take(2).join(', ')}${missing.length > 2 ? '…' : ''}';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
  }

  List<BoutiqueCategory> get _categories {
    final seen = <String, BoutiqueCategory>{};
    for (final p in _products) {
      if (p.category != null) seen[p.category!.id] = p.category!;
    }
    return seen.values.toList()..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  }

  /// Catégories principales (les plus fournies) pour l'en-tête
  List<ShopActivity> _activity(List<BoutiqueCategory> categories) => [
        for (final name in topCategoryNames(_products.map((p) => p.category?.name)))
          for (final c in categories.where((c) => c.name.trim() == name).take(1))
            ShopActivity(id: c.id, label: c.name),
      ];

  /// Catégorie et recherche, sans la règle des épuisés
  bool _matchesSearch(BoutiqueProduct p) {
    final query = _search.trim().toLowerCase();
    if (_categoryId != null && p.categoryId != _categoryId) return false;
    if (query.isEmpty) return true;
    return p.name.toLowerCase().contains(query) || (p.description ?? '').toLowerCase().contains(query);
  }

  /// Produits qui correspondent mais sont cachés parce qu'épuisés
  int get _hiddenSoldOut =>
      _showOutOfStock ? 0 : _products.where((p) => p.outOfStock && _matchesSearch(p)).length;

  List<BoutiqueProduct> get _filtered {
    final result = _products.where((p) {
      if (!_showOutOfStock && p.outOfStock) return false;
      return _matchesSearch(p);
    }).toList();
    switch (_sort) {
      case _SortKey.priceAsc:
        result.sort((a, b) => a.fromPrice.compareTo(b.fromPrice));
      case _SortKey.priceDesc:
        result.sort((a, b) => b.fromPrice.compareTo(a.fromPrice));
      case _SortKey.name:
        result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case _SortKey.standard:
        break;
    }
    return result;
  }

  void _add(BoutiqueProduct product, [BoutiqueVariant? variant]) {
    if (!_cart.add(product, variant)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Stock disponible atteint pour cet article.')));
    }
  }

  Future<void> _chooseVariant(BoutiqueProduct product) async {
    final currency = _info!.currency;
    final variant = await showModalBottomSheet<BoutiqueVariant>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(product.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Choisissez une option'),
            ),
            for (final v in product.variants)
              ListTile(
                enabled: !product.variantOutOfStock(v),
                title: Text(v.name),
                subtitle: product.variantOutOfStock(v) ? const Text('Épuisé') : null,
                trailing: Text(
                  formatCurrency(product.priceFor(v), currency),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => Navigator.of(context).pop(v),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (variant != null && mounted) _add(product, variant);
  }

  ModerationSubject get _subject =>
      ModerationSubject(businessId: _info!.id, businessName: _info!.name, logoUrl: _info!.logoUrl);

  Future<void> _reportProduct(BoutiqueProduct product) async {
    final outcome = await showReportSheet(
      context,
      repository: widget.repository,
      store: widget.store,
      subject: _subject,
      target: ReportTarget.product,
      targetId: product.id,
      targetName: product.name,
    );
    if (outcome == ReportOutcome.blocked && mounted) Navigator.of(context).pop();
  }

  Future<void> _unblock() async {
    await widget.store.unblockBusiness(_blocked!.id);
    if (!mounted) return;
    setState(() => _blocked = null);
    await _load();
  }

  bool _linkedProductHandled = false;

  /// Une seule fois, après le chargement réseau (le cache peut dater d'avant le produit)
  void _openLinkedProduct() {
    final id = widget.openProductId;
    if (id == null || _linkedProductHandled) return;
    _linkedProductHandled = true;
    final product = _products.where((p) => p.id == id).firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (product != null) {
        _showDetails(product);
      } else {
        // Masqué, supprimé ou plus en ligne : la boutique reste ouverte
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Ce produit n’est plus en vente. Voici les autres produits de la boutique.')),
        );
      }
    });
  }

  Future<void> _showDetails(BoutiqueProduct product) async {
    final currency = _info!.currency;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(aspectRatio: 1, child: ProductImage(url: product.imageUrl)),
            ),
            const SizedBox(height: 16),
            Text(product.name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              product.priceVaries
                  ? 'À partir de ${formatCurrency(product.fromPrice, currency)}'
                  : formatCurrency(product.fromPrice, currency),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            if (product.hasVariants) ...[
              const SizedBox(height: 2),
              Text(
                product.variants.length == 1
                    ? 'Option : ${product.variants.single.name}'
                    : '${product.variants.length} options, à choisir à l’ajout au panier',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if ((product.description ?? '').isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(product.description!),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: product.outOfStock
                  ? null
                  : () {
                      Navigator.of(context).pop();
                      product.hasVariants ? _chooseVariant(product) : _add(product);
                    },
              icon: const Icon(Icons.add_shopping_cart),
              label: Text(product.outOfStock ? 'Épuisé' : 'Ajouter au panier'),
            ),
            const SizedBox(height: 8),
            // Builder : le contexte du bouton sert d'ancre à la feuille de partage (iPad)
            Builder(
              builder: (buttonContext) => OutlinedButton.icon(
                onPressed: () => _shareProduct(buttonContext, product),
                icon: const Icon(Icons.share_outlined),
                label: const Text('Partager (WhatsApp, Statut…)'),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  _reportProduct(product);
                },
                icon: const Icon(Icons.flag_outlined, size: 18),
                label: const Text('Signaler ce produit'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Photo + description + lien de la boutique, vers WhatsApp (Statut ou discussion),
  /// Facebook, Instagram… — même partage que depuis l'espace partenaire.
  Future<void> _shareProduct(BuildContext buttonContext, BoutiqueProduct product) {
    final info = _info!;
    return ProductShare.share(
      buttonContext,
      ShareItem.product(
        ref: info.publicRef,
        id: product.id,
        name: product.name,
        // Produit à options : le prix de la moins chère, annoncé « À partir de »
        price: product.fromPrice,
        priceFrom: product.priceVaries,
        currency: info.currency,
        shopName: info.name,
        description: product.description,
        imageUrl: product.imageUrl,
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

  Future<void> _openCheckout() async {
    if (_refuseClosed()) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CheckoutScreen(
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
    final info = _info;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: info == null ? null : Text(info.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (info != null) FavoriteButton(store: widget.store, info: info, kind: VisitKind.boutique),
          if (info != null)
            PopupMenuButton<_SortKey>(
              tooltip: 'Trier',
              icon: const Icon(Icons.swap_vert_rounded),
              initialValue: _sort,
              onSelected: (value) => setState(() => _sort = value),
              itemBuilder: (_) => [
                for (final key in _SortKey.values)
                  PopupMenuItem(value: key, child: Text(key.label)),
              ],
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
              child: _CartBar(
                count: _cart.count,
                total: formatCurrency(_cart.total, info.currency),
                onPressed: _openCheckout,
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const _CatalogSkeleton();
    if (_blocked != null) return BlockedBusinessView(name: _blocked!.name, onUnblock: _unblock);
    if (_error != null || _info == null) {
      return ErrorView(
        message: _error ?? 'Boutique introuvable.',
        onRetry: _load,
        secondary: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Retour à mes boutiques'),
        ),
      );
    }

    final categories = _categories;
    final products = _filtered;
    return RefreshIndicator(
      onRefresh: () => _load(showSpinner: false),
      child: CustomScrollView(
        slivers: [
          if (_offlineSince != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: OfflineBanner(
                  savedAt: _offlineSince!,
                  detail: 'Prix et stock vérifiés à la commande.',
                  onRetry: () => _load(showSpinner: false),
                ),
              ),
            ),
          if (_closed)
            const SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 0), child: ShopClosedBanner()),
            ),
          SliverToBoxAdapter(
            child: _ShopHeader(
              info: _info!,
              rating: ReviewSummaryLine(
                repository: widget.repository,
                businessId: _info!.id,
                businessName: _info!.name,
              ),
              productCount: _products.length,
              activity: _activity(categories),
              selectedId: _categoryId,
              onSelected: (id) => setState(() => _categoryId = id),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: TextField(
                onChanged: (value) => setState(() => _search = value),
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Rechercher dans la boutique',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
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
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Inclure les épuisés'),
                    selected: _showOutOfStock,
                    onSelected: (value) => setState(() => _showOutOfStock = value),
                  ),
                ],
              ),
            ),
          ),
          if (products.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _EmptyCatalog(
                noProducts: _products.isEmpty,
                hiddenSoldOut: _hiddenSoldOut,
                searching: _search.trim().isNotEmpty,
                inCategory: _categoryId != null,
                onShowSoldOut: () => setState(() => _showOutOfStock = true),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              sliver: SliverGrid(
                // Le texte grandit avec la taille de texte choisie : la photo garde sa hauteur
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  mainAxisExtent:
                      _ProductCard.photoHeight + MediaQuery.textScalerOf(context).scale(_ProductCard.textHeight),
                  mainAxisSpacing: 20,
                  crossAxisSpacing: 14,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _ProductCard(
                    product: products[index],
                    currency: _info!.currency,
                    cart: _cart,
                    onTap: () => _showDetails(products[index]),
                    onAdd: () => products[index].hasVariants
                        ? _chooseVariant(products[index])
                        : _add(products[index]),
                  ),
                  childCount: products.length,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Catalogue vide à l'écran : dit pourquoi (rien en ligne, tout épuisé, rien ne
/// correspond) et propose la seule action utile.
class _EmptyCatalog extends StatelessWidget {
  const _EmptyCatalog({
    required this.noProducts,
    required this.hiddenSoldOut,
    required this.searching,
    required this.inCategory,
    required this.onShowSoldOut,
  });

  final bool noProducts;

  /// Produits qui correspondent mais sont épuisés (cachés par défaut)
  final int hiddenSoldOut;
  final bool searching;
  final bool inCategory;
  final VoidCallback onShowSoldOut;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final soldOut = !noProducts && hiddenSoldOut > 0;
    final (IconData icon, String title, String? detail) = switch (true) {
      _ when noProducts => (
          Icons.storefront_outlined,
          'Cette boutique n’a pas encore de produits en ligne.',
          'Revenez bientôt, ou appelez la boutique.',
        ),
      _ when soldOut && !searching && !inCategory => (
          Icons.inventory_2_outlined,
          'Tous les produits sont épuisés pour le moment.',
          'La boutique les remettra en vente dès son réassort.',
        ),
      _ when soldOut => (
          Icons.inventory_2_outlined,
          hiddenSoldOut == 1 ? 'Le seul produit trouvé est épuisé.' : 'Les produits trouvés sont tous épuisés.',
          null,
        ),
      _ when searching => (
          Icons.search_off_rounded,
          'Aucun produit ne correspond à votre recherche.',
          'Essayez un autre mot, ou choisissez « Tout ».',
        ),
      _ => (Icons.search_off_rounded, 'Aucun produit dans cette catégorie.', null),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 32, 32, 64),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 40, color: scheme.outline),
          const SizedBox(height: 12),
          Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
          if (detail != null) ...[
            const SizedBox(height: 4),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
          if (soldOut) ...[
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onShowSoldOut,
              child: Text(hiddenSoldOut == 1 ? 'Voir le produit épuisé' : 'Voir les $hiddenSoldOut produits épuisés'),
            ),
          ],
        ],
      ),
    );
  }
}

class _ProductCard extends StatelessWidget {
  const _ProductCard({
    required this.product,
    required this.currency,
    required this.cart,
    required this.onTap,
    required this.onAdd,
  });

  final BoutiqueProduct product;
  final String currency;
  final Cart cart;
  final VoidCallback onTap;
  final VoidCallback onAdd;

  /// Photo, puis texte (nom sur 2 lignes, prix sur 1 à 2) à la taille de texte 1
  static const photoHeight = 176.0;
  static const textHeight = 92.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radius = BorderRadius.circular(10);
    final price = formatCurrency(product.fromPrice, currency);
    // Lecteur d'écran : la carte est annoncée comme un bouton « nom, prix » ; les
    // boutons + / − posés sur la photo restent accessibles séparément
    return Semantics(
      container: true,
      button: true,
      label: [
        product.name,
        product.priceVaries ? 'à partir de $price' : price,
        if (product.outOfStock) 'épuisé',
      ].join(', '),
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      borderRadius: radius,
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: ClipRRect(
                      borderRadius: radius,
                      child: Opacity(
                        opacity: product.outOfStock ? 0.45 : 1,
                        child: ProductImage(url: product.imageUrl),
                      ),
                    ),
                  ),
                  if (product.outOfStock)
                    Positioned(
                      left: 8,
                      top: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: scheme.inverseSurface,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        // Déjà dans l'annonce de la carte
                        child: ExcludeSemantics(child: Text(
                          'Épuisé',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onInverseSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        )),
                      ),
                    )
                  else
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: ListenableBuilder(
                        listenable: cart,
                        builder: (context, _) => _QuantityControl(product: product, cart: cart, onAdd: onAdd),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            ExcludeSemantics(
              child: Text(
                product.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.25),
              ),
            ),
            const SizedBox(height: 2),
            ExcludeSemantics(
              child: Text.rich(
                TextSpan(
                  children: [
                    // Options à prix différents : le prix le plus bas, annoncé comme tel
                    if (product.priceVaries)
                      TextSpan(
                        text: 'À partir de ',
                        style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w400),
                      ),
                    TextSpan(text: price),
                  ],
                ),
                // Carte étroite : « À partir de » passe à la ligne, le montant n'est jamais coupé
                maxLines: 2,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: product.outOfStock ? scheme.onSurfaceVariant : scheme.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bouton « + » posé sur la photo ; devient un sélecteur de quantité une fois au panier.
class _QuantityControl extends StatelessWidget {
  const _QuantityControl({required this.product, required this.cart, required this.onAdd});

  final BoutiqueProduct product;
  final Cart cart;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final qty = product.hasVariants ? cart.quantityOfProduct(product.id) : cart.quantityOf(product);
    final countStyle = theme.textTheme.titleSmall?.copyWith(
      color: scheme.surface,
      fontWeight: FontWeight.w800,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget round({required IconData icon, required String tooltip, required VoidCallback onPressed}) =>
        IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          iconSize: 20,
          color: scheme.surface,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          icon: Icon(icon),
        );

    final Widget content;
    if (qty == 0) {
      content = round(
        icon: Icons.add_rounded,
        tooltip: product.hasVariants ? 'Choisir une option' : 'Ajouter au panier',
        onPressed: onAdd,
      );
    } else if (product.hasVariants) {
      // Les options se choisissent dans la feuille dédiée : on affiche le total au panier
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(padding: const EdgeInsets.only(left: 14), child: Text('$qty', style: countStyle)),
          round(icon: Icons.add_rounded, tooltip: 'Choisir une autre option', onPressed: onAdd),
        ],
      );
    } else {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          round(
            icon: Icons.remove_rounded,
            tooltip: 'Retirer un',
            onPressed: () => cart.decrement(cartKey(product.id)),
          ),
          Text('$qty', style: countStyle),
          round(icon: Icons.add_rounded, tooltip: 'Ajouter un', onPressed: onAdd),
        ],
      );
    }

    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.centerRight,
      child: Material(
        color: scheme.onSurface,
        shape: const StadiumBorder(),
        elevation: 2,
        shadowColor: Colors.black38,
        child: content,
      ),
    );
  }
}

/// Barre panier : nombre d'articles, accès au panier, total.
class _CartBar extends StatelessWidget {
  const _CartBar({required this.count, required this.total, required this.onPressed});

  final int count;
  final String total;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: ElmColors.navy,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onPressed,
        child: SizedBox(
          height: 58,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Container(
                  constraints: const BoxConstraints(minWidth: 30),
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: ElmColors.sun, borderRadius: BorderRadius.circular(15)),
                  child: Text(
                    '$count',
                    style: theme.textTheme.labelLarge?.copyWith(color: ElmColors.ink, fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  'Voir le panier',
                  style: theme.textTheme.titleMedium?.copyWith(color: Colors.white),
                ),
                const Spacer(),
                Text(
                  total,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// En-tête de la boutique, comme son enseigne : logo, nom, adresse, appel.
class _ShopHeader extends StatelessWidget {
  const _ShopHeader({
    required this.info,
    required this.productCount,
    required this.activity,
    required this.selectedId,
    required this.onSelected,
    this.rating,
  });

  final BoutiqueInfo info;
  final int productCount;
  final Widget? rating;

  /// Catégories principales de la boutique, cliquables (filtre du catalogue)
  final List<ShopActivity> activity;
  final String? selectedId;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    final hasPhone = (info.phone ?? info.phone2 ?? '').isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShopIdentity(
            name: info.name,
            logoUrl: info.logoUrl,
            activity: activity,
            description: info.description,
            selectedId: selectedId,
            onSelected: onSelected,
            rating: rating,
            details: [
              if ((info.address ?? '').isNotEmpty) info.address!,
              productCount == 1 ? '1 produit' : '$productCount produits',
              info.deliveryPricing.label(info.currency) ?? 'Retrait en boutique uniquement',
            ],
          ),
          if (hasPhone || info.location != null) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (hasPhone)
                  OutlinedButton.icon(
                    onPressed: () => callShop(context, info.phone, info.phone2),
                    icon: const Icon(Icons.call_outlined, size: 18),
                    label: const Text('Appeler la boutique'),
                  ),
                if (info.location != null)
                  ShopLocationButton(name: info.name, point: info.location!, address: info.address),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Squelette du catalogue pendant le chargement.
class _CatalogSkeleton extends StatelessWidget {
  const _CatalogSkeleton();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget block(double? width, double height, [double radius = 4]) => Container(
          width: width,
          height: height,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(radius)),
        );
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            block(64, 64, 14),
            const SizedBox(width: 14),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [block(170, 20), const SizedBox(height: 8), block(110, 12)],
            ),
          ],
        ),
        const SizedBox(height: 20),
        block(null, 48, 10),
        const SizedBox(height: 20),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 20,
          crossAxisSpacing: 14,
          childAspectRatio: 0.72,
          children: [
            for (var i = 0; i < 4; i++)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: block(null, double.infinity, 10)),
                  const SizedBox(height: 8),
                  block(120, 12),
                  const SizedBox(height: 6),
                  block(70, 14),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

