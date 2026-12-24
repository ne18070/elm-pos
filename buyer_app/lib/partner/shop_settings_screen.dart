import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config.dart';
import '../widgets/form_feedback.dart';
import '../widgets/common.dart';
import '../widgets/phone_field.dart';
import 'invite_clients_screen.dart';
import 'opening_hours_screen.dart';
import 'partner_drawer.dart';
import 'delivery_zones_field.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';
import '../models/review.dart';
import '../utils/format.dart';
import '../widgets/review_widgets.dart';
import 'partner_reviews_screen.dart';
import '../models/delivery_point.dart';
import '../models/delivery_pricing.dart';
import '../screens/location_picker_screen.dart';
import '../services/location_service.dart';
import '../widgets/delivery_map.dart';

/// Onglet « Ma boutique » : ce que les clients voient (logo, nom, contact, adresse),
/// présence dans l'annuaire de l'app, liens et QR à partager. Le compte
/// (notifications, déconnexion, suppression) est dans le menu latéral.
class ShopSettingsTab extends StatefulWidget {
  const ShopSettingsTab({
    super.key,
    required this.repository,
    required this.business,
    required this.onBusinessChanged,
    this.setupSteps = const [],
    this.onOpenSetupTarget,
    this.onShowAllTabs,
    this.onSetupChanged,
  });

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Nom ou logo modifié : l'en-tête et le sélecteur de boutique suivent
  final ValueChanged<PartnerBusiness> onBusinessChanged;

  /// Mise en route en cours (boutique neuve) : étapes à afficher en haut de
  /// l'onglet. Vide une fois la boutique prête — la carte disparaît.
  final List<PartnerSetupStep> setupSteps;

  /// Étape à faire dans un autre onglet (produit, prestation)
  final ValueChanged<SetupTarget>? onOpenSetupTarget;
  final VoidCallback? onShowAllTabs;

  /// Profil, logo ou annuaire modifié ici : les étapes sont à relire
  final VoidCallback? onSetupChanged;

  @override
  State<ShopSettingsTab> createState() => _ShopSettingsTabState();
}

class _ShopSettingsTabState extends State<ShopSettingsTab> {
  ShopProfile? _profile;
  bool _loading = true;
  String? _error;
  bool _savingListed = false;
  bool _savingLogo = false;

  /// Note et avis sans réponse (migrations 192-193) ; null tant que non chargés
  ReviewSummary? _reviewSummary;
  int _unanswered = 0;

  PartnerBusiness get _business => widget.business;

  String get _shopUrl => '${AppConfig.siteUrl}/boutique/${_business.publicRef}';
  String get _servicesUrl => '${AppConfig.siteUrl}/services/${_business.publicRef}';

  /// Lien principal : la vitrine produits, ou le catalogue de prestations pour un
  /// établissement de services seul
  String get _mainUrl => _business.sellsProducts ? _shopUrl : _servicesUrl;

  @override
  void initState() {
    super.initState();
    _load();
    _loadReviews();
  }

  /// Secondaire : en cas d'échec (migration absente, réseau), la ligne reste neutre
  Future<void> _loadReviews() async {
    try {
      final summary = await widget.repository.reviewSummary(_business.id);
      final unanswered = await widget.repository.unansweredReviewCount(_business.id);
      if (!mounted) return;
      setState(() {
        _reviewSummary = summary;
        _unanswered = unanswered;
      });
    } catch (_) {}
  }

  Future<void> _openReviews() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PartnerReviewsScreen(repository: widget.repository, business: _business),
      ),
    );
    await _loadReviews();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await widget.repository.shopProfile(_business.id);
      if (mounted) setState(() => _profile = profile);
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossible de charger votre boutique. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setListed(bool value) async {
    final before = _profile!;
    setState(() {
      _savingListed = true;
      _profile = before.copyWith(directoryListed: value);
    });
    try {
      await widget.repository.setDirectoryListed(_business.id, value);
      if (!mounted) return;
      showPartnerToast(
        context,
        value ? 'Votre boutique apparaît dans l’annuaire de l’app' : 'Votre boutique est retirée de l’annuaire',
      );
      widget.onSetupChanged?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _profile = before);
      showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _savingListed = false);
    }
  }

  Future<void> _editProfile() async {
    final saved = await Navigator.of(context).push<ShopProfile>(
      MaterialPageRoute(
        builder: (_) => _ShopProfileForm(repository: widget.repository, business: _business, profile: _profile!),
      ),
    );
    if (saved == null || !mounted) return;
    setState(() => _profile = saved);
    widget.onBusinessChanged(_business.copyWith(name: saved.name));
    showPartnerToast(context, 'Boutique mise à jour');
    widget.onSetupChanged?.call();
  }

  Future<void> _editHours() async {
    final result = await Navigator.of(context).push<OpeningHoursResult>(
      MaterialPageRoute(
        builder: (_) => OpeningHoursScreen(
          repository: widget.repository,
          business: _business,
          initial: _profile!.openingHours,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _profile = _profile!.copyWith(openingHours: (value: result.hours)));
    showPartnerToast(context, result.hours == null ? 'Horaires retirés' : 'Horaires enregistrés');
    widget.onSetupChanged?.call();
  }

  Future<void> _changeLogo() async {
    final hasLogo = (_profile?.logoUrl ?? '').isNotEmpty;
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
            if (hasLogo)
              ListTile(
                leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
                title: Text('Retirer le logo', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => Navigator.of(context).pop('remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    Uint8List? bytes;
    var ext = 'jpg';
    if (source is ImageSource) {
      try {
        // Bucket limité à 2 Mo : un logo n'a pas besoin de plus de 800 px
        final file = await ImagePicker().pickImage(source: source, maxWidth: 800, maxHeight: 800, imageQuality: 85);
        if (file == null) return;
        bytes = await file.readAsBytes();
        if (file.name.toLowerCase().endsWith('.png')) ext = 'png';
      } on PlatformException {
        if (mounted) {
          showPartnerToast(
            context,
            'Accès refusé. Autorisez l’appareil photo ou les photos dans les réglages du téléphone.',
          );
        }
        return;
      }
    }
    if (!mounted) return;
    setState(() => _savingLogo = true);
    try {
      final url = await widget.repository.setShopLogo(_business.id, bytes, extension: ext);
      if (!mounted) return;
      setState(() => _profile = _profile!.copyWith(logoUrl: url, clearLogo: url == null));
      widget.onBusinessChanged(_business.copyWith(logoUrl: url, clearLogo: url == null));
      showPartnerToast(context, url == null ? 'Logo retiré' : 'Logo mis à jour');
      widget.onSetupChanged?.call();
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _savingLogo = false);
    }
  }

  /// Étape touchée : celles de cet onglet ouvrent directement la bonne action
  void _openSetupStep(PartnerSetupStep step) {
    if (step.target != SetupTarget.shop) {
      widget.onOpenSetupTarget?.call(step.target);
      return;
    }
    switch (step.id) {
      case 'logo':
        if (!_savingLogo) _changeLogo();
      case 'directory':
        if (!_savingListed) _setListed(true);
      case 'hours':
        if (_profile != null) _editHours();
      default:
        if (_profile != null) _editProfile();
    }
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) showPartnerToast(context, 'Lien copié');
  }

  void _shareWhatsApp(String url) {
    final text = _business.sellsProducts
        ? 'Découvrez ${_business.name} et commandez en ligne : $url'
        : 'Découvrez les prestations de ${_business.name} et faites votre demande en ligne : $url';
    openExternal(context, Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null || _profile == null) {
      return ErrorView(message: _error ?? 'Boutique introuvable.', onRetry: _load);
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = _profile!;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          // ── Mise en route (boutique neuve) ──
          if (widget.setupSteps.any((s) => !s.done))
            PartnerSetupCard(
              steps: widget.setupSteps,
              onOpen: _openSetupStep,
              onShowAllTabs: widget.onShowAllTabs,
              margin: const EdgeInsets.only(bottom: 20),
            ),

          // ── Ce que voient les clients ──
          const _SectionTitle('Ce que voient vos clients'),
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: scheme.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: _savingLogo ? null : _changeLogo,
                        child: Stack(
                          children: [
                            BoutiqueLogo(url: profile.logoUrl, size: 72),
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: CircleAvatar(
                                radius: 13,
                                backgroundColor: scheme.primary,
                                child: _savingLogo
                                    ? SizedBox.square(
                                        dimension: 12,
                                        child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary),
                                      )
                                    : Icon(Icons.edit_rounded, size: 14, color: scheme.onPrimary),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(profile.name,
                                style: theme.textTheme.titleLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
                            const SizedBox(height: 4),
                            _InfoLine(icon: Icons.call_outlined, text: profile.phone, missing: 'Pas de téléphone'),
                            if (profile.phone2 != null)
                              _InfoLine(icon: Icons.call_outlined, text: profile.phone2, missing: ''),
                            _InfoLine(icon: Icons.place_outlined, text: profile.address, missing: 'Pas d’adresse'),
                            if (profile.locationSupported)
                              _InfoLine(
                                icon: Icons.map_outlined,
                                text: profile.location == null ? null : 'Placée sur la carte',
                                missing: 'Pas sur la carte : absente de « Près de moi »',
                              ),
                            if (profile.deliveryFeeSupported && _business.sellsProducts)
                              _InfoLine(
                                icon: Icons.local_shipping_outlined,
                                text: profile.deliveryPricing.label(_business.currency),
                                missing: 'Pas de livraison : indiquez vos frais pour la proposer',
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (profile.descriptionSupported) ...[
                    const SizedBox(height: 12),
                    _DescriptionPreview(text: profile.description),
                  ],
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _editProfile,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: Text(
                      profile.descriptionSupported
                          ? 'Modifier les infos et la description'
                          : 'Modifier nom, téléphone, adresse',
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (profile.openingHoursSupported)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.schedule_rounded),
              title: const Text('Horaires d’ouverture'),
              subtitle: Text(
                profile.openingHours?.summary ??
                    (_business.isRestaurant
                        ? 'Pas indiqués : vos clients peuvent commander même quand vous êtes fermé'
                        : 'Pas indiqués : vos clients ne savent pas si vous êtes ouvert'),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _editHours,
            ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: profile.directoryListed,
            onChanged: _savingListed ? null : _setListed,
            title: const Text('Visible dans l’app ELM Boutique'),
            subtitle: const Text(
              'Les utilisateurs de l’app trouvent votre établissement sur l’accueil et en cherchant. '
              'Désactivé, il reste accessible par son lien.',
            ),
          ),

          // ── Avis clients ──
          const SizedBox(height: 20),
          const _SectionTitle('Avis clients'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.star_rounded, color: starColor(context)),
            title: Text(
              _reviewSummary == null || _reviewSummary!.isEmpty
                  ? 'Avis clients'
                  : '${formatRating(_reviewSummary!.average!)} · ${_reviewSummary!.count} avis',
            ),
            subtitle: Text(
              _unanswered > 0
                  ? '$_unanswered sans réponse — répondez pour rassurer vos futurs clients'
                  : 'Lire les avis et y répondre publiquement',
            ),
            trailing: _unanswered > 0
                ? Badge(label: Text('$_unanswered'), child: const Icon(Icons.chevron_right_rounded))
                : const Icon(Icons.chevron_right_rounded),
            onTap: _openReviews,
          ),

          // ── Partager ──
          const SizedBox(height: 20),
          const _SectionTitle('Partager votre boutique'),
          Center(
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                // QR toujours noir sur blanc : lisible par tous les lecteurs, même en thème sombre
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: QrImageView(data: _mainUrl, size: 180, backgroundColor: Colors.white),
            ),
          ),
          const SizedBox(height: 12),
          SelectableText(_mainUrl, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => _shareWhatsApp(_mainUrl),
            icon: const Icon(Icons.chat_outlined),
            label: const Text('Partager sur WhatsApp'),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _copy(_mainUrl),
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Copier le lien'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => openExternal(context, Uri.parse(_mainUrl)),
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: const Text('Voir en ligne'),
                ),
              ),
            ],
          ),
          if (PartnerMenuAccess(_business.role).canInviteClients) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => InviteClientsScreen(repository: widget.repository, business: _business),
                ),
              ),
              icon: const Icon(Icons.person_add_alt_outlined),
              label: const Text('Inviter mes contacts'),
            ),
          ],
          // Établissement mixte : le catalogue de prestations a son propre lien
          if (_business.sellsProducts && _business.hasServices) ...[
            const SizedBox(height: 6),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.design_services_outlined),
              title: const Text('Lien de vos prestations'),
              subtitle: Text(_servicesUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                tooltip: 'Copier',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () => _copy(_servicesUrl),
              ),
              onTap: () => _shareWhatsApp(_servicesUrl),
            ),
          ],
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(text, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    );
  }
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.icon, required this.text, required this.missing});

  final IconData icon;
  final String? text;
  final String missing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = (text ?? '').trim().isEmpty;
    final color = empty ? theme.colorScheme.outline : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              empty ? missing : text!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Nom, téléphone, adresse. Pop le profil enregistré.
class _ShopProfileForm extends StatefulWidget {
  const _ShopProfileForm({required this.repository, required this.business, required this.profile});

  final PartnerRepository repository;
  final PartnerBusiness business;
  final ShopProfile profile;

  @override
  State<_ShopProfileForm> createState() => _ShopProfileFormState();
}

class _ShopProfileFormState extends State<_ShopProfileForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.profile.name);
  late final _phone = TextEditingController(text: widget.profile.phone);
  late final _phone2 = TextEditingController(text: widget.profile.phone2);
  late final _deliveryFee = TextEditingController(text: amountInput(widget.profile.deliveryFee));
  late final _freeFrom = TextEditingController(text: amountInput(widget.profile.deliveryFreeFrom));
  late final _zones = DeliveryZonesController(widget.profile.deliveryZones);
  late final _address = TextEditingController(text: widget.profile.address);
  late final _description = TextEditingController(text: widget.profile.description);
  late DeliveryPoint? _location = widget.profile.location;
  bool _saving = false;
  String? _error;

  /// Valeurs des champs, comparées à celles de l'ouverture (« Quitter sans enregistrer ? »)
  List<Object?> _snapshot() => [
        _name.text.trim(),
        _phone.text.trim(),
        _phone2.text.trim(),
        _deliveryFee.text.trim(),
        _freeFrom.text.trim(),
        _zones.enabled,
        for (final row in _zones.rows) ...[row.km.text.trim(), row.fee.text.trim()],
        _address.text.trim(),
        _description.text.trim(),
        _location?.latitude,
        _location?.longitude,
      ];

  late final List<Object?> _initial = _snapshot();

  bool _isDirty() => !listEquals(_snapshot(), _initial);

  @override
  void initState() {
    super.initState();
    _initial; // valeurs d'ouverture, avant toute saisie
  }

  Future<void> _pickLocation() async {
    final point = await Navigator.of(context).push<DeliveryPoint>(
      MaterialPageRoute(
        builder: (_) => LocationPickerScreen(
          initial: _location,
          title: 'Position de la boutique',
          confirmLabel: 'Ma boutique est ici',
          target: 'votre boutique',
        ),
      ),
    );
    if (point == null || !mounted) return;
    setState(() => _location = point);
    if (_address.text.trim().isNotEmpty) return;
    final address = await LocationService.addressOf(point.latitude, point.longitude);
    // Adresse tapée entre-temps : jamais écrasée
    if (!mounted || address == null || _address.text.trim().isNotEmpty) return;
    _address.text = address;
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _phone2.dispose();
    _deliveryFee.dispose();
    _freeFrom.dispose();
    _zones.dispose();
    _address.dispose();
    _description.dispose();
    super.dispose();
  }

  /// Frais de livraison : seulement pour une boutique qui vend des produits
  bool get _withDeliveryFee => widget.profile.deliveryFeeSupported && widget.business.sellsProducts;

  bool get _withDeliveryZones => _withDeliveryFee && widget.profile.deliveryZonesSupported;

  /// Distances affichées et prises en compte ; boutique retirée de la carte : montant
  /// unique, mais les distances réglées sont gardées
  bool get _byDistance => _withDeliveryZones && _zones.enabled && _location != null;

  List<DeliveryZone> get _zonesToSave =>
      _withDeliveryZones && _location != null ? _zones.zones : widget.profile.deliveryZones;

  String? _validateAmount(String? value, {bool positive = false}) {
    if ((value ?? '').trim().isEmpty) return null;
    final amount = parseAmount(value!);
    if (amount == null || amount < 0) return 'Saisissez un montant en chiffres, ex. 1500.';
    if (positive && amount == 0) return 'Indiquez un montant, ou laissez vide.';
    return null;
  }

  /// Distances ou « gratuite dès » sans frais : la livraison ne serait pas proposée (244)
  String? _requireFeeForDelivery(String? value) {
    if ((value ?? '').trim().isNotEmpty) return null;
    if (_zones.zones.isNotEmpty || _freeFrom.text.trim().isNotEmpty) {
      return 'Indiquez vos frais (0 = gratuite) : sans eux, la livraison n’est pas proposée.';
    }
    return null;
  }

  Future<void> _save() async {
    if (!validateAndReveal(_formKey)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.updateShopProfile(
        widget.business.id,
        name: _name.text,
        phone: _phone.text,
        phone2: _phone2.text,
        withPhone2: widget.profile.phone2Supported,
        address: _address.text,
        description: _description.text,
        withDescription: widget.profile.descriptionSupported,
        deliveryFee: parseAmount(_deliveryFee.text),
        deliveryFreeFrom: parseAmount(_freeFrom.text),
        withDeliveryFee: _withDeliveryFee,
        location: _location,
        withLocation: widget.profile.locationSupported,
        deliveryZones: _zonesToSave,
        withDeliveryZones: _withDeliveryZones,
      );
      if (!mounted) return;
      String? clean(String v) => v.trim().isEmpty ? null : v.trim();
      final p = widget.profile;
      Navigator.of(context).pop(
        ShopProfile(
          name: _name.text.trim(),
          phone: phoneOrNull(_phone.text),
          phone2: phoneOrNull(_phone2.text),
          phone2Supported: p.phone2Supported,
          deliveryFee: _withDeliveryFee ? parseAmount(_deliveryFee.text) : p.deliveryFee,
          deliveryFreeFrom: _withDeliveryFee ? parseAmount(_freeFrom.text) : p.deliveryFreeFrom,
          deliveryFeeSupported: p.deliveryFeeSupported,
          location: _location,
          locationSupported: p.locationSupported,
          deliveryZones: _zonesToSave,
          deliveryZonesSupported: p.deliveryZonesSupported,
          openingHours: p.openingHours,
          openingHoursSupported: p.openingHoursSupported,
          address: clean(_address.text),
          logoUrl: p.logoUrl,
          description: p.descriptionSupported ? clean(_description.text) : p.description,
          directoryListed: p.directoryListed,
          descriptionSupported: p.descriptionSupported,
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return UnsavedChangesScope(
      isDirty: _isDirty,
      child: Scaffold(
        appBar: AppBar(title: const Text('Ma boutique')),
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
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(labelText: 'Nom affiché'),
                  validator: (v) => (v ?? '').trim().length < 2 ? 'Saisissez le nom de votre boutique.' : null,
                ),
                const SizedBox(height: 14),
                PhoneField(
                  controller: _phone,
                  autofill: false,
                  decoration: const InputDecoration(
                    labelText: 'Téléphone (optionnel)',
                    hintText: 'Ex : 77 123 45 67',
                    helperText: 'Bouton « Appeler » sur votre vitrine',
                  ),
                  validator: (v) {
                    final digits = (v ?? '').replaceAll(RegExp(r'[^0-9]'), '');
                    return digits.isNotEmpty && digits.length < 7 ? 'Numéro incomplet.' : null;
                  },
                ),
                if (widget.profile.phone2Supported) ...[
                  const SizedBox(height: 14),
                  PhoneField(
                    controller: _phone2,
                    autofill: false,
                    decoration: const InputDecoration(
                      labelText: 'Second numéro (optionnel)',
                      hintText: 'Ex : 33 812 34 56',
                      helperText: 'Proposé aux clients avec le premier',
                    ),
                    validator: (v) => validateSecondPhone(v, _phone.text),
                  ),
                ],
                const SizedBox(height: 14),
                TextFormField(
                  controller: _address,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Adresse / quartier (optionnel)',
                    hintText: 'Ex : Sacré-Cœur 3, Dakar',
                    helperText: 'Vos clients vous trouvent aussi en cherchant le quartier',
                  ),
                ),
                if (widget.profile.locationSupported) ...[
                  const SizedBox(height: 14),
                  if (_location == null)
                    OutlinedButton.icon(
                      onPressed: _pickLocation,
                      icon: const Icon(Icons.add_location_alt_outlined),
                      label: const Text('Placer ma boutique sur la carte'),
                    )
                  else ...[
                    DeliveryMapPreview(point: _location!, onTap: _pickLocation),
                    Row(
                      children: [
                        TextButton(onPressed: _pickLocation, child: const Text('Modifier le point')),
                        TextButton(
                          onPressed: () => setState(() => _location = null),
                          style: TextButton.styleFrom(foregroundColor: scheme.error),
                          child: const Text('Retirer'),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    'Visible par tous vos clients : ils vous trouvent dans « Près de moi » et peuvent venir avec '
                    'l’itinéraire. Vous travaillez chez vous ? Ne l’indiquez que si cela vous convient.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
                if (_withDeliveryFee) ...[
                  if (_withDeliveryZones) ...[
                    const SizedBox(height: 14),
                    DeliveryZonesField(
                      controller: _zones,
                      currency: widget.business.currency,
                      hasLocation: _location != null,
                    ),
                  ],
                  const SizedBox(height: 14),
                  ListenableBuilder(
                    listenable: _zones,
                    builder: (context, _) => TextFormField(
                      controller: _deliveryFee,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: _byDistance ? 'Plus loin, ou sans position' : 'Frais de livraison',
                        hintText: 'Ex : 1500',
                        suffixText: currencyLabel(widget.business.currency),
                        helperText: _byDistance
                            ? 'Appliqué au-delà de vos distances et aux clients qui ne donnent pas leur position. '
                                'Obligatoire pour proposer la livraison.'
                            : 'Ajoutés au total des commandes à livrer : le client voit le total exact. '
                                '0 = livraison gratuite. Vide = pas de livraison, retrait en boutique seulement.',
                        helperMaxLines: 4,
                        errorMaxLines: 4,
                      ),
                      validator: (v) =>
                          _validateAmount(v) ??
                          _requireFeeForDelivery(v) ??
                          (_byDistance ? _zones.validateFallback(parseAmount(v ?? ''), widget.business.currency) : null),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _freeFrom,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'Livraison gratuite à partir de (optionnel)',
                      hintText: 'Ex : 20000',
                      suffixText: currencyLabel(widget.business.currency),
                      helperText: _withDeliveryZones
                          ? 'Montant d’articles. Seulement dans vos distances, si vous en avez réglé.'
                          : null,
                      helperMaxLines: 2,
                    ),
                    validator: (v) => _validateAmount(v, positive: true),
                  ),
                ],
                if (widget.profile.descriptionSupported) ...[
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _description,
                    minLines: 3,
                    maxLines: 8,
                    maxLength: ShopProfile.descriptionMaxLength,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Description (optionnel)',
                      hintText: 'Ex : Pièces auto neuves et d\u2019occasion, livraison à Dakar. '
                          'Conseils et pose sur place.',
                      helperText: 'Affichée en haut de votre vitrine dans l\u2019app',
                      alignLabelWithHint: true,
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
                : const Text('Enregistrer'),
          ),
        ),
      ),
    );
  }
}

/// Aperçu de la description dans la carte « Ce que voient vos clients ».
class _DescriptionPreview extends StatelessWidget {
  const _DescriptionPreview({required this.text});

  final String? text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = (text ?? '').trim();
    if (value.isEmpty) {
      return Text(
        'Pas encore de description. Présentez votre boutique en quelques mots : '
        'ce que vous proposez, ce qui vous distingue.',
        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline, fontStyle: FontStyle.italic),
      );
    }
    return Text(value, maxLines: 4, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium);
  }
}
