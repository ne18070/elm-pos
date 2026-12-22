import 'dart:async';

import 'package:flutter/material.dart';

import '../config.dart';
import '../data/client_account.dart';
import '../partner/partner_session.dart';
import '../services/app_rating.dart';
import 'drawer_items.dart';
import 'update_banner.dart';
import 'open_external.dart';

/// Menu latéral du client, sur le modèle de celui de l'espace partenaire :
/// en-tête du compte, groupes Compte / Paramètres / Aide, déconnexion de ce
/// téléphone toujours visible en bas (si un compte est connecté).
class ClientDrawer extends StatefulWidget {
  const ClientDrawer({
    super.key,
    required this.onOpenTracking,
    required this.onOpenLink,
    required this.onOpenAccount,
    required this.onOpenPartner,
    required this.onNotifications,
    required this.onBlocked,
    required this.onContact,
    required this.onTerms,
    required this.onSignOut,
    this.mySpaceCount = 0,
  });

  final VoidCallback onOpenTracking;

  /// Commandes et services en cours : nombre sur « Mon espace »
  final int mySpaceCount;

  /// Coller un lien de boutique reçu (WhatsApp, SMS) — rare, donc ici et pas dans l'accueil
  final VoidCallback onOpenLink;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenPartner;
  final VoidCallback onNotifications;
  final VoidCallback onBlocked;
  final VoidCallback onContact;
  final VoidCallback onTerms;
  final VoidCallback onSignOut;

  @override
  State<ClientDrawer> createState() => _ClientDrawerState();
}

class _ClientDrawerState extends State<ClientDrawer> {
  final _account = ClientAccount.instance;

  /// Numéro vérifié ? Lu à chaque ouverture du menu ; null = inconnu (réseau,
  /// serveur ancien) : rien n'est affiché plutôt qu'un faux « non vérifié »
  Future<PhoneStatus?>? _phoneStatus;

  /// Espace partenaire connecté sur ce téléphone (gérant, livreur…) : exclusif du
  /// compte client pour une nouvelle session — on ne propose donc pas d'en créer un
  bool _partnerConnected = false;

  /// ... et empêche le compte client (pas pour un livreur : exception, cf. PartnerSession)
  bool _partnerBlocks = false;

  /// Installée par Google Play ou l'App Store : « Noter l'application » (pas avec
  /// l'APK du site, dont la fiche Play n'est pas notable)
  bool _storeInstall = false;

  @override
  void initState() {
    super.initState();
    _loadPhoneStatus();
    PartnerSession.hasSavedSession().then((connected) {
      if (mounted && connected != _partnerConnected) setState(() => _partnerConnected = connected);
    });
    PartnerSession.blocksClientAccount().then((blocks) {
      if (mounted && blocks != _partnerBlocks) setState(() => _partnerBlocks = blocks);
    });
    AppRating.isStoreInstall().then((store) {
      if (mounted && store != _storeInstall) setState(() => _storeInstall = store);
    });
  }

  void _loadPhoneStatus() {
    _phoneStatus = _account.hasAccount
        ? _account.phoneStatus().then<PhoneStatus?>((s) => s, onError: (_) => null)
        : null;
  }

  /// Ferme le tiroir, puis lance l'action (sinon une page poussée s'ouvrirait
  /// sous le tiroir encore visible)
  VoidCallback _closeThen(VoidCallback action) => () {
        Navigator.of(context).pop();
        action();
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _account,
      builder: (context, _) {
        final profile = _account.profile;
        if (profile == null) _phoneStatus = null;
        return Drawer(
          child: SafeArea(
            child: Column(
              children: [
                _Header(
                  profile: profile,
                  phoneStatus: _phoneStatus,
                  partnerConnected: _partnerBlocks,
                  onOpenAccount: _closeThen(widget.onOpenAccount),
                  onOpenPartner: _closeThen(widget.onOpenPartner),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 8),
                    children: [
                      const UpdateBanner(),

                      // ── Compte ──
                      const DrawerGroupTitle('Compte'),
                      DrawerItem(
                        icon: Icons.receipt_long_outlined,
                        label: 'Mon espace',
                        subtitle: 'Commandes, services, fidélité',
                        badge: widget.mySpaceCount,
                        onTap: _closeThen(widget.onOpenTracking),
                      ),
                      DrawerItem(
                        icon: Icons.link_rounded,
                        label: 'Ouvrir un lien de boutique',
                        subtitle: 'Reçu par WhatsApp ou SMS',
                        onTap: _closeThen(widget.onOpenLink),
                      ),
                      DrawerItem(
                        icon: Icons.account_circle_outlined,
                        label: 'Mon compte client',
                        subtitle: profile != null
                            ? 'Numéro, téléphones, sécurité'
                            : _partnerBlocks
                                ? 'Indisponible : espace partenaire connecté'
                                : 'Créer mon compte',
                        onTap: _closeThen(widget.onOpenAccount),
                      ),
                      DrawerItem(
                        icon: Icons.storefront_outlined,
                        label: 'Espace partenaire',
                        // Exclusif du compte client sur un même téléphone : l'écran
                        // explique pourquoi et comment se déconnecter
                        subtitle: _partnerConnected
                            ? 'Connecté sur ce téléphone'
                            : profile == null
                                ? 'Gérer ma boutique'
                                : 'Livreurs : connexion par numéro',
                        onTap: _closeThen(widget.onOpenPartner),
                      ),

                      // ── Paramètres ──
                      const DrawerGroupTitle('Paramètres'),
                      DrawerItem(
                        icon: Icons.notifications_outlined,
                        label: 'Notifications',
                        subtitle: 'Vérifier et tester sur ce téléphone',
                        onTap: _closeThen(widget.onNotifications),
                      ),
                      DrawerItem(
                        icon: Icons.block_outlined,
                        label: 'Boutiques bloquées',
                        onTap: _closeThen(widget.onBlocked),
                      ),

                      // ── Aide ──
                      const DrawerGroupTitle('Aide'),
                      DrawerItem(
                        icon: Icons.support_agent_outlined,
                        label: 'Nous contacter',
                        onTap: _closeThen(widget.onContact),
                      ),
                      if (_storeInstall)
                        DrawerItem(
                          icon: Icons.star_outline_rounded,
                          label: 'Noter l’application',
                          subtitle: 'Votre avis aide d’autres clients à nous trouver',
                          onTap: _closeThen(() => unawaited(AppRating.openStore())),
                        ),
                      DrawerItem(
                        icon: Icons.description_outlined,
                        label: 'Conditions d’utilisation',
                        onTap: _closeThen(widget.onTerms),
                      ),
                      DrawerItem(
                        icon: Icons.privacy_tip_outlined,
                        label: 'Confidentialité',
                        onTap: () => openExternal(context, Uri.parse(AppConfig.privacyUrl)),
                      ),
                      const AppVersionLabel(),
                    ],
                  ),
                ),

                // ── Bas du menu, toujours visible ──
                if (profile != null) ...[
                  const Divider(height: 1),
                  DrawerItem(
                    icon: Icons.logout_rounded,
                    label: 'Se déconnecter de ce téléphone',
                    color: scheme.error,
                    onTap: _closeThen(widget.onSignOut),
                  ),
                  const SizedBox(height: 4),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.profile,
    required this.phoneStatus,
    required this.partnerConnected,
    required this.onOpenAccount,
    required this.onOpenPartner,
  });

  final ClientProfile? profile;
  final Future<PhoneStatus?>? phoneStatus;
  final bool partnerConnected;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenPartner;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final p = profile;
    final onHeader = scheme.onPrimaryContainer;
    // Espace partenaire connecté, sans compte client : pas d'invitation à en créer un
    final partnerOnly = p == null && partnerConnected;
    return Material(
      color: scheme.primaryContainer,
      child: InkWell(
        onTap: partnerOnly ? onOpenPartner : onOpenAccount,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(20, 20, 16, 16),
          child: partnerOnly
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                      child: const Icon(Icons.storefront_outlined, size: 30),
                    ),
                    const SizedBox(height: 12),
                    Text('Espace partenaire connecté', style: theme.textTheme.titleMedium?.copyWith(color: onHeader)),
                    const SizedBox(height: 2),
                    Text(
                      'Ce téléphone sert à votre activité (boutique, livraisons). '
                      'Vous pouvez toujours parcourir les boutiques.',
                      style: theme.textTheme.bodySmall?.copyWith(color: onHeader.withValues(alpha: 0.8)),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: onOpenPartner, child: const Text('Ouvrir mon espace')),
                  ],
                )
              : p == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                      child: const Icon(Icons.person_outline_rounded, size: 30),
                    ),
                    const SizedBox(height: 12),
                    Text('Bienvenue', style: theme.textTheme.titleMedium?.copyWith(color: onHeader)),
                    const SizedBox(height: 2),
                    Text(
                      'Créez votre compte client pour commander et suivre vos commandes et services.',
                      style: theme.textTheme.bodySmall?.copyWith(color: onHeader.withValues(alpha: 0.8)),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: onOpenAccount, child: const Text('Créer mon compte client')),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                      child: Text(
                        drawerInitials(p.name),
                        style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimary),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      p.name.trim().isEmpty ? 'Mon compte' : p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(color: onHeader),
                    ),
                    if (p.phone.trim().isNotEmpty)
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              p.phone,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(color: onHeader.withValues(alpha: 0.8)),
                            ),
                          ),
                          const SizedBox(width: 6),
                          FutureBuilder<PhoneStatus?>(
                            future: phoneStatus,
                            builder: (context, snap) => _VerifiedMark(status: snap.data, color: onHeader),
                          ),
                        ],
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// « Vérifié » / « À vérifier » à côté du numéro ; rien tant que c'est inconnu
class _VerifiedMark extends StatelessWidget {
  const _VerifiedMark({required this.status, required this.color});

  final PhoneStatus? status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final s = status;
    if (s == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final ok = s.verified && s.valid;
    final style = Theme.of(context).textTheme.labelSmall;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          ok ? Icons.verified_rounded : Icons.error_outline_rounded,
          size: 14,
          color: ok ? color : scheme.error,
        ),
        const SizedBox(width: 3),
        Text(ok ? 'Vérifié' : 'À vérifier', style: style?.copyWith(color: ok ? color : scheme.error)),
      ],
    );
  }
}
