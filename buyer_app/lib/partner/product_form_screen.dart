import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../services/analytics.dart';
import '../utils/format.dart';
import '../widgets/form_feedback.dart';
import '../widgets/common.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';
import 'product_options.dart';
import 'product_share_action.dart';

/// Ajout / modification d'un produit. Renvoie (pop) le message à afficher une fois enregistré.
class ProductFormScreen extends StatefulWidget {
  const ProductFormScreen({
    super.key,
    required this.repository,
    required this.business,
    required this.categories,
    this.product,
  });

  final PartnerRepository repository;
  final PartnerBusiness business;
  final List<PartnerCategory> categories;

  /// null : nouveau produit
  final PartnerProduct? product;

  @override
  State<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends State<ProductFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.product?.name);
  late final _price = TextEditingController(
    text: widget.product == null ? '' : _formatPrice(widget.product!.price),
  );
  late final _description = TextEditingController(text: widget.product?.description);
  late final _stock = TextEditingController(text: '${widget.product?.stock ?? 0}');
  late String? _categoryId =
      widget.categories.any((c) => c.id == widget.product?.categoryId) ? widget.product?.categoryId : null;
  late bool _trackStock = widget.product?.trackStock ?? false;
  late final List<PartnerCategory> _categories = [...widget.categories];

  /// Options (tailles, couleurs…) : celles enregistrées, puis celles ajoutées ici
  late final List<ProductOption> _options = [
    for (final v in widget.product?.variants ?? const <Map<String, dynamic>>[])
      ProductOption.fromVariant(v, widget.product!.price),
  ];

  /// URL actuelle (null si retirée) et nouvelle photo choisie, envoyée à l'enregistrement
  late String? _imageUrl = widget.product?.imageUrl;
  Uint8List? _newImage;
  String _newImageExt = 'jpg';

  bool _saving = false;
  String? _error;

  bool get _isNew => widget.product == null;

  /// Valeurs des champs, comparées à celles de l'ouverture (« Quitter sans enregistrer ? »)
  List<Object?> _snapshot() => [
        _name.text.trim(),
        _price.text.trim(),
        _description.text.trim(),
        _categoryId,
        _trackStock,
        _trackStock ? _stock.text.trim() : null,
        _imageUrl,
        _newImage != null,
        for (final o in _options) ...[o.id, o.name.text.trim(), o.price.text.trim()],
      ];

  late final List<Object?> _initial = _snapshot();

  bool _isDirty() => !listEquals(_snapshot(), _initial);

  @override
  void initState() {
    super.initState();
    _initial; // valeurs d'ouverture, avant toute saisie
  }

  /// Produit tel que l'écran le montre ; stock remplacé par la valeur du serveur
  /// quand l'enregistrement a été refusé parce qu'il avait changé
  late PartnerProduct? _base = widget.product;

  /// Quantité saisie, à écrire seulement si la boutique l'a changée (null : stock
  /// laissé tel quel, les ventes faites pendant la modification restent comptées)
  int? _stockToWrite() {
    if (!_trackStock) return null;
    final typed = int.parse(_stock.text.trim());
    final base = _base;
    if (base == null || !base.trackStock) return typed;
    return typed == base.stock ? null : typed;
  }

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _description.dispose();
    _stock.dispose();
    for (final o in _options) {
      o.dispose();
    }
    super.dispose();
  }

  static String _formatPrice(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString();

  static double? _parsePrice(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\s  ]'), '').replaceAll(',', '.');
    return double.tryParse(cleaned);
  }

  void _addOption() => setState(() => _options.add(ProductOption(isNew: true)));

  /// Raccourci (tailles…) : ajoute les noms qui ne sont pas déjà dans la liste
  void _addPreset(List<String> names) {
    final existing = {for (final o in _options) o.name.text.trim().toLowerCase()};
    setState(() {
      for (final name in names) {
        if (!existing.contains(name.toLowerCase())) _options.add(ProductOption(name: name));
      }
    });
  }

  void _removeOption(ProductOption option) {
    setState(() => _options.remove(option));
    // Le champ peut encore être affiché pendant cette image : libéré juste après
    WidgetsBinding.instance.addPostFrameCallback((_) => option.dispose());
  }

  /// Options à écrire : null quand rien n'a changé (modifiées entre-temps sur le web,
  /// elles ne sont pas écrasées) ou pour un nouveau produit sans option
  List<Map<String, dynamic>>? _variantsToWrite(double price) {
    final variants = variantsOf(_options, price);
    final before = widget.product;
    if (before == null) return variants.isEmpty ? null : variants;
    // Prix du produit changé : les écarts de prix des options sont recalculés
    if (before.price == price && sameVariants(before.variants, variants)) return null;
    return variants;
  }

  Future<void> _pickImage() async {
    final source = await showModalBottomSheet<Object>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Prendre une photo'),
              onTap: () => Navigator.of(context).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choisir dans la galerie'),
              onTap: () => Navigator.of(context).pop(ImageSource.gallery),
            ),
            if (_imageUrl != null || _newImage != null)
              ListTile(
                leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
                title: Text('Retirer la photo', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => Navigator.of(context).pop('remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    if (source == 'remove') {
      setState(() {
        _imageUrl = null;
        _newImage = null;
      });
      return;
    }
    try {
      // Redimensionnée : une photo de téléphone brute pèse plusieurs Mo
      final file = await ImagePicker().pickImage(
        source: source as ImageSource,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 82,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final name = file.name.toLowerCase();
      if (!mounted) return;
      setState(() {
        _newImage = bytes;
        _newImageExt = name.endsWith('.png') ? 'png' : 'jpg';
      });
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Accès refusé. Autorisez l’appareil photo ou les photos dans les réglages du téléphone.'),
        ),
      );
    }
  }

  Future<void> _save() async {
    if (!validateAndReveal(_formKey)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      var imageUrl = _imageUrl;
      if (_newImage != null) {
        imageUrl = await widget.repository.uploadImage(widget.business.id, _newImage!, _newImageExt);
        // Envoyée une fois : un nouvel essai (stock changé, réseau) ne la renvoie pas
        _imageUrl = imageUrl;
        _newImage = null;
      }
      final price = _parsePrice(_price.text)!;
      final draft = ProductDraft(
        name: _name.text.trim(),
        price: price,
        description: _description.text,
        imageUrl: imageUrl,
        categoryId: _categoryId,
        trackStock: _trackStock,
        stock: _stockToWrite(),
        variants: _variantsToWrite(price),
      );
      if (_isNew) {
        await widget.repository.create(widget.business.id, draft);
      } else {
        await widget.repository.update(widget.business.id, _base!, draft);
      }
      if (!mounted) return;
      Navigator.of(context).pop(_isNew ? '${draft.name} ajouté à la boutique' : 'Modifications enregistrées');
    } on StockChanged catch (e) {
      if (!mounted) return;
      setState(() {
        _base = _base?.withStock(e.current);
        _stock.text = '${e.current ?? 0}';
        _error = e.message;
      });
    } on PartnerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Enregistrement impossible. Vérifiez votre connexion et réessayez.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleVisible() async {
    final product = widget.product!;
    final hide = product.isActive;
    if (hide) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Masquer ce produit ?'),
          content: const Text(
            'Il n’apparaîtra plus dans la boutique ni à la caisse. Vous pourrez le remettre en ligne à tout moment.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
            TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Masquer')),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.setVisible(widget.business.id, product, !hide);
      if (!mounted) return;
      Navigator.of(context).pop(hide ? '${product.name} masqué de la boutique' : '${product.name} remis en ligne');
    } on PartnerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Modification impossible. Vérifiez votre connexion et réessayez.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _createCategory() async {
    final name = await showDialog<String>(context: context, builder: (_) => const NewCategoryDialog());
    if (name == null || !mounted) return;
    final existing = _categories.where((c) => c.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    if (existing != null) {
      setState(() => _categoryId = existing.id);
      return;
    }
    try {
      final created = await widget.repository.createCategory(widget.business.id, name, _categories.length);
      if (!mounted) return;
      setState(() {
        _categories.add(created);
        _categoryId = created.id;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Catégorie « ${created.name} » créée')));
    } on PartnerException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Création impossible. Vérifiez votre connexion et réessayez.')),
        );
      }
    }
  }

  void _stepStock(int delta) {
    final current = int.tryParse(_stock.text.trim()) ?? 0;
    final next = (current + delta).clamp(0, 999999);
    _stock.text = '$next';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final product = widget.product;
    final currencyLabel = formatCurrency(0, widget.business.currency).replaceAll(RegExp(r'^[\d,.\s  -]+'), '');

    return UnsavedChangesScope(
      isDirty: _isDirty,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isNew ? 'Nouveau produit' : 'Modifier le produit'),
          actions: [
            // Partage la version enregistrée (en ligne) du produit, pas les modifications en cours
            if (product != null && product.isActive)
              Builder(
                builder: (buttonContext) => IconButton(
                  tooltip: 'Partager (WhatsApp, Statut…)',
                  icon: const Icon(Icons.share_outlined),
                  onPressed: _saving ? null : () => shareProductOf(buttonContext, widget.business, product, source: ShareSource.partnerForm),
                ),
              ),
          ],
        ),
        body: Form(
          key: _formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PhotoField(
                  imageUrl: _imageUrl,
                  newImage: _newImage,
                  onTap: _saving ? null : _pickImage,
                ),
                const SizedBox(height: 20),
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(labelText: 'Nom du produit', hintText: 'Ex : Thiouraye 250 g'),
                  validator: (v) => (v ?? '').trim().isEmpty ? 'Donnez un nom au produit.' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _price,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(labelText: 'Prix', suffixText: currencyLabel, hintText: 'Ex : 2500'),
                  validator: (v) {
                    final price = _parsePrice(v ?? '');
                    if (price == null) return 'Saisissez un prix en chiffres, ex. 2500.';
                    if (price < 0) return 'Le prix ne peut pas être négatif.';
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        // Clé liée à la liste : une catégorie créée ici devient sélectionnable
                        key: ValueKey(_categories.length),
                        initialValue: _categoryId,
                        decoration: const InputDecoration(labelText: 'Catégorie'),
                        items: [
                          const DropdownMenuItem(value: null, child: Text('Sans catégorie')),
                          for (final c in _categories) DropdownMenuItem(value: c.id, child: Text(c.name)),
                        ],
                        onChanged: (v) => setState(() => _categoryId = v),
                      ),
                    ),
                    if (widget.business.canManageCategories) ...[
                      const SizedBox(width: 8),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: IconButton.outlined(
                          tooltip: 'Nouvelle catégorie',
                          onPressed: _saving ? null : _createCategory,
                          icon: const Icon(Icons.create_new_folder_outlined),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _description,
                  minLines: 2,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Description (optionnel)',
                    hintText: 'Taille, matière, conseils d’utilisation…',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 20),
                ListenableBuilder(
                  // Le prix du produit apparaît dans le champ prix vide des options
                  listenable: _price,
                  builder: (context, _) => ProductOptionsSection(
                    options: _options,
                    basePriceHint: _price.text.trim().isEmpty ? 'Même prix' : _price.text.trim(),
                    currencyLabel: currencyLabel,
                    enabled: !_saving,
                    onAdd: _addOption,
                    onAddPreset: _addPreset,
                    onRemove: _removeOption,
                  ),
                ),
                const SizedBox(height: 20),
                Text('Stock', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _trackStock,
                  onChanged: _saving ? null : (v) => setState(() => _trackStock = v),
                  title: const Text('Suivre la quantité en stock'),
                  subtitle: Text(
                    _options.isEmpty
                        ? 'Le produit passe « Épuisé » dans la boutique quand il n’en reste plus.'
                        : 'Une seule quantité pour toutes les options : le produit passe « Épuisé » quand il n’en reste plus.',
                  ),
                ),
                if (_trackStock) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      IconButton.outlined(
                        tooltip: 'Retirer un',
                        onPressed: () => _stepStock(-1),
                        icon: const Icon(Icons.remove_rounded),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _stock,
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          decoration: const InputDecoration(labelText: 'Quantité en stock'),
                          validator: (v) =>
                              int.tryParse((v ?? '').trim()) == null ? 'Saisissez une quantité, ex. 12.' : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      IconButton.outlined(
                        tooltip: 'Ajouter un',
                        onPressed: () => _stepStock(1),
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ],
                  ),
                ],
                if (product != null) ...[
                  const SizedBox(height: 24),
                  Center(
                    child: TextButton.icon(
                      onPressed: _saving ? null : _toggleVisible,
                      style: TextButton.styleFrom(foregroundColor: product.isActive ? scheme.error : scheme.primary),
                      icon: Icon(product.isActive ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      label: Text(product.isActive ? 'Masquer de la boutique' : 'Remettre en ligne'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // Refus au-dessus du bouton : en bas du formulaire, on ne le voyait pas
        bottomNavigationBar: SubmitBar(
          notice: _error,
          button: FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : Text(_isNew ? 'Ajouter le produit' : 'Enregistrer'),
          ),
        ),
      ),
    );
  }
}

class _PhotoField extends StatelessWidget {
  const _PhotoField({required this.imageUrl, required this.newImage, required this.onTap});

  final String? imageUrl;
  final Uint8List? newImage;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasImage = newImage != null || (imageUrl ?? '').isNotEmpty;
    return Center(
      child: SizedBox(
        width: 180,
        height: 180,
        child: Material(
          color: scheme.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: scheme.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (newImage != null)
                  Image.memory(newImage!, fit: BoxFit.cover)
                else if (hasImage)
                  ProductImage(url: imageUrl)
                else
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.add_a_photo_outlined, size: 32, color: scheme.primary),
                      const SizedBox(height: 8),
                      Text('Ajouter une photo', style: theme.textTheme.labelLarge?.copyWith(color: scheme.primary)),
                    ],
                  ),
                if (hasImage)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: scheme.inverseSurface,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Changer',
                        style: theme.textTheme.labelMedium?.copyWith(color: scheme.onInverseSurface),
                      ),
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

/// Nom d'une nouvelle catégorie (produits ou prestations) ; pop le nom saisi.
class NewCategoryDialog extends StatefulWidget {
  const NewCategoryDialog({super.key, this.hint = 'Ex : Boissons'});

  final String hint;

  @override
  State<NewCategoryDialog> createState() => NewCategoryDialogState();
}

class NewCategoryDialogState extends State<NewCategoryDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nouvelle catégorie'),
      content: TextField(
        controller: _name,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(labelText: 'Nom', hintText: widget.hint),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Annuler')),
        ListenableBuilder(
          listenable: _name,
          builder: (context, _) => TextButton(
            onPressed: _name.text.trim().isEmpty ? null : _submit,
            child: const Text('Créer'),
          ),
        ),
      ],
    );
  }
}
