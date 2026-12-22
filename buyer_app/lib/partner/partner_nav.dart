import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/analytics.dart';


/// Onglets du bas de l'espace partenaire. [offers] = « Catalogue » : produits ET
/// prestations dans un seul onglet, pour une activité qui a les deux (4 onglets au plus)
enum PartnerTab { products, orders, workshop, catalog, shop, offers }

/// Partie affichée de l'onglet Catalogue
enum OffersSection { products, services }

/// Onglets « de travail » : utiles une fois la boutique prête à recevoir des
/// clients. Pendant la mise en route, on ne garde que ceux qui la préparent.
const operationalTabs = {PartnerTab.orders, PartnerTab.workshop};

/// Onglets de la boutique, dans un ordre FIXE : Ma boutique d'abord, puis
/// l'activité principale. La version « mise en route » est une sous-suite de la
/// version complète — un onglet ne change jamais de place relative, seuls
/// des onglets s'insèrent.
///
/// [pendingWork] : onglets qui ont quelque chose à traiter (commande arrivée,
/// demande de rendez-vous). Ils restent visibles même pendant la mise en route :
/// on ne cache jamais du travail en attente.
List<PartnerTab> partnerTabs({
  required bool sellsProducts,
  required bool hasServices,
  required bool serviceFirst,
  required bool onboarding,
  Set<PartnerTab> pendingWork = const {},
}) {
  final List<PartnerTab> full;
  if (sellsProducts && hasServices) {
    // Les deux activités : un seul onglet Catalogue (produits + prestations), puis le
    // travail, activité principale d'abord — 4 onglets, la barre reste lisible
    final work = serviceFirst
        ? [PartnerTab.workshop, PartnerTab.orders]
        : [PartnerTab.orders, PartnerTab.workshop];
    full = [PartnerTab.shop, PartnerTab.offers, ...work];
  } else {
    full = [
      PartnerTab.shop,
      if (sellsProducts) ...[PartnerTab.products, PartnerTab.orders],
      if (hasServices) ...[PartnerTab.workshop, PartnerTab.catalog],
    ];
  }
  if (!onboarding) return full;
  return [
    for (final tab in full)
      if (!operationalTabs.contains(tab) || pendingWork.contains(tab)) tab,
  ];
}

/// Onglet ouvert à l'arrivée dans une boutique : le premier onglet de travail
/// (Commandes ou Atelier, selon l'activité principale) — c'est là qu'arrivent les
/// clients. Sans onglet de travail (mise en route) : Ma boutique.
PartnerTab partnerHomeTab(List<PartnerTab> tabs) => tabs.firstWhere(
      operationalTabs.contains,
      orElse: () => tabs.isEmpty ? PartnerTab.shop : tabs.first,
    );

/// Étape de la navigation, mémorisée par boutique sur ce téléphone
enum PartnerNavPhase { onboarding, full }

/// Une boutique est « neuve » si elle n'a encore rien à vendre. Une boutique
/// déjà en activité ne repasse jamais en navigation réduite (mise à jour de
/// l'app comprise), et un gérant arrive sur une boutique déjà configurée.
PartnerNavPhase initialNavPhase({
  required String role,
  required int productCount,
  required int? serviceCount,
}) {
  final configures = role == 'owner' || role == 'admin';
  final empty = productCount == 0 && (serviceCount ?? 0) == 0;
  return configures && empty ? PartnerNavPhase.onboarding : PartnerNavPhase.full;
}

/// Mémoire de la navigation (SharedPreferences) : étape et onglets à faire
/// remarquer, par boutique
class PartnerNavStore {
  const PartnerNavStore(this.prefs);

  final SharedPreferences prefs;

  static String _phaseKey(String businessId) => 'partner_nav_phase_$businessId';
  static String _newKey(String businessId) => 'partner_nav_new_$businessId';
  static String _offersKey(String businessId) => 'partner_nav_offers_$businessId';

  /// Partie du Catalogue choisie la dernière fois (Produits / Prestations) ; null :
  /// jamais choisie, l'activité principale s'affiche
  OffersSection? offersSection(String businessId) =>
      OffersSection.values.where((s) => s.name == prefs.getString(_offersKey(businessId))).firstOrNull;

  Future<void> setOffersSection(String businessId, OffersSection section) =>
      prefs.setString(_offersKey(businessId), section.name);

  PartnerNavPhase? phase(String businessId) => switch (prefs.getString(_phaseKey(businessId))) {
        'onboarding' => PartnerNavPhase.onboarding,
        'full' => PartnerNavPhase.full,
        _ => null,
      };

  Future<void> setPhase(String businessId, PartnerNavPhase phase) =>
      prefs.setString(_phaseKey(businessId), phase.name);

  Set<PartnerTab> newTabs(String businessId) => {
        for (final name in prefs.getStringList(_newKey(businessId)) ?? const <String>[])
          ...PartnerTab.values.where((t) => t.name == name),
      };

  Future<void> setNewTabs(String businessId, Set<PartnerTab> tabs) => tabs.isEmpty
      ? prefs.remove(_newKey(businessId))
      : prefs.setStringList(_newKey(businessId), [for (final t in tabs) t.name]);
}

/// Halo qui pulse derrière l'icône d'un onglet nouvellement ajouté. Sans
/// animation (réglage d'accessibilité du téléphone), un simple point fixe.
class PulseHighlight extends StatefulWidget {
  const PulseHighlight({super.key, required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<PulseHighlight> createState() => _PulseHighlightState();
}

class _PulseHighlightState extends State<PulseHighlight> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  bool get _animate => widget.active && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PulseHighlight oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (_animate) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    final color = Theme.of(context).colorScheme.primary;
    return Semantics(
      label: 'nouveau',
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (_animate)
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final t = Curves.easeOut.transform(_controller.value);
                return IgnorePointer(
                  child: Container(
                    width: 24 + 24 * t,
                    height: 24 + 24 * t,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color.withValues(alpha: 0.35 * (1 - t)),
                    ),
                  ),
                );
              },
            ),
          widget.child,
          // Repère fixe : reste visible quand l'animation est coupée
          Positioned(
            top: -2,
            right: -4,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
          ),
        ],
      ),
    );
  }
}

/// Écran mesuré (lib/services/analytics.dart) pour l'onglet affiché
AnalyticsScreen partnerTabScreen(PartnerTab tab, OffersSection section) => switch (tab) {
      PartnerTab.products => AnalyticsScreen.partnerProducts,
      PartnerTab.orders => AnalyticsScreen.partnerOrders,
      PartnerTab.workshop => AnalyticsScreen.partnerWorkshop,
      PartnerTab.catalog => AnalyticsScreen.partnerServices,
      PartnerTab.shop => AnalyticsScreen.partnerShop,
      PartnerTab.offers =>
        section == OffersSection.services ? AnalyticsScreen.partnerServices : AnalyticsScreen.partnerProducts,
    };
