import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show User;

import '../config.dart';
import '../widgets/common.dart';
import '../widgets/drawer_items.dart';
import '../widgets/update_banner.dart';
import 'partner_models.dart';
import 'partner_widgets.dart';

// ─── Rôles ────────────────────────────────────────────────────────────────────

/// Libellé du rôle sur la boutique active, comme sur le web
String partnerRoleLabel(String role) => switch (role) {
      'owner' => 'Propriétaire',
      'admin' => 'Administrateur',
      'manager' => 'Gérant',
      'livreur' => 'Livreur',
      _ => 'Membre',
    };

/// Ce que le rôle voit dans le menu. Les droits réels restent vérifiés par la
/// base (RLS) : ceci évite seulement de montrer une entrée qui serait refusée.
class PartnerMenuAccess {
  const PartnerMenuAccess(this.role);

  final String role;

  /// L'abonnement est payé par le propriétaire (subscriptions.owner_id)
  bool get canManageSubscription => role == 'owner';

  /// La mise en route (logo, coordonnées, annuaire) relève des responsables ;
  /// un gérant travaille sur une boutique déjà configurée
  bool get seesSetupGuide => role == 'owner' || role == 'admin';

  /// « Inviter mes clients » : les responsables de la boutique, pas un livreur
  bool get canInviteClients => role == 'owner' || role == 'admin' || role == 'manager';
}

// ─── Mise en route ────────────────────────────────────────────────────────────

/// Onglet de l'espace partenaire où se fait une étape
enum SetupTarget { shop, products, catalog }

class PartnerSetupStep {
  const PartnerSetupStep({
    required this.id,
    required this.label,
    required this.done,
    required this.target,
    this.essential = false,
  });

  final String id;
  final String label;
  final bool done;
  final SetupTarget target;

  /// Indispensable pour recevoir des clients : un moyen de joindre la boutique
  /// et une première offre en ligne. Le reste (logo, adresse…) améliore la
  /// vitrine sans bloquer la suite.
  final bool essential;
}

/// La boutique peut recevoir des clients : téléphone ET au moins une offre
/// publiée, tous deux connus (lus) et faits. Débloque la navigation complète.
bool partnerSetupEssentialsDone(List<PartnerSetupStep> steps) {
  final ids = steps.map((s) => s.id).toSet();
  final hasOffer = ids.contains('product') || ids.contains('service');
  return ids.contains('phone') && hasOffer && steps.where((s) => s.essential).every((s) => s.done);
}

/// Étapes pour qu'une boutique soit prête à recevoir des clients, selon son
/// activité. [profile] null = pas encore chargé : on ne liste alors que ce qui
/// est connu, sans annoncer de faux « à faire ».
List<PartnerSetupStep> partnerSetupSteps({
  required PartnerBusiness business,
  required ShopProfile? profile,
  required int activeProducts,
  required int? activeServices,
}) {
  bool filled(String? v) => (v ?? '').trim().isNotEmpty;
  return [
    if (profile != null) ...[
      PartnerSetupStep(
        id: 'logo',
        label: 'Ajouter votre logo',
        done: filled(profile.logoUrl),
        target: SetupTarget.shop,
      ),
      PartnerSetupStep(
        id: 'phone',
        label: 'Indiquer votre téléphone',
        done: filled(profile.phone),
        target: SetupTarget.shop,
        essential: true,
      ),
      PartnerSetupStep(
        id: 'address',
        label: 'Indiquer votre adresse',
        done: filled(profile.address),
        target: SetupTarget.shop,
      ),
      // Restaurant : sans horaires, un client peut commander en pleine nuit
      if (business.isRestaurant && profile.openingHoursSupported)
        PartnerSetupStep(
          id: 'hours',
          label: 'Indiquer vos horaires',
          done: profile.openingHours != null,
          target: SetupTarget.shop,
        ),
    ],
    if (business.sellsProducts)
      PartnerSetupStep(
        id: 'product',
        label: 'Mettre un produit en ligne',
        done: activeProducts > 0,
        target: SetupTarget.products,
        essential: true,
      ),
    if (business.hasServices && activeServices != null)
      PartnerSetupStep(
        id: 'service',
        label: 'Publier une prestation',
        done: activeServices > 0,
        target: SetupTarget.catalog,
        essential: true,
      ),
    if (profile != null)
      PartnerSetupStep(
        id: 'directory',
        label: 'Apparaître dans l’annuaire',
        done: profile.directoryListed,
        target: SetupTarget.shop,
      ),
  ];
}

// ─── Tiroir ───────────────────────────────────────────────────────────────────

/// Menu latéral de l'espace partenaire : compte, réglages, aide, déconnexion
/// toujours visible en bas. [business] null tant qu'aucune boutique n'est prête
/// (chargement, aucune boutique, abonnement expiré) : seules les entrées qui ne
/// dépendent pas d'elle restent.
class PartnerDrawer extends StatelessWidget {
  const PartnerDrawer({
    super.key,
    required this.user,
    required this.business,
    required this.businessCount,
    required this.subscription,
    required this.setupSteps,
    required this.unansweredReviews,
    required this.onSwitchBusiness,
    required this.onOpenTarget,
    required this.onOpenReviews,
    required this.onNotifications,
    required this.onContact,
    required this.onDeleteAccount,
    required this.onSignOut,
    this.onOpenDeliveries,
    this.onOpenLivreursCash,
    this.livreursCashLabel,
    this.onOpenDashboard,
    this.onOpenExpenses,
    this.onInviteClients,
    this.onLeave,
    this.onOpenShops,
    this.onShowAllTabs,
    this.canRenewInApp = true,
    this.onRenew,
  });

  final User? user;
  final PartnerBusiness? business;
  final int businessCount;
  final PartnerSubscription? subscription;
  final List<PartnerSetupStep> setupSteps;
  final int unansweredReviews;
  final VoidCallback onSwitchBusiness;
  final ValueChanged<SetupTarget> onOpenTarget;
  final VoidCallback onOpenReviews;
  final VoidCallback onNotifications;
  final VoidCallback onContact;
  final VoidCallback onDeleteAccount;
  final VoidCallback onSignOut;

  /// « Mes livraisons » : le compte livre aussi pour une boutique (rôle Livreur).
  /// null : pas livreur
  final VoidCallback? onOpenDeliveries;

  /// « Argent des livreurs » (migration 219). null : aucun livreur
  final VoidCallback? onOpenLivreursCash;
  final String? livreursCashLabel;

  /// « Tableau de bord » / « Dépenses » (migration 236). null : pas le droit
  final VoidCallback? onOpenDashboard;
  final VoidCallback? onOpenExpenses;

  /// Contacts du téléphone → invitation par WhatsApp (invite_clients_screen.dart)
  final VoidCallback? onInviteClients;

  /// Retour à l'annuaire (l'espace est ouvert par-dessus) : sur iPhone, le
  /// balayage depuis le bord ouvre ce menu au lieu de revenir en arrière
  final VoidCallback? onLeave;

  /// Espace partenaire = accueil de l'app (rien derrière) : ouvre l'annuaire à sa
  /// place, en bas du menu au lieu du retour
  final VoidCallback? onOpenShops;

  /// Navigation réduite de la mise en route : afficher tout de suite tous les
  /// onglets, sans attendre la fin des étapes
  final VoidCallback? onShowAllTabs;

  /// Paiement de l'abonnement sur le site (pas sur iOS : règles de l'App Store)
  final bool canRenewInApp;
  final VoidCallback? onRenew;

  /// Ferme le tiroir, puis lance l'action (sinon une page poussée s'ouvrirait
  /// sous le tiroir encore visible)
  VoidCallback _closeThen(BuildContext context, VoidCallback action) => () {
        Navigator.of(context).pop();
        action();
      };

  @override
  Widget build(BuildContext context) {
    final b = business;
    final access = PartnerMenuAccess(b?.role ?? '');
    final showSetup = b != null &&
        access.seesSetupGuide &&
        setupSteps.isNotEmpty &&
        setupSteps.any((s) => !s.done);

    return PartnerDrawerShell(
      header: PartnerDrawerHeader(
        name: partnerDisplayName(user),
        subtitle: user?.email,
        avatarUrl: '${user?.userMetadata?['avatar_url'] ?? ''}'.trim(),
        business: b,
        businessCount: businessCount,
        onSwitchBusiness: _closeThen(context, onSwitchBusiness),
      ),
      onLeave: onLeave ?? onOpenShops,
      leaveLabel: onLeave == null && onOpenShops != null ? partnerDirectoryLabel : 'Retour à l’annuaire',
      leaveIcon: onLeave == null && onOpenShops != null ? Icons.travel_explore_rounded : Icons.arrow_back_rounded,
      onSignOut: onSignOut,
      children: [
        const UpdateBanner(),
        if (showSetup)
          PartnerSetupCard(
            steps: setupSteps,
            onOpen: (step) => _closeThen(context, () => onOpenTarget(step.target))(),
            onShowAllTabs: onShowAllTabs == null ? null : _closeThen(context, onShowAllTabs!),
          ),

        if (onOpenDashboard != null || onOpenExpenses != null) const DrawerGroupTitle('Gestion'),
        if (onOpenDashboard != null)
          DrawerItem(
            icon: Icons.insights_outlined,
            label: 'Tableau de bord',
            subtitle: 'Ventes, reste à encaisser, meilleures ventes',
            onTap: _closeThen(context, onOpenDashboard!),
          ),
        if (onOpenExpenses != null)
          DrawerItem(
            icon: Icons.receipt_long_outlined,
            label: 'Dépenses',
            subtitle: 'Loyer, salaires, transport…',
            onTap: _closeThen(context, onOpenExpenses!),
          ),

        if (onOpenDeliveries != null || onOpenLivreursCash != null) const DrawerGroupTitle('Livraisons'),
        if (onOpenDeliveries != null)
          DrawerItem(
            icon: Icons.delivery_dining_outlined,
            label: 'Mes livraisons',
            subtitle: 'Commandes que l’on vous confie en tant que livreur',
            onTap: _closeThen(context, onOpenDeliveries!),
          ),
        if (onOpenLivreursCash != null)
          DrawerItem(
            icon: Icons.payments_outlined,
            label: 'Argent des livreurs',
            subtitle: livreursCashLabel,
            onTap: _closeThen(context, onOpenLivreursCash!),
          ),

        // ── Compte ── (changer de boutique : l'en-tête ci-dessus ; « Ma boutique » :
        // l'onglet de la barre du bas — pas de doublon ici, le menu reste court)
        if (b != null && access.canManageSubscription) ...[
          const DrawerGroupTitle('Compte'),
          _SubscriptionItem(
            subscription: subscription,
            onTap: canRenewInApp && onRenew != null ? _closeThen(context, onRenew!) : null,
          ),
        ],

        // ── Paramètres ──
        const DrawerGroupTitle('Paramètres'),
        if (b != null) ...[
          DrawerItem(
            icon: Icons.star_outline_rounded,
            label: 'Avis clients',
            badge: unansweredReviews,
            onTap: _closeThen(context, onOpenReviews),
          ),
          if (onInviteClients != null && access.canInviteClients)
            DrawerItem(
              icon: Icons.person_add_alt_outlined,
              label: 'Inviter mes clients',
              subtitle: 'Depuis vos contacts, par WhatsApp',
              onTap: _closeThen(context, onInviteClients!),
            ),
        ],
        PartnerNotificationsItem(onTap: _closeThen(context, onNotifications)),

        ...partnerHelpItems(context, onContact: onContact, onDeleteAccount: onDeleteAccount),
      ],
    );
  }
}

// ─── Modèle commun ────────────────────────────────────────────────────────────

/// Entrée du bas des menus quand l'espace partenaire est l'accueil de l'app
const partnerDirectoryLabel = 'Voir les boutiques ELM';

/// Ferme le menu, puis lance l'action (sinon une page poussée s'ouvrirait sous le
/// menu encore visible)
VoidCallback closeDrawerThen(BuildContext context, VoidCallback action) => () {
      Navigator.of(context).pop();
      action();
    };

/// Un écran est-il ouvert derrière celui-ci ? Jamais Navigator.canPop() pour le décider :
/// il répond aussi « oui » quand le menu latéral est ouvert (le fermer est un retour).
/// L'espace servant d'accueil affichait alors « Retour à l'annuaire », sans effet.
bool hasScreenBehind(BuildContext context) => !(ModalRoute.of(context)?.isFirst ?? true);

/// Menu latéral commun aux espaces professionnels (boutique, gestion, livreur) :
/// même en-tête, mêmes groupes, et en bas, toujours visibles, le retour (s'il y a un
/// écran derrière) et la déconnexion.
class PartnerDrawerShell extends StatelessWidget {
  const PartnerDrawerShell({
    super.key,
    required this.header,
    required this.children,
    required this.onSignOut,
    this.onLeave,
    this.leaveLabel = 'Retour à l’annuaire',
    this.leaveIcon = Icons.arrow_back_rounded,
  });

  final Widget header;
  final List<Widget> children;
  final VoidCallback onSignOut;

  /// Retour à l'écran de derrière (annuaire, boutique gérée…) : sur iPhone, le
  /// balayage depuis le bord ouvre ce menu au lieu de revenir en arrière
  final VoidCallback? onLeave;
  final String leaveLabel;
  final IconData leaveIcon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            header,
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 8),
                children: [...children, const AppVersionLabel()],
              ),
            ),
            const Divider(height: 1),
            if (onLeave != null)
              DrawerItem(
                icon: leaveIcon,
                label: leaveLabel,
                onTap: closeDrawerThen(context, onLeave!),
              ),
            DrawerItem(
              icon: Icons.logout_rounded,
              label: 'Se déconnecter',
              color: scheme.error,
              onTap: closeDrawerThen(context, onSignOut),
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }
}

/// « Notifications », même libellé dans tous les menus
class PartnerNotificationsItem extends StatelessWidget {
  const PartnerNotificationsItem({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => DrawerItem(
        icon: Icons.notifications_outlined,
        label: 'Notifications',
        subtitle: 'Vérifier et tester sur ce téléphone',
        onTap: onTap,
      );
}

/// Groupe « Aide » + suppression du compte, en fin de chaque menu (la suppression
/// est une exigence des stores : toujours accessible, à l'écart des actions courantes)
List<Widget> partnerHelpItems(
  BuildContext context, {
  required VoidCallback onContact,
  required VoidCallback? onDeleteAccount,
}) =>
    [
      const DrawerGroupTitle('Aide'),
      DrawerItem(
        icon: Icons.support_agent_outlined,
        label: 'Nous contacter',
        onTap: closeDrawerThen(context, onContact),
      ),
      DrawerItem(
        icon: Icons.description_outlined,
        label: 'Conditions d’utilisation',
        onTap: () => openExternal(context, Uri.parse(AppConfig.termsUrl)),
      ),
      DrawerItem(
        icon: Icons.privacy_tip_outlined,
        label: 'Confidentialité',
        onTap: () => openExternal(context, Uri.parse(AppConfig.privacyUrl)),
      ),
      if (onDeleteAccount != null) ...[
        const Divider(height: 24, indent: 16, endIndent: 16),
        DrawerItem(
          icon: Icons.person_remove_outlined,
          label: 'Supprimer mon compte',
          color: Theme.of(context).colorScheme.error,
          onTap: closeDrawerThen(context, onDeleteAccount),
        ),
      ],
    ];

// ─── En-tête ──────────────────────────────────────────────────────────────────

/// Nom affiché : celui du compte, sinon le début de l'adresse email, sinon le numéro
/// (livreur connecté par numéro)
String partnerDisplayName(User? user) {
  final meta = user?.userMetadata ?? const {};
  final name = '${meta['full_name'] ?? meta['name'] ?? ''}'.trim();
  if (name.isNotEmpty) return name;
  final email = user?.email ?? '';
  if (email.contains('@')) return email.split('@').first;
  if (email.isNotEmpty) return email;
  final phone = user?.phone ?? '';
  return phone.isEmpty ? 'Mon compte' : '+$phone';
}

/// Initiales de l'avatar : « Awa Diop » → « AD », « moussa » → « M »
String partnerInitials(String name) => drawerInitials(name);

/// En-tête des menus professionnels : avatar, nom, email ou numéro, et la boutique
/// active (touchée : changer de boutique, s'il y en a plusieurs)
class PartnerDrawerHeader extends StatelessWidget {
  const PartnerDrawerHeader({
    super.key,
    required this.name,
    this.subtitle,
    this.avatarUrl = '',
    this.business,
    this.businessCount = 0,
    this.onSwitchBusiness,
    this.businessCaption,
  });

  final String name;
  final String? subtitle;
  final String avatarUrl;
  final PartnerBusiness? business;
  final int businessCount;
  final VoidCallback? onSwitchBusiness;

  /// Sous le nom de la boutique ; par défaut le rôle (« Gérant »…)
  final String? businessCaption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final b = business;
    final sub = (subtitle ?? '').trim();
    final canSwitch = businessCount > 1 && onSwitchBusiness != null;
    return Container(
      width: double.infinity,
      color: scheme.primaryContainer,
      padding: const EdgeInsets.fromLTRB(20, 20, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            foregroundImage: avatarUrl.isEmpty ? null : NetworkImage(avatarUrl),
            child: Text(partnerInitials(name), style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimary)),
          ),
          const SizedBox(height: 12),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimaryContainer),
          ),
          if (sub.isNotEmpty && sub != name)
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer.withValues(alpha: 0.8)),
            ),
          if (b != null) ...[
            const SizedBox(height: 12),
            Material(
              color: scheme.surface.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: canSwitch ? onSwitchBusiness : null,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      BoutiqueLogo(url: b.logoUrl, size: 32),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
                            Text(
                              businessCaption ?? partnerRoleLabel(b.role),
                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      if (canSwitch) const Icon(Icons.unfold_more_rounded, size: 20),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Carte de mise en route ───────────────────────────────────────────────────

/// Étapes restantes de la mise en route, avec la progression. Affichée dans le
/// menu latéral et en haut de l'onglet Ma boutique ; rien quand tout est fait.
class PartnerSetupCard extends StatelessWidget {
  const PartnerSetupCard({
    super.key,
    required this.steps,
    required this.onOpen,
    this.onShowAllTabs,
    this.margin = const EdgeInsets.fromLTRB(12, 12, 12, 4),
  });

  final List<PartnerSetupStep> steps;
  final ValueChanged<PartnerSetupStep> onOpen;
  final VoidCallback? onShowAllTabs;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final done = steps.where((s) => s.done).length;
    final todo = steps.where((s) => !s.done).toList();
    if (todo.isEmpty) return const SizedBox.shrink();
    final next = todo.first;
    return Card(
      margin: margin,
      elevation: 0,
      color: scheme.secondaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.rocket_launch_outlined, size: 20, color: scheme.onSecondaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Mise en route',
                    style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
                Text(
                  '$done / ${steps.length}',
                  style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSecondaryContainer),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: done / steps.length,
                minHeight: 6,
                backgroundColor: scheme.surface.withValues(alpha: 0.5),
              ),
            ),
            const SizedBox(height: 4),
            for (final step in todo)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                minLeadingWidth: 24,
                leading: Icon(
                  step == next ? Icons.arrow_forward_rounded : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: scheme.onSecondaryContainer,
                ),
                title: Text(
                  step.label,
                  style: TextStyle(
                    color: scheme.onSecondaryContainer,
                    fontWeight: step == next ? FontWeight.w600 : null,
                  ),
                ),
                onTap: () => onOpen(step),
              ),
            if (onShowAllTabs != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onShowAllTabs,
                  style: TextButton.styleFrom(foregroundColor: scheme.onSecondaryContainer),
                  child: const Text('Afficher tous les onglets'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─── Éléments ─────────────────────────────────────────────────────────────────

/// Résumé de l'abonnement, visible du seul propriétaire
class _SubscriptionItem extends StatelessWidget {
  const _SubscriptionItem({required this.subscription, required this.onTap});

  final PartnerSubscription? subscription;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final sub = subscription;
    final status = PartnerSubscription.effectiveStatus(sub);
    final days = sub?.daysRemaining();
    final end = sub?.endsAt?.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final until = end == null ? '' : ' jusqu’au ${two(end.day)}/${two(end.month)}/${end.year}';
    final summary = switch (status) {
      SubscriptionStatus.trial => days == null ? 'Essai gratuit' : 'Essai gratuit — $days j restant${days > 1 ? 's' : ''}',
      SubscriptionStatus.active => 'Actif$until',
      SubscriptionStatus.expired => 'Expiré',
      SubscriptionStatus.none => 'Aucun abonnement',
    };
    final subtitle = onTap == null ? '$summary · à gérer depuis ordinateur' : summary;
    return DrawerItem(
      icon: Icons.workspace_premium_outlined,
      label: 'Abonnement',
      subtitle: subtitle,
      onTap: onTap,
    );
  }
}
