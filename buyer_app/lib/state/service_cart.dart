import 'package:flutter/foundation.dart';

import '../data/local_store.dart' show SavedCartLine;
import '../models/service.dart';

class ServiceCartLine {
  ServiceCartLine({required this.item, this.quantity = 1});

  final ServiceItem item;
  int quantity;

  double get total => item.price * quantity;
}

/// Prestations choisies pour une demande de service (une par écran services).
class ServiceCart extends ChangeNotifier {
  final Map<String, ServiceCartLine> _lines = {};

  List<ServiceCartLine> get lines => _lines.values.toList(growable: false);
  bool get isEmpty => _lines.isEmpty;
  int get count => _lines.values.fold(0, (sum, line) => sum + line.quantity);
  double get total => _lines.values.fold(0.0, (sum, line) => sum + line.total);

  /// Une prestation au moins est « sur devis » : le total n'est pas complet
  bool get hasQuoteItems => _lines.values.any((line) => line.item.onQuote);

  int quantityOf(ServiceItem item) => _lines[item.id]?.quantity ?? 0;

  void add(ServiceItem item) {
    final line = _lines[item.id];
    if (line == null) {
      _lines[item.id] = ServiceCartLine(item: item);
    } else {
      line.quantity++;
    }
    notifyListeners();
  }

  void decrement(ServiceItem item) {
    final line = _lines[item.id];
    if (line == null) return;
    if (line.quantity <= 1) {
      _lines.remove(item.id);
    } else {
      line.quantity--;
    }
    notifyListeners();
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }

  /// Ce qui est gardé sur le téléphone : prestations et quantités, pas les prix
  List<SavedCartLine> toSaved() => [
        for (final line in _lines.values) SavedCartLine(itemId: line.item.id, quantity: line.quantity, name: line.item.name),
      ];

  /// Demande gardée remise en place avec le catalogue actuel ; renvoie les
  /// prestations qui ne sont plus proposées
  List<SavedCartLine> restore(List<SavedCartLine> saved, List<ServiceItem> catalog) {
    final missing = <SavedCartLine>[];
    for (final line in saved) {
      final item = catalog.where((i) => i.id == line.itemId).firstOrNull;
      if (item == null) {
        missing.add(line);
        continue;
      }
      final existing = _lines[item.id];
      if (existing == null) {
        _lines[item.id] = ServiceCartLine(item: item, quantity: line.quantity);
      } else {
        existing.quantity += line.quantity;
      }
    }
    notifyListeners();
    return missing;
  }

  /// Prestations relues dans le catalogue (prix, nom), quantités gardées. Une
  /// prestation retirée reste : le serveur la refuse, le client la retire.
  void refresh(List<ServiceItem> catalog) {
    for (final line in lines) {
      final item = catalog.where((i) => i.id == line.item.id).firstOrNull;
      if (item != null) _lines[item.id] = ServiceCartLine(item: item, quantity: line.quantity);
    }
    notifyListeners();
  }

  /// Format attendu par p_items de create_public_service_order (comme la page web).
  List<Map<String, Object?>> toRequestItems() => _lines.values
      .map(
        (line) => {
          'service_id': line.item.id,
          'name': line.item.name,
          'price': line.item.price,
          'quantity': line.quantity,
        },
      )
      .toList();
}
