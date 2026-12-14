import 'package:flutter/foundation.dart';

import '../models/boutique.dart';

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

  /// Retourne false si le stock disponible est atteint.
  bool add(BoutiqueProduct product, [BoutiqueVariant? variant]) {
    final key = cartKey(product.id, variant?.id);
    final existing = _lines[key];
    if (existing != null) return increment(key);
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
    notifyListeners();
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

  /// Prix et stock relus dans la boutique, quantités gardées. Un article retiré de la
  /// vente reste tel quel : le serveur le refuse, le client le retire du panier.
  void refresh(List<BoutiqueProduct> products) {
    for (final line in lines) {
      final product = products.where((p) => p.id == line.productId).firstOrNull;
      final variant = product?.variants.where((v) => v.id == line.variantId).firstOrNull;
      if (product == null || (line.variantId != null && variant == null)) continue;
      _lines[line.key] = CartLine(
        productId: line.productId,
        variantId: line.variantId,
        name: line.name,
        unitPrice: product.priceFor(variant),
        quantity: line.quantity,
        maxQuantity: product.maxQuantity(variant),
        productStock: product.trackStock ? (product.stock ?? 0) : null,
        stockPerUnit: variant?.stockConsumption ?? 1,
      );
    }
    notifyListeners();
  }

  void clear() {
    _lines.clear();
    notifyListeners();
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
