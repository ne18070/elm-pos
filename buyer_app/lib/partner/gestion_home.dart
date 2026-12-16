import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import 'dashboard_screen.dart';
import 'expenses_screen.dart';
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
    this.email,
    this.onOpenDeliveries,
  });

  final PartnerRepository repository;

  /// Établissements où ce compte a au moins un droit de gestion
  final List<PartnerBusiness> businesses;
  final Map<String, GestionAccess> access;
  final String? email;
  final Future<void> Function() onSignOut;
  final Future<void> Function() onSessionExpired;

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

  void _open(Widget screen) {
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final access = _access;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestion'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'deliveries') widget.onOpenDeliveries?.call();
              if (value == 'signout') widget.onSignOut();
            },
            itemBuilder: (context) => [
              if (widget.onOpenDeliveries != null)
                const PopupMenuItem(value: 'deliveries', child: Text('Mes livraisons')),
              const PopupMenuItem(value: 'signout', child: Text('Se déconnecter')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const CircleAvatar(child: Icon(Icons.storefront_outlined)),
            title: Text(_business.name, style: theme.textTheme.titleMedium),
            subtitle: Text(widget.email ?? 'Accès gestion'),
            trailing: widget.businesses.length > 1
                ? TextButton(onPressed: _chooseBusiness, child: const Text('Changer'))
                : null,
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
