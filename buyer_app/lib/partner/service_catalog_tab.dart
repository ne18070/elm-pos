import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/analytics.dart';
import '../utils/format.dart';
import '../widgets/form_feedback.dart';
import '../widgets/common.dart';
import 'daily_pick.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';
import 'product_form_screen.dart' show NewCategoryDialog;
import 'product_share_action.dart';

enum _Visibility { online, hidden }

/// Onglet « Prestations » : le catalogue (service_catalog) proposé sur la vitrine
/// /services et dans l'app — prix, durée, catégorie, en ligne ou masquée.
class PartnerServiceCatalogTab extends StatefulWidget {
  const PartnerServiceCatalogTab({super.key, required this.repository, required this.business});

  final PartnerRepository repository;
  final PartnerBusiness business;

  @override
  State<PartnerServiceCatalogTab> createState() => _PartnerServiceCatalogTabState();
}

class _PartnerServiceCatalogTabState extends State<PartnerServiceCatalogTab> {
  List<PartnerServiceItem> _items = [];
  List<PartnerCategory> _categories = [];
  bool _loading = true;
  String? _error;
  String _search = '';
  _Visibility _visibility = _Visibility.online;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool spinner = true}) async {
    if (spinner) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait([
        widget.repository.serviceItems(widget.business.id),
        widget.repository.serviceCategories(widget.business.id),
      ]);
      if (!mounted) return;
      setState(() {
        _items = results[0] as List<PartnerServiceItem>;
        _categories = results[1] as List<PartnerCategory>;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      if (spinner) {
        setState(() => _error = 'Impossible de charger vos prestations. Vérifiez votre connexion.');
      } else {
        _toast('Actualisation impossible. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openForm([PartnerServiceItem? item]) async {
    final saved = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ServiceItemFormScreen(
          repository: widget.repository,
          business: widget.business,
          categories: _categories,
          item: item,
          nextSortOrder: _items.length,
        ),
      ),
    );
    if (saved == null || !mounted) return;
    _toast(saved);
    await _load(spinner: false);
  }

  List<PartnerServiceItem> get _visible {
    final query = _search.trim().toLowerCase();
    return _items.where((i) {
      if (i.isActive != (_visibility == _Visibility.online)) return false;
      return query.isEmpty ||
          i.name.toLowerCase().contains(query) ||
          (i.categoryName ?? '').toLowerCase().contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: _loading || _error != null
          ? null
          : FloatingActionButton.extended(
              heroTag: 'add-service-item',
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Ajouter une prestation'),
            ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const ListSkeleton();
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);

    final theme = Theme.of(context);
    final items = _visible;
    final onlineCount = _items.where((i) => i.isActive).length;
    final hiddenCount = _items.length - onlineCount;
    return RefreshIndicator(
      onRefresh: () => _load(spinner: false),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // « À la une » (migration 260) : ici seulement sans produits — sinon la carte
          // est en haut de la liste des produits (une seule par établissement)
          if (!widget.business.sellsProducts &&
              _visibility == _Visibility.online &&
              _search.trim().isEmpty &&
              onlineCount > 0)
            SliverToBoxAdapter(
              child: DailyPickCard(
                key: ValueKey('daily-pick-${widget.business.id}'),
                repository: widget.repository,
                business: widget.business,
                services: _items,
                products: const [],
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                onChanged: (v) => setState(() => _search = v),
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Rechercher une prestation',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SegmentedButton<_Visibility>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: _Visibility.online, label: Text('En ligne ($onlineCount)')),
                  ButtonSegment(value: _Visibility.hidden, label: Text('Masquées ($hiddenCount)')),
                ],
                selected: {_visibility},
                onSelectionChanged: (s) => setState(() => _visibility = s.first),
              ),
            ),
          ),
          if (items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 96),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.design_services_outlined, size: 40, color: theme.colorScheme.outline),
                    const SizedBox(height: 12),
                    Text(_emptyMessage(), textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 96),
              sliver: SliverList.separated(
                itemCount: items.length,
                separatorBuilder: (_, __) => const Divider(indent: 16),
                itemBuilder: (context, index) => _ServiceItemRow(
                  item: items[index],
                  currency: widget.business.currency,
                  onTap: () => _openForm(items[index]),
                  // Prestation masquée : absente de la vitrine, rien à partager
                  onShare: items[index].isActive
                      ? (shareContext) async {
                          final item = items[index];
                          // Noté pour la rotation de « À la une » (migration 260)
                          if (await shareServiceOf(shareContext, widget.business, item, source: ShareSource.partnerList)) {
                            unawaited(widget.repository.recordOfferShare(widget.business.id, OfferKind.service, item.id));
                          }
                        }
                      : null,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _emptyMessage() {
    if (_search.trim().isNotEmpty) return 'Aucune prestation ne correspond à « ${_search.trim()} ».';
    if (_visibility == _Visibility.hidden) return 'Aucune prestation masquée.';
    return 'Aucune prestation en ligne.\nAjoutez ce que vous proposez (coupe, vidange, réparation…) '
        'pour que vos clients puissent la demander.';
  }
}

class _ServiceItemRow extends StatelessWidget {
  const _ServiceItemRow({required this.item, required this.currency, required this.onTap, this.onShare});

  final PartnerServiceItem item;
  final String currency;
  final VoidCallback onTap;

  /// Partage de la prestation (Statut WhatsApp, réseaux sociaux) — reçoit le contexte du bouton
  final void Function(BuildContext buttonContext)? onShare;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final meta = [
      if (item.durationMin != null && item.durationMin! > 0) formatDuration(item.durationMin!),
      if ((item.categoryName ?? '').isNotEmpty) item.categoryName!,
    ].join(' · ');
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    item.price > 0 ? formatCurrency(item.price, currency) : 'Prix sur devis',
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(meta, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ],
              ),
            ),
            if (onShare != null)
              Builder(
                builder: (buttonContext) => IconButton(
                  tooltip: 'Partager (WhatsApp, Statut…)',
                  icon: Icon(Icons.share_outlined, color: scheme.primary),
                  onPressed: () => onShare!(buttonContext),
                ),
              ),
            Icon(Icons.chevron_right_rounded, color: scheme.outline),
          ],
        ),
      ),
    );
  }
}

/// Ajout / modification d'une prestation. Renvoie (pop) le message à afficher.
class ServiceItemFormScreen extends StatefulWidget {
  const ServiceItemFormScreen({
    super.key,
    required this.repository,
    required this.business,
    required this.categories,
    required this.nextSortOrder,
    this.item,
  });

  final PartnerRepository repository;
  final PartnerBusiness business;
  final List<PartnerCategory> categories;
  final int nextSortOrder;

  /// null : nouvelle prestation
  final PartnerServiceItem? item;

  @override
  State<ServiceItemFormScreen> createState() => _ServiceItemFormScreenState();
}

class _ServiceItemFormScreenState extends State<ServiceItemFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.item?.name);
  late final _price = TextEditingController(
    text: widget.item == null ? '' : _formatNumber(widget.item!.price),
  );
  late final _duration = TextEditingController(
    text: (widget.item?.durationMin ?? 0) > 0 ? '${widget.item!.durationMin}' : '',
  );
  late final _description = TextEditingController(text: widget.item?.description);
  late final List<PartnerCategory> _categories = [...widget.categories];
  late String? _categoryId = _categories.any((c) => c.id == widget.item?.categoryId) ? widget.item?.categoryId : null;

  bool _saving = false;
  String? _error;

  bool get _isNew => widget.item == null;

  /// Valeurs des champs, comparées à celles de l'ouverture (« Quitter sans enregistrer ? »)
  List<Object?> _snapshot() => [
        _name.text.trim(),
        _price.text.trim(),
        _duration.text.trim(),
        _description.text.trim(),
        _categoryId,
      ];

  late final List<Object?> _initial = _snapshot();

  bool _isDirty() => !listEquals(_snapshot(), _initial);

  @override
  void initState() {
    super.initState();
    _initial; // valeurs d'ouverture, avant toute saisie
  }

  static const _durationPresets = [15, 30, 45, 60, 90, 120];

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _duration.dispose();
    _description.dispose();
    super.dispose();
  }

  static String _formatNumber(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString();

  static double? _parsePrice(String raw) => double.tryParse(raw.replaceAll(RegExp(r'[\s  ]'), '').replaceAll(',', '.'));

  Future<void> _save() async {
    if (!validateAndReveal(_formKey)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final draft = ServiceItemDraft(
      name: _name.text.trim(),
      price: _parsePrice(_price.text)!,
      description: _description.text,
      durationMin: int.tryParse(_duration.text.trim()),
      categoryId: _categoryId,
    );
    try {
      if (_isNew) {
        await widget.repository.createServiceItem(widget.business.id, draft, widget.nextSortOrder);
      } else {
        await widget.repository.updateServiceItem(widget.business.id, widget.item!, draft);
      }
      if (!mounted) return;
      Navigator.of(context).pop(_isNew ? '${draft.name} ajoutée au catalogue' : 'Modifications enregistrées');
    } on PartnerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Enregistrement impossible. Vérifiez votre connexion et réessayez.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleVisible() async {
    final item = widget.item!;
    final hide = item.isActive;
    if (hide) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Masquer cette prestation ?'),
          content: const Text(
            'Elle ne sera plus proposée sur votre vitrine ni au comptoir. '
            'Les travaux déjà enregistrés ne changent pas. Vous pourrez la remettre en ligne à tout moment.',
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
      await widget.repository.setServiceItemVisible(widget.business.id, item, !hide);
      if (!mounted) return;
      Navigator.of(context).pop(hide ? '${item.name} masquée' : '${item.name} remise en ligne');
    } on PartnerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Modification impossible. Vérifiez votre connexion et réessayez.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _createCategory() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const NewCategoryDialog(hint: 'Ex : Coiffure'),
    );
    if (name == null || !mounted) return;
    final existing = _categories.where((c) => c.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    if (existing != null) {
      setState(() => _categoryId = existing.id);
      return;
    }
    try {
      final created = await widget.repository.createServiceCategory(widget.business.id, name, _categories.length);
      if (!mounted) return;
      setState(() {
        _categories.add(created);
        _categoryId = created.id;
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Création impossible. Vérifiez votre connexion et réessayez.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = widget.item;
    final currencyLabel = formatCurrency(0, widget.business.currency).replaceAll(RegExp(r'^[\d,.\s  -]+'), '');
    return UnsavedChangesScope(
      isDirty: _isDirty,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isNew ? 'Nouvelle prestation' : 'Modifier la prestation'),
          actions: [
            // Partage la version enregistrée (en ligne), pas les modifications en cours
            if (item != null && item.isActive)
              Builder(
                builder: (buttonContext) => IconButton(
                  tooltip: 'Partager (WhatsApp, Statut…)',
                  icon: const Icon(Icons.share_outlined),
                  onPressed: _saving ? null : () => shareServiceOf(buttonContext, widget.business, item, source: ShareSource.partnerForm),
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
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(labelText: 'Nom de la prestation', hintText: 'Ex : Vidange complète'),
                  validator: (v) => (v ?? '').trim().isEmpty ? 'Donnez un nom à la prestation.' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _price,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: 'Prix',
                    suffixText: currencyLabel,
                    hintText: 'Ex : 15000',
                    helperText: '0 = prix sur devis',
                  ),
                  validator: (v) {
                    final price = _parsePrice(v ?? '');
                    if (price == null) return 'Saisissez un prix en chiffres, ex. 15000 (0 = sur devis).';
                    if (price < 0) return 'Le prix ne peut pas être négatif.';
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _duration,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Durée (optionnel)', suffixText: 'min'),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in _durationPresets)
                      ListenableBuilder(
                        listenable: _duration,
                        builder: (context, _) => ChoiceChip(
                          label: Text(formatDuration(m)),
                          selected: _duration.text.trim() == '$m',
                          onSelected: (_) => _duration.text = '$m',
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String?>(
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
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _description,
                  minLines: 2,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Description (optionnel)',
                    hintText: 'Ce qui est inclus, conditions…',
                    alignLabelWithHint: true,
                  ),
                ),
                if (item != null) ...[
                  const SizedBox(height: 24),
                  Center(
                    child: TextButton.icon(
                      onPressed: _saving ? null : _toggleVisible,
                      style: TextButton.styleFrom(foregroundColor: item.isActive ? scheme.error : scheme.primary),
                      icon: Icon(item.isActive ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      label: Text(item.isActive ? 'Masquer de la vitrine' : 'Remettre en ligne'),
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
                : Text(_isNew ? 'Ajouter la prestation' : 'Enregistrer'),
          ),
        ),
      ),
    );
  }
}
