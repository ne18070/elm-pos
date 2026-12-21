import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/boutique.dart';
import '../state/cart.dart';
import '../utils/format.dart';
import 'common.dart';

/// Fiche d'un produit. L'option et la quantité se choisissent ici, et « Ajouter au
/// panier » reste fixé en bas quelle que soit la longueur de la description.
Future<void> showProductSheet(
  BuildContext context, {
  required BoutiqueProduct product,
  required String currency,
  required Cart cart,
  required void Function(BoutiqueVariant? variant, int quantity) onAdd,
  required void Function(BuildContext buttonContext) onShare,
  required VoidCallback onReport,
}) {
  // Sans photo, une fiche moins haute : pas de grand vide au-dessus du bouton
  final opening = (product.imageUrl ?? '').isEmpty ? 0.6 : 0.9;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: opening,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scroll) => _ProductSheet(
        product: product,
        currency: currency,
        cart: cart,
        scroll: scroll,
        onAdd: onAdd,
        onShare: onShare,
        onReport: onReport,
      ),
    ),
  );
}

class _ProductSheet extends StatefulWidget {
  const _ProductSheet({
    required this.product,
    required this.currency,
    required this.cart,
    required this.scroll,
    required this.onAdd,
    required this.onShare,
    required this.onReport,
  });

  final BoutiqueProduct product;
  final String currency;
  final Cart cart;
  final ScrollController scroll;
  final void Function(BoutiqueVariant? variant, int quantity) onAdd;
  final void Function(BuildContext buttonContext) onShare;
  final VoidCallback onReport;

  @override
  State<_ProductSheet> createState() => _ProductSheetState();
}

class _ProductSheetState extends State<_ProductSheet> {
  /// Une seule option : rien à choisir
  late BoutiqueVariant? _variant = _product.variants.length == 1 ? _product.variants.single : null;

  /// Quantité demandée ; [_count] la borne à ce qui reste de l'option choisie
  int _wanted = 1;

  /// « Ajouter » touché avant d'avoir choisi une option
  bool _variantMissing = false;
  final _optionsKey = GlobalKey();

  /// Du nom aux options : ce qui doit se voir sans faire défiler
  final _essentialsKey = GlobalKey();

  /// Hauteur laissée à la photo ; null avant la première mesure
  double? _photoRoom;

  BoutiqueProduct get _product => widget.product;

  bool get _mustChoose => _product.hasVariants && _variant == null;

  bool get _soldOut =>
      _product.outOfStock || (_product.hasVariants && _product.variants.every(_product.variantOutOfStock));

  /// Combien peuvent encore s'ajouter à ceux du panier (null = stock non suivi).
  /// Option pas encore choisie : le plus que l'une d'elles permet.
  int? get _left => _mustChoose
      ? _product.variants
          .map((v) => widget.cart.availableFor(_product, v))
          .reduce((a, b) => a == null || b == null ? null : math.max(a, b))
      : widget.cart.availableFor(_product, _variant);

  int get _count {
    final left = _left;
    return left == null ? _wanted : math.max(1, math.min(_wanted, left));
  }

  void _add() {
    if (_mustChoose) {
      setState(() => _variantMissing = true);
      Scrollable.ensureVisible(
        _optionsKey.currentContext!,
        alignment: 0.2,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    final count = _count;
    Navigator.of(context).pop();
    widget.onAdd(_variant, count);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // À l'ouverture (la fiche est encore sous l'écran), puis si l'écran tourne ou si la
    // taille du texte change
    MediaQuery.sizeOf(context);
    MediaQuery.textScalerOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitPhoto());
  }

  /// Photo carrée si le prix et toutes les options tiennent dessous, sinon moins haute :
  /// sur un petit écran, une option cachée plus bas passerait pour inexistante. Le début
  /// de la suite dépasse (48) : on voit qu'il y a encore à lire. Téléphone couché : la
  /// moitié de la place au plus, le nom et le prix restent visibles.
  void _fitPhoto() {
    final essentials = mounted ? _essentialsKey.currentContext?.size?.height : null;
    if (essentials == null || !widget.scroll.hasClients) return;
    final visible = widget.scroll.position.viewportDimension;
    setState(() => _photoRoom = math.max(math.min(160, visible / 2), visible - essentials - _photoGap - 48));
  }

  static const _photoGap = 16.0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        // Panier de la dernière visite remis pendant que la fiche est ouverte
        listenable: widget.cart,
        builder: (context, _) {
          final left = _left;
          final count = _count;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                // Pas une ListView : les options doivent exister même hors de l'écran,
                // on y fait défiler quand il en manque une
                child: SingleChildScrollView(
                  controller: widget.scroll,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: _content(context, left, count),
                ),
              ),
              _AddBar(
                label: _soldOut
                    ? 'Épuisé'
                    : left == 0
                        ? 'Stock disponible atteint'
                        : count > 1
                            ? 'Ajouter $count au panier'
                            : 'Ajouter au panier',
                total: _soldOut || left == 0 || _mustChoose
                    ? null
                    : formatCurrency(_product.priceFor(_variant) * count, widget.currency),
                onPressed: _soldOut || left == 0 ? null : _add,
              ),
            ],
          );
        },
      );

  Widget _content(BuildContext context, int? left, int count) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final inCart = widget.cart.quantityOfProduct(_product.id);
    final canAdd = !_soldOut && left != 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if ((_product.imageUrl ?? '').isNotEmpty) ...[
          LayoutBuilder(
            builder: (context, constraints) => SizedBox(
              height: math.min(constraints.maxWidth, _photoRoom ?? constraints.maxWidth),
              child: _Photo(product: _product),
            ),
          ),
          const SizedBox(height: _photoGap),
        ],
        Column(
          key: _essentialsKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_product.name, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            // Texte agrandi : la quantité passe sous le prix, qui n'est jamais coupé
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_mustChoose && _product.priceVaries) Text('À partir de', style: theme.textTheme.bodySmall),
                    Text(
                      formatCurrency(_mustChoose ? _product.fromPrice : _product.priceFor(_variant), widget.currency),
                      style: theme.textTheme.titleLarge?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    // Pourquoi « + » ne va pas plus loin (une fois l'option choisie : chacune a
                    // son stock). À côté de la quantité : les options dessous ne bougent pas
                    if (canAdd && !_mustChoose && count == left)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          left == 1 ? 'Dernier disponible' : 'Plus que $left disponibles',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
                if (canAdd)
                  _QuantityStepper(
                    count: count,
                    onRemove: count > 1 ? () => setState(() => _wanted = count - 1) : null,
                    onAdd: left == null || count < left ? () => setState(() => _wanted = count + 1) : null,
                  ),
              ],
            ),
            if (inCart > 0) ...[
              const SizedBox(height: 6),
              Text('Déjà $inCart dans votre panier', style: theme.textTheme.bodySmall),
            ],
            if (_product.hasVariants) ...[const SizedBox(height: 20), _options(theme)],
          ],
        ),
        if ((_product.description ?? '').isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(_product.description!, style: theme.textTheme.bodyMedium),
        ],
        const SizedBox(height: 24),
        // Builder : le contexte du bouton sert d'ancre à la feuille de partage (iPad)
        Builder(
          builder: (buttonContext) => OutlinedButton.icon(
            onPressed: () => widget.onShare(buttonContext),
            icon: const Icon(Icons.share_outlined),
            label: const Text('Partager (WhatsApp, Statut…)'),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: TextButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              widget.onReport();
            },
            icon: const Icon(Icons.flag_outlined, size: 18),
            label: const Text('Signaler ce produit'),
          ),
        ),
      ],
    );
  }

  Widget _options(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      key: _optionsKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: _variantMissing,
          child: Row(
            children: [
              if (_variantMissing) ...[
                Icon(Icons.error_outline_rounded, size: 20, color: scheme.error),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  _variantMissing
                      ? 'Choisissez d’abord une option'
                      : _product.variants.length == 1
                          ? 'Option'
                          : 'Choisissez une option',
                  style: theme.textTheme.titleSmall?.copyWith(color: _variantMissing ? scheme.error : null),
                ),
              ),
              if (_product.variants.length > 1)
                Text('${_product.variants.length} options', style: theme.textTheme.bodySmall),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final v in _product.variants)
              _OptionTile(
                name: v.name,
                price: _product.priceVaries ? formatCurrency(_product.priceFor(v), widget.currency) : null,
                selected: v == _variant,
                onTap: _product.variantOutOfStock(v)
                    ? null
                    : () => setState(() {
                          _variant = v;
                          _variantMissing = false;
                        }),
              ),
          ],
        ),
      ],
    );
  }
}

/// Photo de la fiche, rognée au format disponible ; la toucher la montre en entier.
class _Photo extends StatelessWidget {
  const _Photo({required this.product});

  final BoutiqueProduct product;

  void _open(BuildContext context) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(product.name)),
            body: InteractiveViewer(
              maxScale: 4,
              child: SizedBox.expand(child: ProductImage.zoomable(url: product.imageUrl)),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Voir la photo en entier',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ProductImage(url: product.imageUrl),
            const Positioned(
              right: 8,
              bottom: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                child: Padding(
                  padding: EdgeInsets.all(7),
                  child: Icon(Icons.zoom_out_map_rounded, size: 18, color: Colors.white),
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(onTap: () => _open(context)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Une option du produit (taille, couleur, format…), à toucher pour la choisir.
class _OptionTile extends StatelessWidget {
  const _OptionTile({required this.name, required this.selected, this.price, this.onTap});

  final String name;

  /// Prix de cette option, quand elles n'ont pas toutes le même
  final String? price;
  final bool selected;

  /// null : épuisée
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final soldOut = onTap == null;
    final detail = soldOut ? 'Épuisé' : price;
    final color = soldOut
        ? scheme.onSurfaceVariant
        : selected
            ? scheme.onPrimaryContainer
            : scheme.onSurface;
    const radius = BorderRadius.all(Radius.circular(10));
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        checked: selected,
        enabled: !soldOut,
        child: Material(
          color: selected ? scheme.primaryContainer : scheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: selected
                  ? scheme.primary
                  : soldOut
                      ? scheme.outlineVariant
                      : scheme.outline,
              width: selected ? 2 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minWidth: 56, minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    name,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                      decoration: soldOut ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  if (detail != null)
                    Text(detail, style: theme.textTheme.bodySmall?.copyWith(color: color, height: 1.25)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuantityStepper extends StatelessWidget {
  const _QuantityStepper({required this.count, this.onRemove, this.onAdd});

  final int count;
  final VoidCallback? onRemove;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget round(IconData icon, String tooltip, VoidCallback? onPressed) => IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          iconSize: 20,
          color: scheme.onSurface,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          icon: Icon(icon),
        );
    return Material(
      color: scheme.surface,
      shape: StadiumBorder(side: BorderSide(color: scheme.outline)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          round(Icons.remove_rounded, 'Diminuer la quantité', onRemove),
          Semantics(
            label: 'Quantité : $count',
            liveRegion: true,
            excludeSemantics: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 24),
              child: Text(
                '$count',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          round(Icons.add_rounded, 'Augmenter la quantité', onAdd),
        ],
      ),
    );
  }
}

/// Bouton d'ajout fixé en bas de la fiche, avec le montant de ce qui s'ajoute.
class _AddBar extends StatelessWidget {
  const _AddBar({required this.label, required this.onPressed, this.total});

  final String label;
  final String? total;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8)),
            child: total == null
                ? Text(label, textAlign: TextAlign.center)
                // Texte agrandi ou gros montant : le total passe à la ligne, rien n'est coupé
                : SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      children: [Text(label), Text(total!)],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
