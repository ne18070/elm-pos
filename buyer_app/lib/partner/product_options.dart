import 'package:flutter/material.dart';

import '../data/local_store.dart';

/// Options d'un produit (tailles, couleurs…) = `products.variants`, même format que le
/// web (`ProductVariant`, ProductModal.tsx) : `id`, `name`, `price_modifier` (ajouté au
/// prix du produit), `stock_consumption` (1 par défaut). Le stock est celui du produit,
/// commun à toutes ses options. Les autres champs posés par le web (sku, stock…) sont
/// gardés tels quels.
class ProductOption {
  ProductOption({String? id, String name = '', String price = '', this.extras = const {}, this.isNew = false})
      : id = id ?? LocalStore.newRequestId(),
        name = TextEditingController(text: name),
        price = TextEditingController(text: price);

  /// Option enregistrée : son prix est affiché seulement s'il diffère de celui du produit
  factory ProductOption.fromVariant(Map<String, dynamic> variant, double basePrice) {
    final modifier = _toDouble(variant['price_modifier']);
    return ProductOption(
      id: variant['id'] == null ? null : '${variant['id']}',
      name: '${variant['name'] ?? ''}',
      price: modifier == 0 ? '' : formatOptionPrice(basePrice + modifier),
      extras: {
        for (final e in variant.entries)
          if (!const {'id', 'name', 'price_modifier'}.contains(e.key)) e.key: e.value,
      },
    );
  }

  final String id;
  final TextEditingController name;

  /// Prix de vente de l'option ; vide = le prix du produit
  final TextEditingController price;
  final Map<String, dynamic> extras;

  /// Ajoutée à l'instant : son nom prend le focus
  final bool isNew;

  void dispose() {
    name.dispose();
    price.dispose();
  }
}

/// Raccourcis proposés tant que le produit n'a pas d'option
const optionPresets = <String, List<String>>{
  'S · M · L · XL · XXL': ['S', 'M', 'L', 'XL', 'XXL'],
  'M · L · XL · XXL': ['M', 'L', 'XL', 'XXL'],
  'Pointures 38 → 45': ['38', '39', '40', '41', '42', '43', '44', '45'],
};

/// Prix saisi (espaces, virgule acceptés) ; null si ce n'est pas un nombre
double? parseOptionPrice(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[\s  ]'), '').replaceAll(',', '.');
  return double.tryParse(cleaned);
}

String formatOptionPrice(double value) =>
    value == value.roundToDouble() ? value.toInt().toString() : value.toString();

/// `products.variants` à enregistrer pour ces options et ce prix de produit
List<Map<String, dynamic>> variantsOf(List<ProductOption> options, double basePrice) => [
      for (final o in options)
        {
          ...o.extras,
          'id': o.id,
          'name': o.name.text.trim(),
          'price_modifier': _clean(_finalPrice(o, basePrice) - basePrice),
          if (!o.extras.containsKey('stock_consumption')) 'stock_consumption': 1,
        },
    ];

/// Mêmes options (id, nom, prix) que celles enregistrées : rien à écrire
bool sameVariants(List<Map<String, dynamic>> before, List<Map<String, dynamic>> after) {
  if (before.length != after.length) return false;
  for (var i = 0; i < before.length; i++) {
    final a = before[i], b = after[i];
    if ('${a['id']}' != '${b['id']}' ||
        '${a['name']}'.trim() != '${b['name']}' ||
        _toDouble(a['price_modifier']) != _toDouble(b['price_modifier'])) {
      return false;
    }
  }
  return true;
}

/// Refus du nom de l'option [index], ou null (même règle que le web : nom requis, pas de doublon)
String? optionNameError(List<ProductOption> options, int index) {
  final name = options[index].name.text.trim().toLowerCase();
  if (name.isEmpty) return 'Nommez l’option, ex. XL.';
  for (var i = 0; i < index; i++) {
    if (options[i].name.text.trim().toLowerCase() == name) return 'Option déjà dans la liste.';
  }
  return null;
}

/// Refus du prix d'une option, ou null (vide = prix du produit)
String? optionPriceError(String raw) {
  if (raw.trim().isEmpty) return null;
  final price = parseOptionPrice(raw);
  if (price == null) return 'En chiffres, ex. 3000.';
  if (price < 0) return 'Prix négatif.';
  return null;
}

double _finalPrice(ProductOption o, double basePrice) =>
    o.price.text.trim().isEmpty ? basePrice : (parseOptionPrice(o.price.text) ?? basePrice);

/// Entier quand il n'y a pas de décimales (0 et non 0.0, comme le web)
num _clean(double value) {
  final rounded = (value * 100).roundToDouble() / 100;
  return rounded == rounded.roundToDouble() ? rounded.toInt() : rounded;
}

double _toDouble(Object? value) => value is num ? value.toDouble() : double.tryParse('${value ?? ''}') ?? 0;

/// Section « Options » du formulaire produit
class ProductOptionsSection extends StatelessWidget {
  const ProductOptionsSection({
    super.key,
    required this.options,
    required this.basePriceHint,
    required this.currencyLabel,
    required this.enabled,
    required this.onAdd,
    required this.onAddPreset,
    required this.onRemove,
  });

  final List<ProductOption> options;

  /// Prix du produit tel que saisi, montré dans le champ prix vide d'une option
  final String basePriceHint;
  final String currencyLabel;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<List<String>> onAddPreset;
  final ValueChanged<ProductOption> onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Options', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          options.isEmpty
              ? 'Tailles, couleurs, parfums… Le client choisit son option dans la boutique.'
              : 'Laissez le prix vide quand l’option coûte le prix du produit.',
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < options.length; i++)
          Padding(
            key: ValueKey(options[i].id),
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: TextFormField(
                    controller: options[i].name,
                    autofocus: options[i].isNew,
                    enabled: enabled,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(labelText: 'Option ${i + 1}', hintText: 'Ex : XL, Rouge'),
                    validator: (_) => optionNameError(options, i),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextFormField(
                    controller: options[i].price,
                    enabled: enabled,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'Prix',
                      hintText: basePriceHint,
                      suffixText: currencyLabel,
                    ),
                    validator: (v) => optionPriceError(v ?? ''),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: IconButton(
                    tooltip: 'Retirer cette option',
                    onPressed: enabled ? () => onRemove(options[i]) : null,
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ),
              ],
            ),
          ),
        if (options.isEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in optionPresets.entries)
                ActionChip(
                  avatar: const Icon(Icons.straighten_rounded, size: 18),
                  label: Text(preset.key),
                  onPressed: enabled ? () => onAddPreset(preset.value) : null,
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: enabled ? onAdd : null,
            icon: const Icon(Icons.add_rounded),
            label: const Text('Ajouter une option'),
          ),
        ),
      ],
    );
  }
}
