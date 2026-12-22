import 'package:app_settings/app_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/analytics.dart';
import '../services/crash_reporting.dart';
import '../utils/format.dart';
import 'invite_clients.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// « Inviter mes clients » : contacts du téléphone → qui est déjà client de la
/// boutique dans l'appli, et invitation des autres par WhatsApp (lien de la
/// boutique). Les contacts restent sur le téléphone : seuls les numéros des
/// clients DÉJÀ liés à la boutique sont téléchargés, la comparaison est locale.
///
/// « Déjà dans l'appli » ne couvre que les clients liés à CETTE boutique :
/// dire si n'importe quel numéro a l'appli révélerait qui utilise ELM.
class InviteClientsScreen extends StatefulWidget {
  const InviteClientsScreen({super.key, required this.repository, required this.business});

  final PartnerRepository repository;
  final PartnerBusiness business;

  @override
  State<InviteClientsScreen> createState() => _InviteClientsScreenState();
}

enum _Step { intro, denied, loading, list }

enum _Filter { toInvite, invited, inApp }

class _InviteClientsScreenState extends State<InviteClientsScreen> {
  final _search = TextEditingController();

  _Step _step = _Step.intro;
  List<InviteContact> _contacts = const [];
  _Filter _filter = _Filter.toInvite;

  /// Clients liés non vérifiables (réseau) : tous les contacts sont « à inviter »
  bool _linkedUnknown = false;
  String? _error;

  PartnerBusiness get _business => widget.business;
  String get _link => shopPublicUrl(_business);

  @override
  void initState() {
    super.initState();
    _openIfAllowed();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// L'explication est montrée AVANT la demande du téléphone. Accès déjà
  /// accordé lors d'une visite précédente : directement la liste.
  static const _allowedKey = 'partner_contacts_allowed';

  Future<void> _openIfAllowed() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_allowedKey) == true && mounted) await _allow();
  }

  Future<void> _allow() async {
    setState(() => _error = null);
    final bool granted;
    try {
      final status = await FlutterContacts.permissions.request(PermissionType.read);
      // limited (iOS 18+) : seulement les contacts choisis par la boutique, utilisable
      granted = status == PermissionStatus.granted || status == PermissionStatus.limited;
    } catch (_) {
      if (mounted) setState(() => _step = _Step.denied);
      return;
    }
    if (!mounted) return;
    if (!granted) {
      setState(() => _step = _Step.denied);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_allowedKey, true);
    if (!mounted) return;
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _step = _Step.loading;
      _error = null;
    });
    try {
      // Nom + numéros seulement (2.x ne lit que l'identifiant et le nom par défaut)
      final phoneContacts = await FlutterContacts.getAll(properties: {ContactProperty.name, ContactProperty.phone});
      var linkedUnknown = false;
      Set<String> linked;
      try {
        linked = await widget.repository.appLinkedPhones(_business.id);
      } catch (_) {
        linked = const {};
        linkedUnknown = true;
      }
      final invited = await InviteHistory.load(_business.id);
      final list = buildInviteList(
        phoneContacts.map((c) => (name: c.displayName ?? '', phones: c.phones.map((p) => p.number).toList())),
        inApp: linked,
        invited: invited,
      );
      if (!mounted) return;
      setState(() {
        _contacts = list;
        _linkedUnknown = linkedUnknown;
        _step = _Step.list;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Les contacts n’ont pas pu être lus. Réessayez.';
        _step = _Step.intro;
      });
    }
  }

  String _message(String firstName) => clientInviteMessage(
        firstName: firstName,
        shopName: _business.name,
        link: _link,
        sellsProducts: _business.sellsProducts,
      );

  Future<void> _invite(InviteContact contact) async {
    final text = _message(contact.firstName);
    // contact.normalized porte déjà l'indicatif (inviteNumber) : pas de règle
    // « 0 → 221 », qui enverrait un numéro étranger à un inconnu au Sénégal
    final opened = await openExternal(
      context,
      Uri.parse('https://wa.me/${contact.normalized}?text=${Uri.encodeComponent(text)}'),
    );
    // WhatsApp ne s'est pas ouvert : rien n'est parti, le contact reste « à inviter »
    if (!opened) return;
    Analytics.clientsInvited(several: false);
    await InviteHistory.markInvited(_business.id, contact.normalized);
    if (!mounted) return;
    setState(() {
      _contacts = [
        for (final c in _contacts)
          c.normalized == contact.normalized
              ? InviteContact(
                  name: c.name,
                  phone: c.phone,
                  normalized: c.normalized,
                  status: InviteStatus.invited,
                  invitedAt: DateTime.now(),
                )
              : c,
      ];
    });
  }

  /// Un seul message pour plusieurs personnes : liste de diffusion WhatsApp,
  /// statut, groupe… (feuille de partage du téléphone). [button] : contexte du
  /// bouton touché — sur iPad, la feuille s'y ancre, sinon le partage échoue.
  Future<void> _shareToMany(BuildContext button) async {
    final box = button.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    final messenger = ScaffoldMessenger.maybeOf(button);
    try {
      final result = await SharePlus.instance.share(ShareParams(text: _message(''), sharePositionOrigin: origin));
      if (result.status != ShareResultStatus.dismissed) Analytics.clientsInvited(several: true);
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'invite_share');
      messenger?.showSnackBar(const SnackBar(content: Text('Le partage n’a pas pu s’ouvrir. Réessayez.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.partnerInvite);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Inviter mes clients'),
        actions: [
          Builder(
            builder: (button) => IconButton(
              tooltip: 'Partager à plusieurs',
              icon: const Icon(Icons.share_outlined),
              onPressed: () => _shareToMany(button),
            ),
          ),
        ],
      ),
      body: switch (_step) {
        _Step.intro => _Intro(onAllow: _allow, error: _error),
        _Step.denied => _Denied(onRetry: _allow, onShareToMany: _shareToMany),
        _Step.loading => const Center(child: CircularProgressIndicator()),
        _Step.list => _buildList(context),
      },
    );
  }

  Widget _buildList(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final counts = {
      for (final f in _Filter.values)
        f: _contacts.where((c) => c.status == _statusOf(f)).length,
    };
    final query = _search.text;
    final visible = _contacts.where((c) => c.status == _statusOf(_filter) && inviteContactMatches(c, query)).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: 'Rechercher un contact',
              hintText: 'Nom ou numéro',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Effacer',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(_search.clear),
                    ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: [
              for (final f in _Filter.values) ...[
                ChoiceChip(
                  label: Text('${_filterLabel(f)} (${counts[f]})'),
                  selected: _filter == f,
                  onSelected: (_) => setState(() => _filter = f),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        if (_linkedUnknown)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              'Hors ligne : impossible de vérifier qui est déjà client dans l’appli.',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
        Expanded(
          child: visible.isEmpty
              ? PartnerEmptyState(icon: Icons.contacts_outlined, message: _emptyMessage(query))
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: visible.length,
                  separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
                  itemBuilder: (context, index) => _ContactRow(
                    contact: visible[index],
                    onInvite: () => _invite(visible[index]),
                  ),
                ),
        ),
      ],
    );
  }

  static InviteStatus _statusOf(_Filter filter) => switch (filter) {
        _Filter.toInvite => InviteStatus.toInvite,
        _Filter.invited => InviteStatus.invited,
        _Filter.inApp => InviteStatus.inApp,
      };

  static String _filterLabel(_Filter filter) => switch (filter) {
        _Filter.toInvite => 'À inviter',
        _Filter.invited => 'Invités',
        _Filter.inApp => 'Déjà clients dans l’appli',
      };

  String _emptyMessage(String query) {
    if (query.trim().isNotEmpty) return 'Aucun contact ne correspond à « ${query.trim()} ».';
    return switch (_filter) {
      _Filter.toInvite => _contacts.isEmpty
          ? 'Aucun contact avec un numéro de téléphone sur ce téléphone.'
          : 'Tous vos contacts sont invités ou déjà clients dans l’appli.',
      _Filter.invited => 'Aucune invitation envoyée depuis ce téléphone pour l’instant.',
      _Filter.inApp => 'Aucun de vos contacts n’est encore client de votre boutique dans l’appli. '
          'Un client apparaît ici après sa première commande ou demande dans l’appli.',
    };
  }
}

class _Intro extends StatelessWidget {
  const _Intro({required this.onAllow, this.error});

  final VoidCallback onAllow;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      children: [
        Icon(Icons.contacts_outlined, size: 56, color: scheme.primary),
        const SizedBox(height: 16),
        Text('Invitez vos clients', textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 12),
        Text(
          'Retrouvez vos clients dans les contacts de ce téléphone, voyez ceux qui commandent déjà chez vous '
          'dans l’appli et invitez les autres par WhatsApp.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge,
        ),
        const SizedBox(height: 20),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_outline_rounded, color: scheme.primary),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Vos contacts restent sur ce téléphone : ils ne sont ni envoyés à ELM ni enregistrés. '
                    'Chaque invitation part de votre WhatsApp, quand vous la confirmez.',
                  ),
                ),
              ],
            ),
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: 16),
          Text(error!, textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
        ],
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: onAllow,
          icon: const Icon(Icons.contacts_rounded),
          label: const Text('Accéder à mes contacts'),
        ),
      ],
    );
  }
}

class _Denied extends StatelessWidget {
  const _Denied({required this.onRetry, required this.onShareToMany});

  final VoidCallback onRetry;

  /// Reçoit le contexte du bouton (ancrage de la feuille de partage sur iPad)
  final void Function(BuildContext button) onShareToMany;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      children: [
        Icon(Icons.no_accounts_outlined, size: 56, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(height: 16),
        Text(
          'Accès aux contacts refusé',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        const Text(
          'Autorisez « Contacts » pour ELM Boutique dans les réglages du téléphone, puis réessayez. '
          'Vous pouvez aussi partager le lien de votre boutique à plusieurs personnes d’un coup.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () => AppSettings.openAppSettings(),
          child: const Text('Ouvrir les réglages'),
        ),
        const SizedBox(height: 8),
        Builder(
          builder: (button) => TextButton.icon(
            onPressed: () => onShareToMany(button),
            icon: const Icon(Icons.share_outlined),
            label: const Text('Partager le lien de ma boutique'),
          ),
        ),
      ],
    );
  }
}

class _ContactRow extends StatelessWidget {
  const _ContactRow({required this.contact, required this.onInvite});

  final InviteContact contact;
  final VoidCallback onInvite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final initial = contact.name.trim().isEmpty ? '?' : contact.name.trim().characters.first.toUpperCase();
    final invitedAt = contact.invitedAt;
    return ListTile(
      minVerticalPadding: 10,
      leading: CircleAvatar(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        child: Text(initial),
      ),
      title: Text(contact.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        contact.status == InviteStatus.invited && invitedAt != null
            ? '${contact.phone} · invité le ${formatDateTime(invitedAt).split(' à ').first}'
            : contact.phone,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: switch (contact.status) {
        InviteStatus.inApp => const StatusChip(label: 'Dans l’appli', tone: StatusTone.success),
        InviteStatus.invited => TextButton(onPressed: onInvite, child: const Text('Relancer')),
        // Le thème donne aux FilledButton une largeur infinie (Size.fromHeight) :
        // dans un trailing, le bouton prendrait toute la ligne et masquerait le nom.
        InviteStatus.toInvite => FilledButton.tonal(
            onPressed: onInvite,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('Inviter'),
          ),
      },
    );
  }
}
