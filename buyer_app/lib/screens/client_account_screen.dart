import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:passkeys/types.dart' hide TimeoutException;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../services/analytics.dart';
import '../services/push_service.dart';
import '../widgets/form_feedback.dart';
import '../widgets/busy_dialog.dart';
import '../widgets/common.dart';
import '../utils/format.dart';
import '../widgets/phone_field.dart';
import 'boutique_screen.dart';
import 'join_account_screen.dart';
import '../partner/partner_screen.dart';
import '../partner/partner_session.dart';
import 'service_screen.dart';
import 'sms_code_screen.dart';

/// « Mon compte client » : le client crée son compte (nom + numéro) et vérifie
/// son numéro par SMS / WhatsApp. Chaque boutique est liée dès sa première
/// commande (migration 202) : ses commandes, achats et services arrivent alors
/// dans « Mon espace », sans lien. Plus de QR à scanner ni de code boutique.
class ClientAccountScreen extends StatefulWidget {
  const ClientAccountScreen({super.key, required this.store, this.repository, this.signOutOnOpen = false});

  final LocalStore store;

  /// Ouvert depuis « Se déconnecter de ce téléphone » du menu latéral : la
  /// confirmation s'affiche dès que l'état du compte (téléphones, code de
  /// secours, clés, numéro vérifié) est lu, pour un avertissement exact
  final bool signOutOnOpen;

  /// Pour ouvrir une boutique liée ; sans lui, les boutiques ne sont pas cliquables
  final BoutiqueRepository? repository;

  @override
  State<ClientAccountScreen> createState() => _ClientAccountScreenState();
}

class _ClientAccountScreenState extends State<ClientAccountScreen> with WidgetsBindingObserver {
  final _account = ClientAccount.instance;

  List<ClientLink>? _links;

  /// Compte global (migration 199) ; null = inconnu (serveur plus ancien) :
  /// les options de sécurité du compte ne sont pas proposées
  bool? _hasRecoveryCode;
  int? _deviceCount;

  /// Clés d'accès du compte (migration 200) ; null = pas encore chargées
  List<ClientPasskey>? _passkeys;

  /// Ce téléphone sait créer une clé d'accès
  bool _passkeysSupported = false;

  /// Numéro vérifié par SMS (migration 201) ; null = inconnu / serveur ancien
  PhoneStatus? _phoneStatus;

  /// Un AUTRE téléphone récupère ce compte par SMS (SIM détournée ?)
  PendingRecovery? _pendingRecovery;
  bool _cancellingRecovery = false;
  bool _addingPasskey = false;
  bool _editing = false;
  bool _saving = false;
  String? _saveError;

  /// Sondage des liaisons (boutique liée par une commande) : non
  /// null = écran démarré
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _account.addListener(_onAccountChanged);
    if (_account.hasAccount) {
      _start();
      if (widget.signOutOnOpen) {
        _initialLoad?.then((_) {
          if (mounted && _account.hasAccount) _signOut();
        });
      }
    }
    PartnerSession.blocksClientAccount().then((connected) {
      if (mounted && connected != _partnerConnected) setState(() => _partnerConnected = connected);
    });
  }

  /// Espace partenaire connecté sur ce téléphone : pas de compte client à créer
  /// ni à reprendre (un compte déjà là reste visible, pour pouvoir le déconnecter)
  bool _partnerConnected = false;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _account.removeListener(_onAccountChanged);
    _stop();
    super.dispose();
  }

  /// Compte perdu pendant que l'écran est ouvert (déconnecté par le serveur :
  /// récupération sur un autre téléphone, compte supprimé ailleurs) : retour au
  /// formulaire, avec l'avis de déconnexion
  void _onAccountChanged() {
    if (!mounted) return;
    if (!_account.hasAccount && _poll != null) {
      _stop();
      _links = null;
      _hasRecoveryCode = null;
      _deviceCount = null;
      _passkeys = null;
      _phoneStatus = null;
      _pendingRecovery = null;
      _editing = false;
    }
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_account.hasAccount || _editing) return;
    if (state == AppLifecycleState.resumed) {
      _start();
    } else if (state == AppLifecycleState.paused) {
      _stop();
    }
  }

  Future<void> _loadPasskeys() async {
    final supported = await _account.passkeysAvailable();
    try {
      final list = await _account.passkeys();
      if (mounted) {
        setState(() {
          _passkeys = list;
          _passkeysSupported = supported;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _passkeysSupported = supported);
    }
  }

  Future<void> _addPasskey() async {
    setState(() => _addingPasskey = true);
    try {
      final now = DateTime.now();
      final phone = defaultTargetPlatform == TargetPlatform.iOS ? 'iPhone' : 'Android';
      final created = await _account.addPasskey(
        '$phone · ${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}',
      );
      if (!mounted) return;
      setState(() => _passkeys = [created, ...?_passkeys]);
      _toast(created.backedUp
          ? 'Clé d’accès créée. Sur un nouveau téléphone connecté au même compte Google ou Apple, '
              'touchez « J’ai déjà un compte › Utiliser ma clé d’accès ».'
          : 'Clé d’accès créée sur ce téléphone seulement : gardez aussi un code de secours.');
    } on PasskeyAuthCancelledException {
      // Fermé par le client
    } on ExcludeCredentialsCanNotBeRegisteredException {
      _toast('Ce téléphone a déjà une clé d’accès pour votre compte.');
    } on MissingGoogleSignInException {
      _toast('Connectez votre compte Google au téléphone, puis réessayez.');
    } on ClientCodeException catch (e) {
      _toast(e.message);
    } on AuthenticatorException {
      _toast('Clé d’accès indisponible sur ce téléphone. Gardez votre code de secours.');
    } catch (_) {
      _toast('Création impossible. Vérifiez votre connexion et réessayez.');
    } finally {
      if (mounted) setState(() => _addingPasskey = false);
    }
  }

  Future<void> _deletePasskey(ClientPasskey passkey) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Supprimer cette clé d’accès ?'),
        content: const Text(
          'Elle ne permettra plus de retrouver votre compte. Vous pouvez aussi la retirer du gestionnaire '
          'de mots de passe du téléphone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Supprimer')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _account.deletePasskey(passkey.id);
      if (mounted) setState(() => _passkeys = _passkeys?.where((p) => p.id != passkey.id).toList());
    } on ClientCodeException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Suppression impossible. Vérifiez votre connexion.');
    }
  }

  /// Numéro vérifié et récupération en attente : à chaque retour sur l'écran
  /// (l'alerte push « Ce n'est pas moi » ouvre /mon-compte)
  Future<void> _loadSecurity() async {
    try {
      final results = await Future.wait([_account.phoneStatus(), _account.pendingRecovery()]);
      if (!mounted) return;
      setState(() {
        _phoneStatus = results[0] as PhoneStatus?;
        _pendingRecovery = results[1] as PendingRecovery?;
      });
    } catch (_) {
      // Réseau : relu au prochain retour sur l'écran
    }
  }

  Future<void> _verifyPhone() async {
    final profile = _account.profile;
    if (profile == null) return;
    final result = await Navigator.of(context).push<PhoneVerifyResult>(
      MaterialPageRoute(
        builder: (_) => SmsCodeScreen<PhoneVerifyResult>(
          title: 'Vérifier mon numéro',
          phone: profile.phone,
          intro: 'Un code est envoyé par SMS au ${profile.phone}. Une fois vérifié, ce numéro vous permet de '
              'retrouver votre compte si vous perdez ce téléphone (pendant 6 mois, puis à reconfirmer).',
          onCode: (_, code) => verifyAccountPhone(code),
        ),
      ),
    );
    if (!mounted) return;
    if (result == PhoneVerifyResult.inUse) {
      // « J'ai déjà un compte » n'est proposé qu'à un téléphone sans compte :
      // ouvert d'ici, ce compte (seul sur ce téléphone) rejoint l'autre
      if (await confirmJoinPhoneInUse(context, profile.phone) && mounted) await _openJoin();
      return;
    }
    if (result != PhoneVerifyResult.verified) return;
    _toast('Numéro vérifié.');
    unawaited(_loadSecurity());
  }

  Future<void> _cancelRecovery() async {
    setState(() => _cancellingRecovery = true);
    try {
      await _account.cancelRecovery();
      if (!mounted) return;
      setState(() => _pendingRecovery = null);
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Récupération bloquée'),
          content: const Text(
            'L’autre téléphone n’aura pas accès à votre compte, et la récupération par SMS est bloquée 7 jours.\n\n'
            'Quelqu’un a reçu un SMS envoyé à votre numéro : si votre téléphone n’a plus de réseau, votre carte '
            'SIM a peut-être été détournée. Contactez tout de suite votre opérateur (Orange, Free, Expresso…) '
            'pour la bloquer, et méfiez-vous de vos comptes Mobile Money.',
          ),
          actions: [FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Compris'))],
        ),
      );
      unawaited(_loadSecurity());
    } catch (_) {
      _toast('Annulation impossible. Vérifiez votre connexion et réessayez VITE.');
    } finally {
      if (mounted) setState(() => _cancellingRecovery = false);
    }
  }

  static String _duration(Duration d) {
    if (d.inHours >= 48) return '${(d.inHours / 24).ceil()} jours';
    if (d.inMinutes >= 60) return '${d.inHours} h';
    return '${d.inMinutes.clamp(1, 59)} min';
  }

  /// Premier chargement de l'état du compte (pour [ClientAccountScreen.signOutOnOpen])
  Future<void>? _initialLoad;

  void _start() {
    _stop();
    _initialLoad = Future.wait([
      _refreshLinks(),
      _loadSecurity(),
      if (_passkeys == null) _loadPasskeys(),
    ]);
    // Liaison créée côté serveur (première commande) : on la
    // voit arriver ici
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _checkNewLink());
  }

  void _stop() {
    _poll?.cancel();
    _poll = null;
  }

  bool _checkingLink = false;

  /// Sondage léger (identifiants seulement) ; l'aperçu complet n'est rechargé
  /// que lorsqu'une liaison apparaît ou disparaît.
  /// Un seul appel à la fois : sur un réseau lent, l'aperçu complet peut durer
  /// plus que l'intervalle de sondage.
  Future<void> _checkNewLink() async {
    if (_checkingLink) return;
    _checkingLink = true;
    final known = _links;
    try {
      if (known == null) {
        await _refreshLinks();
        return;
      }
      final ids = await _account.linkIds();
      final current = known.map((l) => l.id).toSet();
      if (ids.length != current.length || !ids.every(current.contains)) {
        await _refreshLinks(announce: true);
      }
    } catch (_) {
      // Réseau : on réessaie au prochain passage
    } finally {
      _checkingLink = false;
    }
  }

  Future<void> _refreshLinks({bool announce = false}) async {
    try {
      final overview = await _account.overview();
      if (!mounted) return;
      final before = _links?.map((l) => l.id).toSet();
      final added = before == null ? <ClientLink>[] : overview.links.where((l) => !before.contains(l.id)).toList();
      setState(() {
        _links = overview.links;
        _hasRecoveryCode = overview.hasRecoveryCode;
        _deviceCount = overview.deviceCount;
      });
      if (announce && added.isNotEmpty) {
        _toast('App liée à ${added.first.businessName}. Vos achats et services arrivent dans « Mon espace ».');
      }
    } catch (_) {
      // Réseau : on réessaie au prochain passage
    }
  }

  Future<void> _save(String name, String phone) async {
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      // Permission de notification demandée ici : c'est tout l'intérêt du compte
      final push = PushService.instance;
      final token = await push.deviceToken();
      final unlinked =
          await _account.register(name, phone, fcmToken: token, platform: token == null ? null : push.platform);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _editing = false;
        if (unlinked > 0) _links = null;
      });
      if (unlinked > 0) {
        _toast('Numéro modifié : vos boutiques ont été déliées. Vérifiez le nouveau numéro : elles seront liées à nouveau à votre prochaine commande.');
      } else if (token == null) {
        _toast(push.unavailableReason ??
            'Notifications désactivées : activez-les dans les réglages du téléphone pour être prévenu.');
      }
      _start();
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = e.message;
        });
      }
    } on ClientCodeException catch (e) {
      // Téléphone déconnecté de son compte entre-temps : l'avis s'affiche en
      // haut du formulaire (vide), pas besoin de répéter le message
      if (mounted) {
        setState(() {
          _saving = false;
          _editing = false;
          _saveError = _account.wasDisconnected ? null : e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = 'Enregistrement impossible. Vérifiez votre connexion et réessayez.';
        });
      }
    }
  }

  Future<void> _unlink(ClientLink link) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Délier ${link.businessName} ?'),
        content: const Text(
          'Vous ne verrez plus dans l’app vos achats sur place chez elle ni l’avancement de vos services. '
          'Ce lien ne sera pas recréé, même si vous y commandez à nouveau.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Délier')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _account.unlink(link.id);
      if (mounted) setState(() => _links = _links?.where((l) => l.id != link.id).toList());
    } catch (_) {
      _toast('Impossible de délier la boutique. Vérifiez votre connexion.');
    }
  }

  /// « J'ai déjà un compte » : ce téléphone rejoint un compte existant
  Future<void> _openJoin() async {
    final joined = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const JoinAccountScreen()),
    );
    if (joined != true || !mounted) return;
    setState(() {
      _editing = false;
      _links = null;
    });
    if (_account.lastJoinSignedOutSmsDevices) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Compte repris'),
          content: const Text(
            'Votre compte avait été récupéré par SMS sur un autre téléphone. Ce téléphone-là est déconnecté et '
            'la récupération par SMS est bloquée 30 jours.\n\nVotre carte SIM a peut-être été détournée : '
            'contactez votre opérateur, puis vérifiez à nouveau votre numéro ici.',
          ),
          actions: [FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Compris'))],
        ),
      );
    } else {
      _toast('Compte retrouvé : vos boutiques et « Mon espace » sont sur ce téléphone.');
    }
    if (mounted) _start();
  }

  /// Code de secours : le seul moyen de retrouver le compte si ce téléphone est
  /// perdu. Affiché une fois, à noter.
  Future<void> _showRecoveryCode() async {
    if (_hasRecoveryCode == true) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Nouveau code de secours ?'),
          content: const Text('Votre code actuel ne marchera plus. Notez bien le nouveau.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
            TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Nouveau code')),
          ],
        ),
      );
      if (replace != true || !mounted) return;
    }
    final String code;
    try {
      code = await _account.recoveryCode();
    } on ClientCodeException catch (e) {
      _toast(e.message);
      return;
    } catch (_) {
      _toast('Code indisponible. Vérifiez votre connexion.');
      return;
    }
    if (!mounted) return;
    setState(() => _hasRecoveryCode = true);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _CodeDialog(
        title: 'Votre code de secours',
        code: code,
        explanation: 'Notez-le sur papier et gardez-le. Si vous perdez ce téléphone, il vous permet de '
            'retrouver votre compte sur un autre. Ne le donnez à personne.',
        confirmLabel: 'Je l’ai noté',
      ),
    );
  }

  /// Code de transfert à saisir sur le nouveau téléphone
  Future<void> _showTransferCode() async {
    final PairingCode code;
    try {
      code = await _account.transferCode();
    } on ClientCodeException catch (e) {
      _toast(e.message);
      return;
    } catch (_) {
      _toast('Code indisponible. Vérifiez votre connexion.');
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => _CodeDialog(
        title: 'Ajouter un téléphone',
        code: code.display,
        explanation: 'Sur le nouveau téléphone, ouvrez « Mon compte client › J’ai déjà un compte » et saisissez '
            'ce code. Valable 10 minutes, une seule fois. Ne le donnez à personne.',
        confirmLabel: 'Fermer',
      ),
    );
    // Le nouveau téléphone a peut-être déjà rejoint le compte
    unawaited(_refreshLinks());
  }

  Future<void> _signOut() async {
    final lastPhone = (_deviceCount ?? 1) <= 1;
    final hasPasskey = _passkeys?.isNotEmpty ?? false;
    // Même règle que client_app_sign_out : seule une vérification SMS ENCORE
    // valable (moins de 180 jours) permet de retrouver le compte
    final hasPhone = _phoneStatus?.valid ?? false;
    final willDelete = lastPhone && _hasRecoveryCode == false && !hasPasskey && !hasPhone;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Se déconnecter de ce téléphone ?'),
        content: Text(
          willDelete
              ? 'Ce téléphone est le seul de votre compte et rien ne permettrait de le retrouver '
                  '${(_phoneStatus?.verified ?? false) ? '(votre numéro n’a pas été reconfirmé par SMS depuis plus de 6 mois) ' : ''}'
                  ': votre compte serait supprimé. Créez d’abord un code de secours pour pouvoir le retrouver.'
              : 'Vos commandes, suivis et coordonnées sont effacés de ce téléphone, qui ne reçoit plus de '
                  'notifications. Tout revient quand vous vous reconnectez '
                  '${!lastPhone ? 'avec un code de votre autre téléphone' : _ways(hasPasskey, _hasRecoveryCode == true, hasPhone)}.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Annuler')),
          if (willDelete)
            TextButton(
              onPressed: () => Navigator.of(context).pop('recovery'),
              child: const Text('Créer un code de secours'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('signout'),
            style: willDelete ? TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error) : null,
            child: Text(willDelete ? 'Supprimer et déconnecter' : 'Se déconnecter'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'recovery') return _showRecoveryCode();
    if (choice != 'signout') return;
    _stop();
    try {
      final deleted = await runWithBusyDialog(context, 'Déconnexion…', _account.signOut);
      if (!mounted) return;
      _toast(deleted ? 'Compte client supprimé.' : 'Déconnecté de ce téléphone.');
      Navigator.of(context).pop();
    } catch (_) {
      _toast('Déconnexion impossible. Vérifiez votre connexion et réessayez.');
      if (mounted && _account.hasAccount) _start();
    }
  }

  /// « avec votre clé d'accès, votre code de secours ou par SMS »
  static String _ways(bool passkey, bool recovery, bool phone) {
    final ways = [
      if (passkey) 'votre clé d’accès',
      if (recovery) 'votre code de secours',
      if (phone) 'un code SMS (après un délai de sécurité)',
    ];
    // État du compte inconnu (serveur ancien, réseau) : on ne promet rien de précis
    if (ways.isEmpty) return 'avec votre code de secours ou votre clé d’accès, si vous en avez créé';
    if (ways.length == 1) return 'avec ${ways.first}';
    return 'avec ${ways.sublist(0, ways.length - 1).join(', ')} ou ${ways.last}';
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Supprimer mon compte client ?'),
        content: const Text(
          'Votre nom, votre numéro, vos boutiques liées et « Mon espace » sont effacés, sur tous vos '
          'téléphones. Les boutiques gardent seulement leurs propres tickets et vos demandes déjà enregistrées.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _stop();
    try {
      await runWithBusyDialog(context, 'Suppression du compte…', _account.deleteAccount);
      if (!mounted) return;
      _toast('Compte client supprimé.');
      Navigator.of(context).pop();
    } on ClientCodeException catch (e) {
      _toast(e.message);
      if (mounted && _account.hasAccount) _start();
    } on PostgrestException catch (e) {
      // Compte récupéré par SMS il y a moins de 14 jours : suppression bloquée
      _toast(e.hint == 'under_watch' ? e.message : 'Suppression impossible. Vérifiez votre connexion et réessayez.');
      if (mounted && _account.hasAccount) _start();
    } catch (_) {
      _toast('Suppression impossible. Vérifiez votre connexion et réessayez.');
      if (mounted && _account.hasAccount) _start();
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 5)));
  }

  Future<void> _startEditing() async {
    _stop();
    setState(() {
      _editing = true;
      _saveError = null;
    });
  }

  /// Boutique liée : ses produits ou ses prestations, au choix
  Future<void> _openLinked(ClientLink link) async {
    final repository = widget.repository!;
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(link.businessName, style: const TextStyle(fontWeight: FontWeight.w700))),
            ListTile(
              leading: const Icon(Icons.shopping_bag_outlined),
              title: const Text('Voir les produits'),
              onTap: () => Navigator.of(context).pop('boutique'),
            ),
            ListTile(
              leading: const Icon(Icons.build_outlined),
              title: const Text('Demander un service'),
              onTap: () => Navigator.of(context).pop('service'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => kind == 'service'
            ? ServiceScreen(businessId: link.businessId!, repository: repository, store: widget.store)
            : BoutiqueScreen(boutiqueId: link.businessId!, repository: repository, store: widget.store),
      ),
    );
  }

  /// Numéro vérifié par SMS : moyen de retrouver le compte, à reconfirmer
  /// tous les 6 mois (un numéro inactif peut être réattribué par l'opérateur)
  Widget _phoneTile(ColorScheme scheme) {
    final status = _phoneStatus!;
    final (String title, String subtitle, bool attention) = !status.verified
        ? ('Vérifier mon numéro', 'Par SMS : pour retrouver votre compte si vous perdez ce téléphone', false)
        : !status.valid
            ? ('Reconfirmer mon numéro', 'Vérification de plus de 6 mois : elle ne permet plus de retrouver le compte', true)
            : status.renewDue
                ? ('Reconfirmer mon numéro', 'Bientôt 6 mois : reconfirmez-le pour garder la récupération par SMS', true)
                : (
                    'Numéro vérifié',
                    status.smsBlocked
                        ? 'Récupération par SMS bloquée pour l’instant (refusée récemment)'
                        : 'Permet de retrouver votre compte par SMS',
                    false
                  );
    return ListTile(
      leading: Icon(
        status.valid && !status.renewDue ? Icons.verified_rounded : Icons.sms_outlined,
        color: attention ? scheme.error : (status.valid ? scheme.primary : null),
      ),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: status.valid && !status.renewDue ? null : _verifyPhone,
    );
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.clientAccount);
    final profile = _account.profile;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mon compte client'),
        leading: _editing && profile != null
            ? IconButton(
                tooltip: 'Annuler',
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  setState(() => _editing = false);
                  _start();
                },
              )
            : null,
      ),
      body: profile == null && _partnerConnected
          ? const _PartnerConnectedView()
          : profile == null || _editing
          ? FutureBuilder<CustomerDetails?>(
              future: widget.store.customerDetails(),
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                return _ProfileForm(
                  isNew: profile == null,
                  initialName: profile?.name ?? snapshot.data?.name ?? '',
                  initialPhone: profile?.phone ?? snapshot.data?.phone ?? '',
                  busy: _saving,
                  error: _saveError,
                  onSubmit: _save,
                  onJoin: profile == null ? _openJoin : null,
                  disconnected: profile == null && _account.wasDisconnected,
                  onDismissDisconnected: _account.dismissDisconnected,
                );
              },
            )
          : _buildCode(profile),
    );
  }

  Widget _buildCode(ClientProfile profile) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final links = _links;

    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([_refreshLinks(), _loadSecurity()]);
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          if (_pendingRecovery != null) ...[
            _RecoveryAlertCard(
              pending: _pendingRecovery!,
              busy: _cancellingRecovery,
              duration: _duration,
              onCancel: _cancelRecovery,
            ),
            const SizedBox(height: 16),
          ],
          if (_phoneStatus != null && _phoneStatus!.watch > Duration.zero) ...[
            Card(
              color: scheme.secondaryContainer,
              child: ListTile(
                leading: Icon(Icons.verified_user_outlined, color: scheme.onSecondaryContainer),
                title: Text('Compte récupéré par SMS',
                    style: TextStyle(color: scheme.onSecondaryContainer, fontWeight: FontWeight.w700)),
                subtitle: Text(
                  'Par sécurité, pendant encore ${_duration(_phoneStatus!.watch)} : pas de changement de numéro, '
                  'de code de secours ni de clé d’accès.',
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          // Le risque le plus grave (perdre le téléphone = perdre le compte) : en tête,
          // pas sous la liste des boutiques
          if (_hasRecoveryCode == false && (_passkeys?.isEmpty ?? true)) ...[
            Card(
              color: scheme.tertiaryContainer,
              child: ListTile(
                leading: Icon(Icons.key_rounded, color: scheme.onTertiaryContainer),
                title: Text('Créez un code de secours',
                    style: TextStyle(color: scheme.onTertiaryContainer, fontWeight: FontWeight.w700)),
                subtitle: Text(
                  'Sans lui, perdre ce téléphone, c’est perdre votre compte.',
                  style: TextStyle(color: scheme.onTertiaryContainer),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: scheme.onTertiaryContainer),
                onTap: _showRecoveryCode,
              ),
            ),
            const SizedBox(height: 16),
          ],
          Text(
            'Vos boutiques sont liées automatiquement dès votre première commande avec votre numéro vérifié : '
            'vos achats, commandes, réparations et services chez elles arrivent dans « Mon espace ».',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_outline_rounded),
              title: Text(profile.name),
              subtitle: Text(profile.phone),
              trailing: TextButton(onPressed: _startEditing, child: const Text('Modifier')),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            color: scheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.shield_outlined, color: scheme.onSecondaryContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'ELM ne vous envoie jamais de lien et ne vous demande jamais votre code SMS. '
                      'Un message avec un lien « ELM » est une arnaque.',
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSecondaryContainer),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          const SectionTitle('Boutiques liées'),
          if (links == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (links.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Aucune boutique pour l’instant. Une boutique est liée dès votre première commande avec votre '
                'numéro vérifié.',
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            )
          else
            for (final link in links)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 12, right: 4),
                  leading: BoutiqueLogo(url: link.logoUrl, size: 40),
                  title: Text(link.businessName),
                  subtitle: const Text('Achats, commandes et services'),
                  onTap: widget.repository == null || link.businessId == null ? null : () => _openLinked(link),
                  trailing: IconButton(
                    tooltip: 'Délier',
                    icon: const Icon(Icons.link_off_rounded),
                    onPressed: () => _unlink(link),
                  ),
                ),
              ),
          if (_hasRecoveryCode != null) ...[
            const SizedBox(height: 20),
            const SectionTitle('Mon compte'),
            Card(
              child: Column(
                children: [
                  if (_phoneStatus != null) _phoneTile(scheme),
                  ListTile(
                    leading: const Icon(Icons.phone_android_rounded),
                    title: const Text('Ajouter un téléphone'),
                    subtitle: Text(_deviceCount != null && _deviceCount! > 1
                        ? '$_deviceCount téléphones connectés'
                        : 'Nouveau téléphone : retrouvez tout dessus'),
                    onTap: _showTransferCode,
                  ),
                  // Sans code ni clé, la carte d'alerte au-dessus le propose déjà
                  if (_hasRecoveryCode == true || (_passkeys?.isNotEmpty ?? false))
                    ListTile(
                      leading: const Icon(Icons.key_rounded),
                      title: const Text('Code de secours'),
                      subtitle: Text(_hasRecoveryCode == true ? 'Perdu ? Créez-en un nouveau' : 'À noter sur papier'),
                      onTap: _showRecoveryCode,
                    ),
                  // Clés d'accès : option, seulement sur un téléphone qui sait les créer
                  for (final passkey in _passkeys ?? const <ClientPasskey>[])
                    ListTile(
                      leading: const Icon(Icons.fingerprint_rounded),
                      title: Text(passkey.name),
                      subtitle: Text(passkey.backedUp
                          ? 'Clé d’accès · suit votre compte Google ou Apple'
                          : 'Clé d’accès · sur ce téléphone seulement'),
                      trailing: IconButton(
                        tooltip: 'Supprimer',
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: () => _deletePasskey(passkey),
                      ),
                    ),
                  if (_passkeysSupported && _passkeys != null)
                    ListTile(
                      leading: _addingPasskey
                          ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                          : const Icon(Icons.fingerprint_rounded),
                      title: Text(_passkeys!.isEmpty ? 'Créer une clé d’accès' : 'Ajouter une clé d’accès'),
                      subtitle: const Text('Retrouvez votre compte sur un nouveau téléphone, sans code à noter'),
                      onTap: _addingPasskey ? null : _addPasskey,
                    ),
                  ListTile(
                    leading: const Icon(Icons.logout_rounded),
                    title: const Text('Se déconnecter de ce téléphone'),
                    onTap: _signOut,
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          Center(
            child: TextButton.icon(
              onPressed: _deleteAccount,
              style: TextButton.styleFrom(foregroundColor: scheme.error),
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Supprimer mon compte client'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Un autre téléphone récupère ce compte par SMS : « Ce n'est pas moi »
class _RecoveryAlertCard extends StatelessWidget {
  const _RecoveryAlertCard({
    required this.pending,
    required this.busy,
    required this.duration,
    required this.onCancel,
  });

  final PendingRecovery pending;
  final bool busy;
  final String Function(Duration) duration;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final device = switch (pending.platform) {
      'ios' => 'un iPhone',
      'android' => 'un téléphone Android',
      _ => 'un autre téléphone',
    };
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Quelqu’un récupère votre compte',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(color: scheme.onErrorContainer, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Votre numéro a été vérifié par SMS sur $device. Il aura accès à votre compte dans '
              '${duration(pending.wait)}, et ce téléphone-ci sera déconnecté. Si ce n’est pas vous, refusez maintenant.',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy ? null : onCancel,
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
                minimumSize: const Size.fromHeight(48),
              ),
              child: busy
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Ce n’est pas moi'),
            ),
            const SizedBox(height: 4),
            Text(
              'C’est vous, sur votre nouveau téléphone ? Ne faites rien.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pas de compte client : l'espace partenaire est connecté sur ce téléphone
class _PartnerConnectedView extends StatelessWidget {
  const _PartnerConnectedView();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
      children: [
        Icon(Icons.person_off_outlined, size: 56, color: scheme.primary),
        const SizedBox(height: 16),
        Text(
          'Ce téléphone est connecté à l’espace partenaire',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        Text(
          'Le compte client et l’espace partenaire ne peuvent pas être utilisés sur le même téléphone. '
          'Pour créer votre compte client ici, déconnectez-vous d’abord de l’espace partenaire '
          '(menu de l’espace partenaire › Se déconnecter).',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 28),
        FilledButton(
          onPressed: () => Navigator.of(context).pushReplacement(
            MaterialPageRoute<void>(builder: (_) => const PartnerScreen()),
          ),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          child: const Text('Ouvrir l’espace partenaire'),
        ),
      ],
    );
  }
}

class _ProfileForm extends StatefulWidget {
  const _ProfileForm({
    required this.isNew,
    required this.initialName,
    required this.initialPhone,
    required this.busy,
    required this.error,
    required this.onSubmit,
    this.onJoin,
    this.disconnected = false,
    this.onDismissDisconnected,
  });

  /// Ce téléphone vient d'être déconnecté de son compte par le serveur
  final bool disconnected;
  final VoidCallback? onDismissDisconnected;

  final bool isNew;
  final String initialName;
  final String initialPhone;
  final bool busy;
  final String? error;
  final void Function(String name, String phone) onSubmit;


  /// « J'ai déjà un compte » : ce téléphone rejoint un compte existant
  final VoidCallback? onJoin;

  @override
  State<_ProfileForm> createState() => _ProfileFormState();
}

class _ProfileFormState extends State<_ProfileForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  late final _phone = TextEditingController(text: widget.initialPhone);

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState!.validate()) widget.onSubmit(_name.text.trim(), withCountryCode(_phone.text));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
        children: [
          if (widget.disconnected) ...[
            _DisconnectedCard(onJoin: widget.onJoin, onDismiss: widget.onDismissDisconnected),
            const SizedBox(height: 20),
          ],
          Text(
            widget.isNew ? 'Suivez vos achats et services' : 'Vos coordonnées',
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            widget.isNew
                ? 'Indiquez le numéro que vous donnez aux boutiques. Une fois vérifié par SMS, chaque boutique '
                    'est liée dès votre première commande : vos achats et services arrivent ici, à chaque étape.'
                : 'Le numéro doit être celui que vous donnez à la boutique (achats, réparations, services).',
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.name],
            decoration: const InputDecoration(labelText: 'Nom complet', hintText: 'Ex : Awa Diop'),
            validator: (v) => (v ?? '').trim().length < 2 ? 'Indiquez votre nom (2 caractères minimum).' : null,
          ),
          const SizedBox(height: 14),
          PhoneField(
            controller: _phone,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: 'Téléphone', hintText: 'Ex : 77 123 45 67'),
            validator: (v) => (v ?? '').replaceAll(RegExp(r'\D'), '').length < 8
                ? 'Numéro incomplet : 9 chiffres au Sénégal (ex. 77 123 45 67).'
                : examplePhoneError(v),
          ),
          if (widget.error != null) ...[
            const SizedBox(height: 14),
            FormNotice(widget.error!),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: widget.busy ? null : _submit,
            child: widget.busy
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : Text(widget.isNew ? 'Créer mon compte client' : 'Enregistrer'),
          ),
          const SizedBox(height: 8),
          if (widget.onJoin != null)
            TextButton.icon(
              onPressed: widget.busy ? null : widget.onJoin,
              icon: const Icon(Icons.login_rounded),
              label: const Text('J’ai déjà un compte (autre téléphone)'),
            ),
        ],
      ),
    );
  }
}

/// Avis : ce téléphone a été déconnecté de son compte par le serveur (compte
/// récupéré sur un autre téléphone, ou supprimé ailleurs)
class _DisconnectedCard extends StatelessWidget {
  const _DisconnectedCard({this.onJoin, this.onDismiss});

  final VoidCallback? onJoin;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.phonelink_erase_rounded, color: scheme.onErrorContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Ce téléphone a été déconnecté de votre compte',
                    style: TextStyle(color: scheme.onErrorContainer, fontWeight: FontWeight.w700),
                  ),
                ),
                if (onDismiss != null)
                  IconButton(
                    tooltip: 'Fermer',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, color: scheme.onErrorContainer),
                    onPressed: onDismiss,
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 0, 8, 0),
              child: Text(
                'Votre compte a été ouvert sur un autre téléphone (récupération par SMS, code de secours, '
                'clé d’accès) ou supprimé. Si ce n’est pas vous, reprenez-le avec votre code de secours ou '
                'votre clé d’accès : les téléphones entrés par SMS seront déconnectés.',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
            if (onJoin != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onJoin,
                  style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                  child: const Text('Retrouver mon compte'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Code à noter ou à saisir sur un autre téléphone, en grand, copiable
class _CodeDialog extends StatelessWidget {
  const _CodeDialog({
    required this.title,
    required this.code,
    required this.explanation,
    required this.confirmLabel,
  });

  final String title;
  final String code;
  final String explanation;
  final String confirmLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectableText(
            code,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Code copié')));
              },
              icon: const Icon(Icons.copy_rounded),
              label: const Text('Copier'),
            ),
          ),
          const SizedBox(height: 8),
          Text(explanation, style: theme.textTheme.bodyMedium),
        ],
      ),
      actions: [
        FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(confirmLabel)),
      ],
    );
  }
}
