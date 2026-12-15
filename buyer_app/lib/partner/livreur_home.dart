import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException, PostgrestException;
import 'package:url_launcher/url_launcher.dart';

import '../data/local_store.dart';
import '../services/location_service.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import 'delivery_code_sheet.dart';
import 'delivery_failure.dart';
import 'handover_location.dart';
import '../widgets/contact_sheet.dart';
import 'livreur_cash.dart';
import 'livreur_search.dart';
import 'partner_alert_cleanup.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// Espace d'un compte au rôle « Livreur » (migration 204) : uniquement les
/// commandes que la boutique lui a attribuées.
/// « Démarrer la livraison » (le livreur part : En cours de livraison) → (paiement à la livraison)
/// Encaisser → Livrée. « À prendre » (migration 206) : ✋ sur les commandes non attribuées.
class LivreurHome extends StatefulWidget {
  const LivreurHome({
    super.key,
    required this.repository,
    required this.businesses,
    required this.email,
    required this.onSignOut,
    required this.onSessionExpired,
    required this.onNotifications,
    this.initialBusinessId,
    this.onExit,
    this.exitLabel,
  });

  /// Boutique d'une alerte « Nouvelle livraison » touchée
  final String? initialBusinessId;

  final PartnerRepository repository;
  final List<PartnerBusiness> businesses;
  final String? email;
  final Future<void> Function() onSignOut;

  /// Session expirée : déconnexion sans confirmation
  final Future<void> Function() onSessionExpired;
  final Future<void> Function() onNotifications;

  /// Compte qui gère aussi une boutique : retour à son espace ([exitLabel] = son
  /// nom). null : compte seulement livreur, rien derrière.
  final VoidCallback? onExit;
  final String? exitLabel;

  @override
  State<LivreurHome> createState() => _LivreurHomeState();
}

class _LivreurHomeState extends State<LivreurHome> {
  late PartnerBusiness _business = widget.businesses.firstWhere(
    (b) => b.id == widget.initialBusinessId,
    orElse: () => widget.businesses.first,
  );
  List<PartnerOrder> _orders = [];
  /// ✋ Commandes à prendre (migration 206)
  List<ClaimableOrder> _claimable = [];

  /// Espèces encaissées à remettre à la boutique ; null : migration 219 absente
  LivreurCash? _cash;
  bool _loading = true;
  String? _error;
  String? _busyId;

  /// Position enregistrée à « Livrée » (migration 215) : choix du livreur, null =
  /// pas encore demandé. [_askLocation] : carte affichée (pas encore choisi, ou
  /// autorisation expirée, « seulement cette fois »).
  bool? _recordLocation;
  bool _askLocation = false;
  bool _locationBusy = false;

  /// Retour dans l'app : livraisons relues (attribuées ou retirées entre-temps)
  AppLifecycleListener? _lifecycle;

  /// Alerte reçue app ouverte (« Nouvelle livraison », main levée…) : liste relue
  StreamSubscription<Uri>? _alerts;

  /// Recherche : nom ou numéro du client, référence
  final _searchField = TextEditingController();
  LivreurSearch _search = const LivreurSearch('');

  /// Commandes à prendre du numéro cherché (côté serveur) ; null : pas de
  /// recherche par numéro en cours
  List<ClaimableOrder>? _phoneMatches;
  bool _searchingPhone = false;
  Timer? _phoneDebounce;

  @override
  void initState() {
    super.initState();
    _load();
    _registerAlerts();
    _checkLocation();
    _lifecycle = AppLifecycleListener(onResume: () {
      _load(silent: true, quiet: true);
      _checkLocation();
    });
    _alerts = PushService.instance.foregroundLinks
        .where((link) => link.path.startsWith('/partenaire/'))
        .listen((_) => _load(silent: true, quiet: true));
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _alerts?.cancel();
    _phoneDebounce?.cancel();
    _searchField.dispose();
    super.dispose();
  }

  Future<void> _checkLocation() async {
    final userId = widget.repository.userId;
    if (userId == null) return;
    final choice = await LocalStore.handoverLocation(userId);
    var ready = false;
    if (choice == true) {
      try {
        ready = await LocationService.isReady();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _recordLocation = choice;
      _askLocation = choice == null || (choice && !ready);
    });
  }

  Future<void> _setRecordLocation(bool value) async {
    final userId = widget.repository.userId;
    if (userId == null || _locationBusy) return;
    setState(() => _locationBusy = true);
    try {
      if (value) await LocationService.allowHandover();
      await LocalStore.setHandoverLocation(userId, value);
      if (!mounted) return;
      setState(() {
        _recordLocation = value;
        _askLocation = false;
      });
      showPartnerToast(
        context,
        value
            ? 'Activé : votre position est enregistrée à « Livrée » seulement'
            : 'Votre position n’est pas enregistrée. Vous pouvez l’activer dans le menu ⋮',
      );
    } on LocationProblem catch (problem) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(problem.message),
          action: problem.settings == LocationSettingsTarget.none
              ? null
              : SnackBarAction(
                  label: 'Réglages',
                  onPressed: () => LocationService.openSettings(problem.settings),
                ),
        ));
    } catch (_) {
      if (mounted) showPartnerToast(context, 'Activation impossible pour le moment. Réessayez.');
    } finally {
      if (mounted) setState(() => _locationBusy = false);
    }
  }

  /// « Livrée » : la position est lue au moment du tap, pendant la saisie du code, et
  /// envoyée une fois la commande livrée, sans faire attendre le livreur
  Future<bool> _deliver(PartnerOrder order) async {
    final repository = widget.repository;
    final position = _recordLocation == true ? LocationService.handoverPosition() : null;
    final delivered = await deliverWithCode(context, repository, order.id);
    if (delivered && position != null) {
      unawaited(position.then((p) async {
        if (p != null) await repository.recordHandoverLocation(order.id, p.point, p.accuracy);
      }));
    }
    return delivered;
  }

  void _onSearch(String value) {
    final search = LivreurSearch(value);
    _phoneDebounce?.cancel();
    setState(() {
      _search = search;
      if (!search.isPhone) {
        _phoneMatches = null;
        _searchingPhone = false;
      } else {
        _searchingPhone = true;
      }
    });
    if (search.isPhone) {
      _phoneDebounce = Timer(const Duration(milliseconds: 400), () => _searchPhone(search));
    }
  }

  /// Commandes à prendre d'un numéro de client : cherchées par le serveur, qui ne
  /// renvoie jamais les numéros (migration 207)
  Future<void> _searchPhone(LivreurSearch search) async {
    final business = _business;
    try {
      final matches = await widget.repository.claimableOrders(business.id, phone: search.digits);
      if (!mounted || business.id != _business.id || _search.query != search.query) return;
      setState(() {
        _phoneMatches = matches;
        _searchingPhone = false;
      });
    } catch (e) {
      if (!mounted || _search.query != search.query) return;
      setState(() {
        _phoneMatches = const [];
        _searchingPhone = false;
      });
      showPartnerToast(
        context,
        e is PostgrestException && e.message.startsWith('NUMERO_TROP_COURT')
            ? partnerErrorMessage(e)
            : 'Recherche par numéro impossible pour le moment. Vérifiez votre connexion.',
      );
    }
  }

  void _clearSearch() {
    _searchField.clear();
    _onSearch('');
  }

  /// Ce téléphone est prévenu quand la boutique lui attribue une commande (migration 205)
  Future<void> _registerAlerts() async {
    try {
      final token = await PushService.instance.deviceToken();
      if (token == null) return;
      await widget.repository.registerPartnerPushDevice(_business.id, token, PushService.instance.platform);
    } catch (_) {
      // Migration 205 absente ou hors ligne : la liste reste à jour à l'ouverture
    }
  }

  Future<void> _openNotifications() async {
    await widget.onNotifications();
    await _registerAlerts();
  }

  /// [quiet] : actualisation en arrière-plan, sans message si le réseau manque
  Future<void> _load({bool silent = false, bool quiet = false}) async {
    // Écran quitté : myDeliveries rebasculerait l'en-tête partagé sur cette boutique
    if (!mounted) return;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final deliveries = widget.repository.myDeliveries(_business.id);
      // Migration 206 absente : pas de section « À prendre »
      final claimableLoad = widget.repository.claimableOrders(_business.id).catchError((Object _) => <ClaimableOrder>[]);
      final cashLoad = widget.repository.livreurCash(_business.id).then<LivreurCash?>((c) => c, onError: (Object _) => null);
      // Attendues l'une après l'autre (pas Future.wait / .wait) : une session
      // expirée arrive telle quelle jusqu'au `on AuthException`
      final orders = await deliveries;
      final claimable = await claimableLoad;
      final cash = await cashLoad;
      if (!mounted) return;
      setState(() {
        _orders = orders;
        _claimable = claimable;
        _cash = cash;
        _error = null;
      });
      // Recherche par numéro en cours : ses résultats suivent (main levée, attribuée…)
      if (_search.isPhone) unawaited(_searchPhone(_search));
      // Alertes « Commande attribuée » déjà démarrées, livrées ou retirées
      unawaited(PartnerAlertCleanup.sweep(widget.repository));
    } on AuthException {
      await widget.onSessionExpired();
    } catch (_) {
      if (!mounted || quiet) return;
      if (silent) {
        showPartnerToast(context, 'Actualisation impossible. Vérifiez votre connexion.');
      } else {
        setState(() => _error = 'Impossible de charger vos livraisons. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _claimAction(ClaimableOrder order, {bool release = false}) async {
    setState(() => _busyId = order.id);
    try {
      if (release) {
        await widget.repository.releaseClaim(order.id);
      } else {
        await widget.repository.claimOrder(order.id);
      }
      // Écran quitté pendant l'action (retour à la boutique gérée) : pas de relecture,
      // elle rebasculerait l'en-tête x-business-id partagé sur cette boutique
      if (!mounted) return;
      showPartnerToast(context, release ? 'Main baissée' : '✋ Noté : la boutique vous l’attribuera une fois prête');
      await _load(silent: true);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// [action] renvoie false si elle a été abandonnée : rien à annoncer
  Future<void> _run(PartnerOrder order, Future<Object?> Function() action, String success) async {
    setState(() => _busyId = order.id);
    try {
      final result = await action();
      // Écran quitté pendant l'action : pas de relecture (voir _claimAction)
      if (!mounted) return;
      if (result != false) showPartnerToast(context, success);
      await _load(silent: true);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _collect(PartnerOrder order) async {
    final currency = _business.currency;
    final method = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Encaisser ${formatCurrency(order.balanceDue, currency)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.payments_outlined),
              title: const Text('Espèces'),
              onTap: () => Navigator.of(context).pop('cash'),
            ),
            ListTile(
              leading: const Icon(Icons.phone_android_outlined),
              title: const Text('Mobile money (Wave, Orange Money…)'),
              onTap: () => Navigator.of(context).pop('mobile_money'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (method == null || !mounted) return;
    await _run(
      order,
      () => widget.repository.collectOrderPayment(order, method),
      'Paiement de ${formatCurrency(order.balanceDue, currency)} encaissé',
    );
  }

  /// « J'arrive » : notification au client, ou WhatsApp prêt à envoyer s'il n'a pas l'appli
  Future<void> _announce(PartnerOrder order) async {
    bool? notified;
    await _run(order, () async => notified = await widget.repository.announceArrival(order.id), 'Le client est prévenu');
    if (notified != false || !mounted) return;
    final phone = order.customerPhone ?? '';
    if (digitsOnly(phone).length < 7) {
      showPartnerToast(context, 'Ce client n’a ni l’appli ni numéro : il ne peut pas être prévenu.');
      return;
    }
    final text = arrivingWhatsAppMessage(order, shopName: _business.name, currency: _business.currency);
    showPartnerToast(context, 'Ce client n’a pas l’appli : envoyez le message WhatsApp');
    await launchUrl(
      Uri.parse('https://wa.me/${whatsAppNumber(phone)}?text=${Uri.encodeComponent(text)}'),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _reportFailed(PartnerOrder order) async {
    final failure = await askDeliveryFailure(context);
    if (failure == null || !mounted) return;
    await _run(
      order,
      () => widget.repository.reportDeliveryFailed(order.id, failure.reason, failure.note),
      'Signalé : la boutique et le client sont prévenus',
    );
  }

  /// « Mon code livreur » (migration 230) : à donner à une boutique ou à un client.
  Future<void> _showMyCode() async {
    String? code;
    var offline = false;
    try {
      code = await widget.repository.myLivreurCode();
    } on PostgrestException {
      code = null; // migration 230 absente ou pas de profil
    } catch (_) {
      offline = true;
    }
    if (!mounted) return;
    if (code == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(offline
            ? 'Pas de connexion : réessayez dans un instant.'
            : 'Code livreur indisponible pour le moment. Réessayez plus tard.'),
      ));
      return;
    }
    final shown = code;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Mon code livreur ELM', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              const Text('Le même pour toutes vos boutiques. Donnez-le à une boutique ou à un client.'),
              const SizedBox(height: 20),
              SelectableText(
                shown,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2,
                    ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: shown));
                  if (!context.mounted) return;
                  Navigator.of(context).pop();
                  if (!mounted) return;
                  ScaffoldMessenger.of(this.context).showSnackBar(const SnackBar(content: Text('Code copié')));
                },
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copier'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openCash() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => LivreurCashScreen(repository: widget.repository, business: _business)),
    );
    await _load(silent: true, quiet: true);
  }

  Future<void> _chooseBusiness() async {
    final picked = await showModalBottomSheet<PartnerBusiness>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final b in widget.businesses)
              ListTile(
                leading: const Icon(Icons.storefront_outlined),
                title: Text(b.name),
                trailing: b.id == _business.id ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.of(context).pop(b),
              ),
          ],
        ),
      ),
    );
    if (picked == null || picked.id == _business.id || !mounted) return;
    setState(() => _business = picked);
    _clearSearch();
    unawaited(_registerAlerts());
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final search = _search;
    final active = _orders.where((o) => !o.isHandedOver && search.matchesOrder(o)).toList();
    final done = _orders.where((o) => o.isHandedOver && search.matchesOrder(o)).toList();
    // Par numéro : réponse du serveur (vide en attendant) ; sinon par nom, ici
    final claimable = _phoneMatches ??
        (search.isPhone ? const <ClaimableOrder>[] : _claimable.where(search.matchesClaimable).toList());
    final nothingFound =
        !search.isEmpty && !_searchingPhone && active.isEmpty && done.isEmpty && claimable.isEmpty;
    final cash = _cash;
    final openAccount = cash != null && cash.balance != 0;
    final onExit = widget.onExit;
    final scaffold = Scaffold(
      appBar: AppBar(
        leading: onExit == null
            ? null
            : IconButton(
                tooltip: widget.exitLabel == null ? 'Retour à ma boutique' : 'Retour à ${widget.exitLabel}',
                onPressed: onExit,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Mes livraisons'),
            Text(_business.name, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        actions: [
          if (widget.businesses.length > 1)
            IconButton(
              tooltip: 'Changer de boutique',
              onPressed: _chooseBusiness,
              icon: const Icon(Icons.swap_horiz_rounded),
            ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'cash') _openCash();
              if (value == 'code') _showMyCode();
              if (value == 'notifications') _openNotifications();
              if (value == 'location') _setRecordLocation(_recordLocation != true);
              if (value == 'contact') showContactSheet(context);
              if (value == 'signout') widget.onSignOut();
            },
            itemBuilder: (context) => [
              if (_cash != null) PopupMenuItem(value: 'cash', child: Text(_cash!.accountTitle)),
              const PopupMenuItem(value: 'code', child: Text('Mon code livreur')),
              const PopupMenuItem(value: 'notifications', child: Text('Notifications')),
              PopupMenuItem(
                value: 'location',
                child: Text(_recordLocation == true
                    ? 'Ne plus enregistrer ma position à « Livrée »'
                    : 'Enregistrer ma position à « Livrée »'),
              ),
              const PopupMenuItem(value: 'contact', child: Text('Contacter ELM')),
              const PopupMenuItem(value: 'signout', child: Text('Se déconnecter')),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(onPressed: _load, child: const Text('Réessayer')),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(silent: true),
                  child: _orders.isEmpty && _claimable.isEmpty && !openAccount
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(height: 80),
                            PartnerEmptyState(
                              icon: Icons.delivery_dining_outlined,
                              message: 'Aucune livraison attribuée.\n'
                                  'Les commandes que la boutique vous confie arrivent ici, avec l’adresse '
                                  'et le montant à encaisser. Tirez vers le bas pour actualiser.',
                            ),
                          ],
                        )
                      : ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                          children: [
                            if (openAccount) ...[
                              LivreurCashCard(cash: cash, currency: _business.currency, onTap: _openCash),
                              const SizedBox(height: 12),
                            ],
                            TextField(
                              controller: _searchField,
                              onChanged: _onSearch,
                              textInputAction: TextInputAction.search,
                              decoration: InputDecoration(
                                labelText: 'Rechercher un client',
                                hintText: 'Nom ou numéro de téléphone',
                                prefixIcon: const Icon(Icons.search_rounded),
                                suffixIcon: search.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'Effacer la recherche',
                                        onPressed: _clearSearch,
                                        icon: const Icon(Icons.close_rounded),
                                      ),
                                helperText: search.digits.isNotEmpty && !search.isPhone
                                    ? 'Commandes à prendre : saisissez au moins '
                                        '${LivreurSearch.minPhoneDigits} chiffres du numéro'
                                    : null,
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (_searchingPhone)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 12),
                                child: LinearProgressIndicator(),
                              ),
                            if (nothingFound)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 24),
                                child: Text(
                                  'Aucune commande pour « ${search.query.trim()} ».\n'
                                  'Vérifiez le nom ou le numéro. Une commande déjà attribuée à un autre '
                                  'livreur n’apparaît pas ici.',
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            if (_askLocation && active.isNotEmpty) ...[
                              HandoverLocationCard(
                                busy: _locationBusy,
                                onAccept: () => _setRecordLocation(true),
                                onDecline: () => _setRecordLocation(false),
                              ),
                              const SizedBox(height: 12),
                            ],
                            for (final order in active) ...[
                              _DeliveryCard(
                                order: order,
                                currency: _business.currency,
                                busy: _busyId == order.id,
                                onStart: () => _run(
                                  order,
                                  () => widget.repository.startDelivery(order.id),
                                  'Bonne route ! Commande en cours de livraison',
                                ),
                                onCollect: () => _collect(order),
                                onArriving: () => _announce(order),
                                onFailed: () => _reportFailed(order),
                                onDelivered: () => _run(
                                  order,
                                  () => _deliver(order),
                                  'Commande livrée ✓',
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            if (claimable.isNotEmpty) ..._claimSection(context, claimable),
                            if (done.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                                child: Text('Livrées (24 h)', style: Theme.of(context).textTheme.titleSmall),
                              ),
                              for (final order in done)
                                ListTile(
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                  leading: const Icon(Icons.check_circle_outline_rounded),
                                  title: Text((order.customerName ?? '').trim().isEmpty
                                      ? order.reference
                                      : order.customerName!.trim()),
                                  subtitle: Text(order.displayAddress),
                                  trailing: Text(formatCurrency(order.total, _business.currency)),
                                ),
                            ],
                          ],
                        ),
                ),
    );
    if (onExit == null) return scaffold;
    // Retour (bouton ou geste) : l'espace de la boutique gérée, pas l'annuaire
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onExit();
      },
      child: scaffold,
    );
  }
}

/// ✋ « Je m'en charge » : commandes à livrer pas encore attribuées
extension on _LivreurHomeState {
  List<Widget> _claimSection(BuildContext context, List<ClaimableOrder> claimable) {
    final theme = Theme.of(context);
    final open = claimable.first.myOpenCount;
    final limit = claimable.first.claimLimit;
    final full = open >= limit;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
        child: Row(
          children: [
            Expanded(child: Text('À prendre', style: theme.textTheme.titleSmall)),
            Text('✋ $open/$limit en cours',
                style: theme.textTheme.bodySmall?.copyWith(color: full ? theme.colorScheme.error : null)),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          full
              ? 'Vous avez $limit commandes en cours : terminez-en une (payée et livrée) pour en prendre une autre.'
              : 'Levez la main sur une commande que vous voulez livrer : la boutique vous la proposera en premier.',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
      for (final c in claimable)
        Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            enabled: !c.claimedByOther,
            title: Text((c.customerName ?? '').trim().isEmpty ? 'Client' : c.customerName!.trim()),
            subtitle: Text([
              if ((c.deliveryAddress ?? '').trim().isNotEmpty) c.deliveryAddress!.trim(),
              '${c.itemCount} article${c.itemCount > 1 ? 's' : ''} · ${formatCurrency(c.total, _business.currency)}'
                  '${c.cashOnDelivery ? ' · à encaisser' : ''} · ${c.stageLabel}',
            ].join('\n')),
            isThreeLine: (c.deliveryAddress ?? '').trim().isNotEmpty,
            trailing: c.claimedByMe
                ? OutlinedButton(
                    onPressed: _busyId != null ? null : () => _claimAction(c, release: true),
                    child: const Text('✋ Pris · annuler'),
                  )
                : c.claimedByOther
                    ? const Text('Déjà pris')
                    : FilledButton(
                        onPressed: full || _busyId != null ? null : () => _claimAction(c),
                        style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                        child: Semantics(label: 'Je m’en charge', child: const Text('✋', style: TextStyle(fontSize: 20))),
                      ),
          ),
        ),
    ];
  }
}

class _DeliveryCard extends StatelessWidget {
  const _DeliveryCard({
    required this.order,
    required this.currency,
    required this.busy,
    required this.onStart,
    required this.onCollect,
    required this.onArriving,
    required this.onFailed,
    required this.onDelivered,
  });

  final PartnerOrder order;
  final String currency;
  final bool busy;
  final VoidCallback onStart;
  final VoidCallback onCollect;
  final VoidCallback onArriving;
  final VoidCallback onFailed;
  final VoidCallback onDelivered;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final address = order.displayAddress;
    final directions = order.directionsUri;
    final paid = !order.canCollect;

    final Widget action;
    if (!order.isOutForDelivery) {
      action = FilledButton.icon(
        onPressed: busy ? null : onStart,
        icon: const Icon(Icons.delivery_dining_outlined),
        label: Text(order.isDeliveryFailed ? 'Repartir chez le client' : 'Démarrer la livraison'),
      );
    } else if (!paid) {
      action = FilledButton.icon(
        onPressed: busy ? null : onCollect,
        icon: const Icon(Icons.payments_outlined),
        label: Text('Encaisser ${formatCurrency(order.balanceDue, currency)}'),
      );
    } else {
      action = FilledButton.icon(
        onPressed: busy ? null : onDelivered,
        icon: const Icon(Icons.task_alt_rounded),
        label: const Text('Marquer livrée'),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CustomerContactCard(
          name: order.customerName,
          phone: order.customerPhone,
          phone2: order.customerPhone2,
          extra: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusChip(
                    label: order.isDeliveryFailed
                        ? 'Non livrée'
                        : order.isOutForDelivery
                            ? 'À livrer · en route'
                            : 'À livrer',
                    tone: order.isDeliveryFailed ? StatusTone.warning : StatusTone.info,
                  ),
                  const SizedBox(width: 8),
                  Text(order.reference, style: theme.textTheme.bodySmall),
                ],
              ),
              // Utile aussi au livreur suivant : ce qui a bloqué la dernière fois
              if (deliveryFailedText(order) case final failed?) ...[
                const SizedBox(height: 8),
                Text(
                  order.isDeliveryFailed
                      ? '$failed. La boutique voit avec le client : ne repartez qu’une fois d’accord avec elle.'
                      : 'Tentative précédente : $failed',
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              if (address.isNotEmpty || directions != null) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      order.deliveryLocation != null ? Icons.location_on : Icons.place_outlined,
                      size: 18,
                      color: order.deliveryLocation != null ? scheme.error : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(address.isNotEmpty ? address : 'Position indiquée sur la carte'),
                    ),
                    if (directions != null)
                      TextButton(
                        onPressed: () => launchUrl(directions, mode: LaunchMode.externalApplication),
                        child: const Text('Itinéraire'),
                      ),
                  ],
                ),
                if (order.deliveryLocation != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 24),
                    child: Text(
                      'Point exact choisi par le client sur la carte',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
              ],
              const SizedBox(height: 6),
              Text(
                order.items.map((i) => '${i.quantity} × ${i.name}').join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if ((order.notes ?? '').trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Note : ${order.notes!.trim()}',
                      style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
                ),
              if (order.isDeliveryFeeToSet)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Frais de livraison pas encore fixés : appelez la boutique avant d’encaisser.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      paid ? 'Déjà payée' : (order.isCashOnDelivery ? 'À encaisser à la livraison' : 'Reste à encaisser'),
                    ),
                  ),
                  Text(
                    formatCurrency(paid ? order.total : order.balanceDue, currency),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: paid ? null : scheme.error,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
        if (order.isOutForDelivery && order.canReportDelivery) ...[
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy || order.deliveryArrivingAt != null ? null : onArriving,
                  icon: Icon(order.deliveryArrivingAt != null ? Icons.check_rounded : Icons.campaign_outlined),
                  label: Text(order.deliveryArrivingAt != null ? 'Client prévenu' : 'J’arrive'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: busy ? null : onFailed,
                  style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                  child: const Text('Non livrée'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        action,
      ],
    );
  }
}
