import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../services/analytics.dart';
import '../widgets/contact_sheet.dart';
import '../widgets/drawer_items.dart';
import '../widgets/update_banner.dart';
import 'dashboard_screen.dart';
import 'expenses_screen.dart';
import 'partner_drawer.dart';
import 'partner_models.dart';
import 'partner_repository.dart';

/// Espace partenaire d'un compte qui ne gère pas la boutique (rôle staff…) mais a
/// reçu des droits de gestion (migration 239) : seulement « Tableau de bord » et
/// « Dépenses ». Produits, commandes et « Ma boutique » restent aux responsables.
class GestionHome extends StatefulWidget {
  const GestionHome({
    super.key,
    required this.repository,
    required this.businesses,
    required this.access,
    required this.onSignOut,
    required this.onSessionExpired,
    required this.onNotifications,
    required this.onDeleteAccount,
    this.displayName = 'Mon compte',
    this.email,
    this.onOpenDeliveries,
    this.onOpenShops,
  });

  final PartnerRepository repository;

  /// Établissements où ce compte a au moins un droit de gestion
  final List<PartnerBusiness> businesses;
  final Map<String, GestionAccess> access;
  /// Nom du compte, en tête du menu
  final String displayName;
  final String? email;
  final Future<void> Function() onSignOut;
  final Future<void> Function() onSessionExpired;
  final Future<void> Function() onNotifications;

  /// Demande de suppression du compte (exigence des stores, comme le menu partenaire)
  final VoidCallback onDeleteAccount;

  /// Espace = accueil de l'app : ouvre l'annuaire à sa place
  final VoidCallback? onOpenShops;

  /// Compte aussi livreur d'une boutique : « Mes livraisons »
  final VoidCallback? onOpenDeliveries;

  @override
  State<GestionHome> createState() => _GestionHomeState();
}

class _GestionHomeState extends State<GestionHome> {
  late PartnerBusiness _business = widget.businesses.first;

  /// null : abonnement pas encore lu (ou hors ligne : on laisse accéder, le serveur
  /// vérifie chaque droit)
  SubscriptionStatus? _subscription;

  GestionAccess get _access => widget.access[_business.id] ?? GestionAccess.none;

  @override
  void initState() {
    super.initState();
    Analytics.setSpace(AnalyticsSpace.gestion);
    _checkSubscription();
  }

  @override
  void didUpdateWidget(GestionHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Droits relus : boutique retirée de la liste → la première restante
    if (!widget.businesses.any((b) => b.id == _business.id)) {
      _business = widget.businesses.first;
      _checkSubscription();
    }
  }

  Future<void> _checkSubscription() async {
    final business = _business;
    setState(() => _subscription = null);
    try {
      final sub = await widget.repository.subscription(business.id);
      if (mounted && _business.id == business.id) {
        setState(() => _subscription = PartnerSubscription.effectiveStatus(sub));
      }
    } on AuthException {
      await widget.onSessionExpired();
    } catch (_) {
      // Hors ligne : pas de blocage sur une lecture ratée
    }
  }

  bool get _blocked => _subscription == SubscriptionStatus.expired || _subscription == SubscriptionStatus.none;

  Future<void> _chooseBusiness() async {
    final chosen = await showModalBottomSheet<PartnerBusiness>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final b in widget.businesses)
              ListTile(
                leading: const Icon(Icons.storefront_outlined),
                title: Text(b.name),
                trailing: b.id == _business.id ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(context).pop(b),
              ),
          ],
        ),
      ),
    );
    if (chosen == null || chosen.id == _business.id || !mounted) return;
    setState(() => _business = chosen);
    await _checkSubscription();
  }

  /// Même menu latéral que l'espace boutique et l'espace livreur
  Widget _buildDrawer(BuildContext context, GestionAccess access) {
    final canPop = hasScreenBehind(context);
    return PartnerDrawerShell(
      header: PartnerDrawerHeader(
        name: widget.displayName,
        subtitle: widget.email,
        business: _business,
        businessCount: widget.businesses.length,
        businessCaption: 'Accès gestion',
        onSwitchBusiness: closeDrawerThen(context, _chooseBusiness),
      ),
      onLeave: canPop ? () => Navigator.of(context).maybePop() : widget.onOpenShops,
      leaveLabel: canPop ? 'Retour à l’annuaire' : partnerDirectoryLabel,
      leaveIcon: canPop ? Icons.arrow_back_rounded : Icons.travel_explore_rounded,
      onSignOut: widget.onSignOut,
      children: [
        const UpdateBanner(),
        if (!_blocked && (access.dashboard || access.viewExpenses)) ...[
          const DrawerGroupTitle('Gestion'),
          if (access.dashboard)
            DrawerItem(
              icon: Icons.insights_outlined,
              label: 'Tableau de bord',
              subtitle: 'Ventes, reste à encaisser, meilleures ventes',
              onTap: closeDrawerThen(
                context,
                () => _open(DashboardScreen(repository: widget.repository, business: _business, access: access)),
              ),
            ),
          if (access.viewExpenses)
            DrawerItem(
              icon: Icons.receipt_long_outlined,
              label: 'Dépenses',
              subtitle: 'Loyer, salaires, transport…',
              onTap: closeDrawerThen(
                context,
                () => _open(ExpensesScreen(repository: widget.repository, business: _business, access: access)),
              ),
            ),
        ],
        if (widget.onOpenDeliveries != null) ...[
          const DrawerGroupTitle('Livraisons'),
          DrawerItem(
            icon: Icons.delivery_dining_outlined,
            label: 'Mes livraisons',
            subtitle: 'Commandes que l’on vous confie en tant que livreur',
            onTap: closeDrawerThen(context, widget.onOpenDeliveries!),
          ),
        ],
        const DrawerGroupTitle('Paramètres'),
        PartnerNotificationsItem(onTap: closeDrawerThen(context, () => widget.onNotifications())),
        ...partnerHelpItems(
          context,
          onContact: () => showContactSheet(context),
          onDeleteAccount: widget.onDeleteAccount,
        ),
      ],
    );
  }

  void _open(Widget screen) {
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final access = _access;
    return Scaffold(
      appBar: AppBar(title: const Text('Gestion')),
      drawer: _buildDrawer(context, access),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // Même modèle que l'en-tête du menu : on touche la boutique pour en changer
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const CircleAvatar(child: Icon(Icons.storefront_outlined)),
            title: Text(_business.name, style: theme.textTheme.titleMedium),
            subtitle: Text(widget.businesses.length > 1
                ? 'Accès gestion · ${widget.businesses.length} boutiques'
                : 'Accès gestion'),
            trailing: widget.businesses.length > 1 ? const Icon(Icons.unfold_more_rounded) : null,
            onTap: widget.businesses.length > 1 ? _chooseBusiness : null,
          ),
          const SizedBox(height: 8),
          if (_blocked)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'L’abonnement de ${_business.name} n’est plus actif. Le propriétaire peut le renouveler '
                  'depuis son espace ; la gestion sera de nouveau disponible ensuite.',
                ),
              ),
            )
          else ...[
            if (access.dashboard)
              _GestionEntry(
                icon: Icons.insights_outlined,
                title: 'Tableau de bord',
                subtitle: 'Ventes, reste à encaisser, meilleures ventes',
                onTap: () => _open(DashboardScreen(repository: widget.repository, business: _business, access: access)),
              ),
            if (access.viewExpenses)
              _GestionEntry(
                icon: Icons.receipt_long_outlined,
                title: 'Dépenses',
                subtitle: access.recordExpense ? 'Enregistrer et suivre les dépenses' : 'Suivre les dépenses',
                onTap: () => _open(ExpensesScreen(repository: widget.repository, business: _business, access: access)),
              ),
          ],
          // Compte aussi livreur : visible ici, pas seulement dans le menu
          if (widget.onOpenDeliveries != null)
            _GestionEntry(
              icon: Icons.delivery_dining_outlined,
              title: 'Mes livraisons',
              subtitle: 'Commandes que l’on vous confie en tant que livreur',
              onTap: widget.onOpenDeliveries!,
            ),
          const SizedBox(height: 16),
          Text(
            'Votre compte a accès à la gestion de cette boutique. Les produits, les commandes et '
            '« Ma boutique » restent réservés au propriétaire et aux responsables.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _GestionEntry extends StatelessWidget {
  const _GestionEntry({required this.icon, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          minVerticalPadding: 16,
          leading: Icon(icon, size: 28),
          title: Text(title),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );
}
