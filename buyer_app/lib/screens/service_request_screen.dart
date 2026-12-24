import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/service.dart';
import '../partner/partner_session.dart';
import '../services/analytics.dart';
import '../services/crash_reporting.dart';
import '../services/push_service.dart';
import '../state/service_cart.dart';
import '../utils/format.dart';
import '../widgets/call_shop.dart';
import '../widgets/common.dart';
import '../widgets/form_feedback.dart';
import '../widgets/phone_field.dart';
import 'tracking_screen.dart';

/// Coordonnées + objet du service → create_public_service_order, puis confirmation.
class ServiceRequestScreen extends StatefulWidget {
  const ServiceRequestScreen({
    super.key,
    required this.info,
    required this.cart,
    required this.repository,
    required this.store,
  });

  final BoutiqueInfo info;
  final ServiceCart cart;
  final BoutiqueRepository repository;
  final LocalStore store;

  @override
  State<ServiceRequestScreen> createState() => _ServiceRequestScreenState();
}

class _ServiceRequestScreenState extends State<ServiceRequestScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _subjectRef = TextEditingController();
  final _subjectInfo = TextEditingController();
  final _notes = TextEditingController();

  bool _submitting = false;
  String? _submitError;

  /// Demande envoyée : récapitulatif figé (le panier est vidé).
  ServiceRequestResult? _result;
  List<ServiceCartLine> _sentLines = [];
  double _sentTotal = 0;

  @override
  void initState() {
    super.initState();
    _prefill();
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _subjectRef.dispose();
    _subjectInfo.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _prefill() async {
    final saved = await widget.store.customerDetails();
    if (!mounted) return;
    // Numéro du compte client d'abord : vérifié, il lie la boutique (migration 202)
    final profile = ClientAccount.instance.profile;
    if (_name.text.isEmpty) _name.text = saved?.name ?? profile?.name ?? '';
    if (_phone.text.isEmpty) _phone.text = profile?.phone ?? saved?.phone ?? '';
  }

  String? _optional(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _submit() async {
    // Double appui : verrouillé AVANT toute attente, sinon deux demandes partent
    if (_submitting) return;
    if (!validateAndReveal(_formKey)) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    final ServiceRequestResult result;
    try {
      // Une boutique ne fait pas de demande chez elle-même (un livreur, si)
      if (await PartnerSession.isTeamMemberOf(widget.info.id)) {
        if (mounted) {
          setState(() {
            _submitError = ownShopMessage;
            _submitting = false;
          });
        }
        return;
      }
      result = await widget.repository.createServiceRequest(
        businessId: widget.info.id,
        clientName: _name.text.trim(),
        clientPhone: withCountryCode(_phone.text),
        subjectRef: _optional(_subjectRef),
        subjectInfo: _optional(_subjectInfo),
        notes: _optional(_notes),
        items: widget.cart.toRequestItems(),
      );
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _submitError = withoutOwnShopCode(e.message);
          _submitting = false;
        });
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitError = 'La demande n’a pas pu être envoyée. Vérifiez votre connexion et réessayez.';
          _submitting = false;
        });
      }
      return;
    }

    Analytics.serviceRequestSent();
    // La demande EXISTE désormais chez l'établissement. Une erreur locale ci-dessous
    // ne doit jamais être présentée comme un échec d'envoi : le client renverrait
    // une seconde demande.
    try {
      final saved = await widget.store.customerDetails();
      await widget.store.saveCustomerDetails(
        CustomerDetails(
          name: _name.text.trim(),
          phone: withCountryCode(_phone.text),
          phone2: saved?.phone2,
          address: saved?.address,
          location: saved?.location,
        ),
      );
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Coordonnées non enregistrées');
    }
    final trackingToken = result.trackingToken;
    if (trackingToken != null) {
      try {
        // « Mes suivis » + notifications à chaque étape (permission demandée maintenant)
        await widget.store.rememberTracking(
          TrackedRequest(
            token: trackingToken,
            businessName: widget.info.name,
            label: 'Demande n° ${result.orderNumber ?? shortOrderId(result.id)}',
            createdAt: DateTime.now(),
          ),
        );
        await PushService.instance.subscribe(trackingToken);
      } catch (error, stack) {
        CrashReporting.record(error, stack, reason: 'Suivi non enregistré sur le téléphone');
      }
      // Numéro vérifié du compte : la boutique est liée dès cette demande
      unawaited(ClientAccount.instance.linkAfterRequest(LinkSource.service, trackingToken));
    }
    if (!mounted) {
      widget.cart.clear();
      return;
    }
    setState(() {
      _result = result;
      _sentLines = widget.cart.lines;
      _sentTotal = widget.cart.total;
      _submitting = false;
    });
    widget.cart.clear();
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: Text(result == null ? 'Votre demande' : 'Demande envoyée')),
      body: result == null ? _buildForm(context) : _buildSuccess(context, result),
      bottomNavigationBar: result != null
          ? null
          // Refus au-dessus du bouton : en bas du formulaire, on ne le voyait pas
          : SubmitBar(
              notice: _submitError,
              button: FilledButton(
                onPressed: _submitting || widget.cart.isEmpty ? null : _submit,
                child: _submitting
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Text('Envoyer la demande'),
              ),
            ),
    );
  }

  Widget _buildForm(BuildContext context) {
    final currency = widget.info.currency;
    final theme = Theme.of(context);
    return Form(
      key: _formKey,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionTitle('Prestations'),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: ListenableBuilder(
                  listenable: widget.cart,
                  builder: (context, _) => Column(
                    children: [
                      for (final line in widget.cart.lines)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  line.quantity > 1 ? '${line.item.name} × ${line.quantity}' : line.item.name,
                                ),
                              ),
                              Text(serviceLineLabel(line.item, line.total, currency)),
                            ],
                          ),
                        ),
                      const Divider(height: 24),
                      Row(
                        children: [
                          Text('Total estimé', style: theme.textTheme.titleMedium),
                          const Spacer(),
                          Text(
                            serviceTotalLabel(widget.cart.total, currency, hasQuote: widget.cart.hasQuoteItems),
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      if (widget.cart.hasQuoteItems) ...[
                        const SizedBox(height: 4),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '${widget.info.name} vous indiquera le prix des prestations sur devis après votre demande.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            const SectionTitle('Vos coordonnées'),
            TextFormField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.name],
              decoration: const InputDecoration(labelText: 'Nom complet', hintText: 'Votre prénom et nom'),
              validator: (v) => (v ?? '').trim().isEmpty ? 'Indiquez votre nom.' : null,
            ),
            const SizedBox(height: 12),
            PhoneField(
              controller: _phone,
              decoration: const InputDecoration(labelText: 'Téléphone (WhatsApp)', hintText: 'Ex : 77 123 45 67'),
              validator: (v) => digitsOnly(v ?? '').length < 9
                  ? 'Numéro incomplet : 9 chiffres minimum, ex. 77 123 45 67.'
                  : examplePhoneError(v),
            ),
            const SizedBox(height: 24),
            const SectionTitle('Objet du service (optionnel)'),
            TextFormField(
              controller: _subjectRef,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Référence',
                hintText: 'Ex : AK-247-DK (immatriculation…)',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _subjectInfo,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Description',
                hintText: 'Ex : Toyota Corolla blanche 2018',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _notes,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Instructions',
                hintText: 'Précisez votre demande, le problème constaté, une préférence d’horaire…',
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildSuccess(BuildContext context, ServiceRequestResult result) {
    final theme = Theme.of(context);
    final currency = widget.info.currency;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 8),
          Icon(Icons.check_circle, size: 64, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text('Demande envoyée !', textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(
            '${widget.info.name} vous contactera très prochainement.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text('Votre référence', style: theme.textTheme.labelMedium),
                  const SizedBox(height: 4),
                  SelectableText(
                    shortOrderId(result.id),
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2,
                    ),
                  ),
                  Text('Conservez ce code pour le suivi', style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  for (final line in _sentLines)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              line.quantity > 1 ? '${line.item.name} × ${line.quantity}' : line.item.name,
                            ),
                          ),
                          Text(serviceLineLabel(line.item, line.total, currency)),
                        ],
                      ),
                    ),
                  const Divider(height: 24),
                  Row(
                    children: [
                      Text('Total estimé', style: theme.textTheme.titleMedium),
                      const Spacer(),
                      Text(
                        serviceTotalLabel(_sentTotal, currency, hasQuote: _sentLines.any((l) => l.item.onQuote)),
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          ShopContactButtons(phone: widget.info.phone, phone2: widget.info.phone2),
          const SizedBox(height: 8),
          if (result.trackingToken != null) ...[
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pushReplacement(
                MaterialPageRoute<void>(
                  builder: (_) => TrackingScreen(
                    token: result.trackingToken!,
                    repository: widget.repository,
                    store: widget.store,
                  ),
                ),
              ),
              icon: const Icon(Icons.assignment_outlined),
              label: const Text('Suivre ma demande'),
            ),
            const SizedBox(height: 8),
          ],
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Retour aux services'),
          ),
        ],
      ),
    );
  }
}
