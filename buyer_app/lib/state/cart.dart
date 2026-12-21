import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/local_store.dart' show SavedCartLine;
import '../models/boutique.dart';
import '../utils/format.dart';

class CartLine {
  CartLine({
    required this.productId,
    required this.name,
    required this.unitPrice,
    required this.quantity,
    this.variantId,
    this.maxQuantity,
    this.productStock,
    this.stockPerUnit = 1,
  });

  final String productId;
  final String? variantId;
  final String name;
  final double unitPrice;
  final int? maxQuantity;

  /// Stock du produit, partagé par toutes ses variantes (null = stock non suivi)
  final int? productStock;

  /// Unités de [productStock] consommées par article de cette ligne
  final double stockPerUnit;
  int quantity;

  String get key => cartKey(productId, variantId);
  double get total => unitPrice * quantity;
  bool get atMax => maxQuantity != null && quantity >= maxQuantity!;
}

String cartKey(String productId, [String? variantId]) =>
    variantId == null ? productId : '$productId:$variantId';

/// Prix d'un article du panier qui a changé dans la boutique
typedef PriceChange = ({String name, double before, double after});

/// « Savon : 1 000 F → 1 200 F », un article par ligne
String priceChangeLines(List<PriceChange> changes, String currency) => changes
    .map((c) => '${c.name} : ${formatCurrency(c.before, currency)} → ${formatCurrency(c.after, currency)}')
    .join('\n');

/// Panier d'une boutique (un panier par écran boutique, comme sur le web).
class Cart extends ChangeNotifier {
  final Map<String, CartLine> _lines = {};

  List<CartLine> get lines => _lines.values.toList(growable: false);
  bool get isEmpty => _lines.isEmpty;
  int get count => _lines.values.fold(0, (sum, line) => sum + line.quantity);
  double get total => _lines.values.fold(0.0, (sum, line) => sum + line.total);

  int quantityOf(BoutiqueProduct product, [BoutiqueVariant? variant]) =>
      _lines[cartKey(product.id, variant?.id)]?.quantity ?? 0;

  /// Quantité totale d'un produit, toutes variantes confondues.
  int quantityOfProduct(String productId) => _lines.values
      .where((line) => line.productId == productId)
      .fold(0, (sum, line) => sum + line.quantity);

  /// Unités du stock du produit déjà prises par le panier, toutes variantes confondues
  double _stockUsed(String productId) => _lines.values
      .where((line) => line.productId == productId)
      .fold(0.0, (sum, line) => sum + line.quantity * line.stockPerUnit);

  /// Un article de plus tient-il dans le stock du produit ? create_boutique_order
  /// vérifie products.stock pour la somme des lignes (× consommation de la variante) :
  /// borner chaque ligne seule laissait commander 5 « Rouge » + 5 « Bleu » sur 5 en stock.
  bool _fitsProductStock(String productId, int? productStock, double perUnit) =>
      productStock == null || _stockUsed(productId) + perUnit <= productStock + 1e-9;

  /// Combien d'articles peuvent encore s'ajouter à ceux du panier (null = stock non
  /// suivi) : mêmes limites que [add], stock partagé par toutes les options compris.
  int? availableFor(BoutiqueProduct product, [BoutiqueVariant? variant]) {
    final max = product.maxQuantity(variant);
    if (max == null) return null;
    final left = (product.stock ?? 0) - _stockUsed(product.id) + 1e-9;
    final byProduct = (left / (variant?.stockConsumption ?? 1)).floor();
    return math.max(0, math.min(max - quantityOf(product, variant), byProduct));
  }

  /// Retourne false si le stock disponible est atteint.
  bool add(BoutiqueProduct product, [BoutiqueVariant? variant]) => addMany(product, variant, 1) == 1;

  /// Ajoute [quantity] articles d'un coup (un seul changement du panier). Retourne le
  /// nombre ajouté : moins que demandé si le stock disponible est atteint.
  int addMany(BoutiqueProduct product, BoutiqueVariant? variant, int quantity) {
    var added = 0;
    while (added < quantity && _addOne(product, variant)) {
      added++;
    }
    if (added > 0) notifyListeners();
    return added;
  }

  bool _addOne(BoutiqueProduct product, BoutiqueVariant? variant) {
    final key = cartKey(product.id, variant?.id);
    final existing = _lines[key];
    if (existing != null) {
      if (!canIncrement(key)) return false;
      existing.quantity++;
      return true;
    }
    final max = product.maxQuantity(variant);
    if (max != null && max <= 0) return false;
    final productStock = product.trackStock ? (product.stock ?? 0) : null;
    final perUnit = variant?.stockConsumption ?? 1;
    if (!_fitsProductStock(product.id, productStock, perUnit)) return false;
    _lines[key] = CartLine(
      productId: product.id,
      variantId: variant?.id,
      name: variant == null ? product.name : '${product.name} — ${variant.name}',
      unitPrice: product.priceFor(variant),
      quantity: 1,
      maxQuantity: max,
      productStock: productStock,
      stockPerUnit: perUnit,
    );
    return true;
  }

  /// Le bouton « + » de cette ligne est-il utilisable ?
  bool canIncrement(String key) {
    final line = _lines[key];
    return line != null &&
        !line.atMax &&
        _fitsProductStock(line.productId, line.productStock, line.stockPerUnit);
  }

  bool increment(String key) {
    if (!canIncrement(key)) return false;
    _lines[key]!.quantity++;
    notifyListeners();
    return true;
  }

  void decrement(String key) {
    final line = _lines[key];
    if (line == null) return;
    if (line.quantity <= 1) {
      _lines.remove(key);
    } else {
      line.quantity--;
    }
    notifyListeners();
  }

  /// Ligne retirée remise à sa place (« Annuler » après le dernier « − »). Sans effet
  /// si l'article est revenu entre-temps par un autre chemin.
  void reinsert(CartLine line, int index) {
    if (_lines.containsKey(line.key)) return;
    final entries = _lines.entries.toList()..insert(index.clamp(0, _lines.length), MapEntry(line.key, line));
    _lines
      ..clear()
      ..addEntries(entries);
    notifyListeners();
  }

  /// Prix et stock relus dans la boutique, quantités gardées. Un article retiré de la
  /// vente reste tel quel : le serveur le refuse, le client le retire du panier.
  /// Renvoie les prix qui ont changé, pour les montrer au client ([priceChangeLines]).
  List<PriceChange> refresh(List<BoutiqueProduct> products) {
    final changes = <PriceChange>[];
    for (final line in lines) {
      final product = products.where((p) => p.id == line.productId).firstOrNull;
      final variant = product?.variants.where((v) => v.id == line.variantId).firstOrNull;
      if (product == null || (line.variantId != null && variant == null)) continue;
      final price = product.priceFor(variant);
      if (price != line.unitPrice) changes.add((name: line.name, before: line.unitPrice, after: price));
      _lines[line.key] = CartLine(
        productId: line.productId,
        variantId: line.variantId,
        name: line.name,
        unitPrice: price,
        quantity: line.quantity,
        maxQuantity: product.maxQuantity(variant),
        productStock: product.trackStock ? (product.stock ?? 0) : null,
        stockPerUnit: variant?.stockConsumption ?? 1,
      );
    }
    notifyListeners();
    return changes;
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }

  /// Ce qui est gardé sur le téléphone : articles et quantités, pas les prix
  List<SavedCartLine> toSaved() => [
        for (final line in _lines.values)
          SavedCartLine(itemId: line.productId, variantId: line.variantId, quantity: line.quantity, name: line.name),
      ];

  /// Panier gardé remis en place avec le catalogue actuel (prix et stock du moment).
  /// Renvoie les lignes qui n'ont pas pu être remises en entier : article retiré
  /// de la vente, option disparue ou stock devenu insuffisant.
  List<SavedCartLine> restore(List<SavedCartLine> saved, List<BoutiqueProduct> products) {
    final missing = <SavedCartLine>[];
    for (final line in saved) {
      final product = products.where((p) => p.id == line.itemId).firstOrNull;
      final variant = line.variantId == null
          ? null
          : product?.variants.where((v) => v.id == line.variantId).firstOrNull;
      if (product == null || (line.variantId != null && variant == null) || (variant == null && product.hasVariants)) {
        missing.add(line);
        continue;
      }
      var placed = 0;
      while (placed < line.quantity && add(product, variant)) {
        placed++;
      }
      if (placed < line.quantity) missing.add(line);
    }
    return missing;
  }

  /// Format attendu par la RPC create_boutique_order.
  List<Map<String, Object?>> toOrderItems() => _lines.values
      .map(
        (line) => {
          'product_id': line.productId,
          'variant_id': line.variantId,
          'name': line.name,
          'price': line.unitPrice,
          'quantity': line.quantity,
        },
      )
      .toList();
}

/// Message quand un panier gardé n'a pas pu être remis en entier ; null si tout y est.
/// [request] : demande de prestations plutôt que panier de produits.
String? cartRestoreMessage(List<SavedCartLine> missing, {bool request = false}) {
  if (missing.isEmpty) return null;
  final found = request ? 'Votre demande a été retrouvée' : 'Votre panier a été retrouvé';
  final names = [
    for (final line in missing)
      if (line.name.trim().isNotEmpty) line.name.trim(),
  ];
  if (names.isEmpty) {
    return request
        ? '$found, mais certaines prestations ne sont plus proposées.'
        : '$found, mais certains articles ne sont plus disponibles.';
  }
  return '$found · ${request ? 'plus proposé' : 'plus disponible'} : '
      '${names.take(2).join(', ')}${names.length > 2 ? '…' : ''}';
}
