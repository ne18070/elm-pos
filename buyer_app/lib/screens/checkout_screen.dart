import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/delivery_point.dart';
import '../models/delivery_pricing.dart';
import '../models/my_order.dart';
import '../partner/partner_session.dart';
import '../services/analytics.dart';
import '../services/app_rating.dart';
import '../services/crash_reporting.dart';
import '../services/location_service.dart';
import '../services/push_service.dart';
import '../state/cart.dart';
import '../utils/format.dart';
import '../utils/server_message.dart';
import '../widgets/common.dart';
import '../widgets/phone_field.dart';
import '../widgets/delivery_map.dart';
import '../widgets/form_feedback.dart';
import 'client_account_screen.dart';
import 'confirmation_screen.dart';
import 'join_account_screen.dart';
import 'location_picker_screen.dart';
import 'sms_code_screen.dart';
import '../widgets/open_external.dart';

/// Panier + coordonnées + réception + paiement → create_boutique_order.
///
/// Commander exige un numéro VÉRIFIÉ (SMS / WhatsApp, migration 201) : le
/// numéro de la commande est celui du compte client. Sans compte, il est créé
/// avec le nom et le numéro saisis, puis vérifié ; une fois vérifié, le client
/// commande directement. Pas de commande avec l'espace partenaire connecté (un
/// téléphone est soit celui d'une boutique, soit celui d'un client).
class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({
    super.key,
    required this.info,
    required this.cart,
    required this.repository,
    required this.store,
  });

  final BoutiqueInfo info;
  final Cart cart;
  final BoutiqueRepository repository;
  final LocalStore store;

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _phone2 = TextEditingController();
  final _address = TextEditingController();
  final _notes = TextEditingController();
  final _livreurCode = TextEditingController();

  DeliveryType _delivery = DeliveryType.pickup;

  /// Livré par SON livreur, code ELM (migration 232) : pas de frais boutique (réglés
  /// entre le client et lui), payé d'avance (le livreur n'encaisse pas pour la boutique)
  bool _ownLivreur = false;
  bool get _withOwnLivreur => _ownLivreur && _delivery == DeliveryType.delivery;

  /// Son livreur n'a pas encore l'appli (migration 233) : son nom et son numéro ;
  /// la commande l'attend jusqu'à ce qu'il se connecte avec ce numéro
  bool _livreurWithoutApp = false;
  final _livreurName = TextEditingController();
  final _livreurPhone = TextEditingController();
  bool get _invitesLivreur => _withOwnLivreur && _livreurWithoutApp;

  /// Relue si la boutique a changé ses frais de livraison pendant la commande
  late BoutiqueInfo _info = widget.info;

  /// Livraison proposée seulement si la boutique a indiqué ses frais (migration 244) :
  /// le client voit le total exact avant de commander, sans appel à la boutique
  bool get _canDeliver => _info.deliveryPricing.offersDelivery;

  /// Boutique relue : sans frais de livraison, la commande repasse en retrait
  void _setInfo(BoutiqueInfo info) {
    _info = info;
    if (!_canDeliver) _delivery = DeliveryType.pickup;
  }

  /// Frais ajoutés au total ; null = retrait, ou frais non indiqués par la boutique
  double? get _deliveryFee => _delivery == DeliveryType.delivery && !_withOwnLivreur
      ? _info.deliveryPricing.feeFor(widget.cart.total, _point)
      : null;

  double get _total => widget.cart.total + (_deliveryFee ?? 0);

  /// Point GPS choisi sur la carte (facultatif) : le livreur arrive au point exact
  DeliveryPoint? _point;

  /// Adresse remplie d'après le point (Nominatim) : remplacée si le point change,
  /// jamais une adresse tapée par le client
  String? _autoAddress;
  bool _lookingUpAddress = false;

  /// Point repris de la dernière commande : l'adresse qu'il accompagnait. Il est
  /// retiré dès que l'adresse change — sinon le livreur, guidé par le point,
  /// irait à l'ancienne adresse. null : pas de point repris (ou choisi ici).
  String? _savedPointAddress;
  PaymentMethod _payment = PaymentMethod.cash;
  bool _submitting = false;
  // Commande envoyée : le panier est vidé pendant la transition, sans afficher « panier vide »
  bool _ordered = false;
  String? _submitError;

  final _account = ClientAccount.instance;

  /// Numéro du compte vérifié (valable) ; null = pas encore su
  bool? _phoneVerified;
  bool _partnerConnected = false;

  /// Le compte partenaire de ce téléphone est dans l'équipe de cette boutique :
  /// une boutique ne commande pas chez elle-même (un livreur, si)
  bool _ownShop = false;

  @override
  void initState() {
    super.initState();
    Analytics.beginCheckout();
    _address.addListener(_onAddressChanged);
    _prefill();
    _loadVerification();
  }

  /// Nouvelle adresse : le point de la dernière commande ne la suit pas
  void _onAddressChanged() {
    final from = _savedPointAddress;
    if (from == null || _address.text.trim() == from) return;
    setState(() {
      _point = null;
      _savedPointAddress = null;
    });
  }

  Future<void> _loadVerification() async {
    final partner = await PartnerSession.blocksClientAccount();
    final ownShop = await PartnerSession.isTeamMemberOf(widget.info.id);
    bool? verified = false;
    if (_account.hasAccount) {
      try {
        final status = await _account.phoneStatus();
        // null : serveur sans migration 201, la vérification n'existe pas
        verified = status == null || status.valid;
      } catch (_) {
        verified = null; // Réseau : revérifié au moment de commander
      }
    }
    if (!mounted) return;
    setState(() {
      // Bloquant seulement s'il faudrait CRÉER le compte client : un téléphone
      // qui avait déjà les deux (avant la règle d'exclusion) commande normalement
      _partnerConnected = partner && !_account.hasAccount;
      _ownShop = ownShop;
      _phoneVerified = verified;
    });
  }

  /// Numéro vérifié avant la commande. Sans compte : création avec le nom et
  /// le numéro saisis. Non vérifié : code par SMS ou WhatsApp. Renvoie false si
  /// le client a renoncé ; les erreurs remontent à [_submit].
  Future<bool> _ensureVerified() async {
    var canFixPhone = true;
    if (_ownShop) throw const ClientCodeException(ownShopMessage);
    if (_partnerConnected) throw const ClientCodeException(_partnerMessage);
    if (!_account.hasAccount) {
      final push = PushService.instance;
      final token = await push.deviceToken();
      await _account.register(_name.text.trim(), _phone.text.trim(),
          fcmToken: token, platform: token == null ? null : push.platform);
    } else {
      final status = await _account.phoneStatus();
      if (status == null || status.valid) {
        if (mounted) setState(() => _phoneVerified = true);
        return true;
      }
      canFixPhone = !status.verified && await _hasNoLinkedShop();
    }
    if (!mounted) return false;
    _phone.text = _account.profile!.phone;
    final result = await Navigator.of(context).push<PhoneVerifyResult>(
      MaterialPageRoute(
        builder: (_) => SmsCodeScreen<PhoneVerifyResult>(
          title: 'Vérifier mon numéro',
          phone: _account.profile!.phone,
          intro: 'Pour commander, confirmez votre numéro avec un code reçu par SMS ou WhatsApp. '
              'Une seule fois : ensuite, vous commandez directement.',
          submitLabel: 'Vérifier et commander',
          onCode: (_, code) => verifyAccountPhone(code),
          onPhoneChanged: canFixPhone ? _fixPhone : null,
        ),
      ),
    );
    if (!mounted) return false;
    // Peut-être corrigé sur l'écran du code
    final phone = _account.profile?.phone ?? _phone.text;
    _phone.text = phone;
    if (result == PhoneVerifyResult.inUse) {
      await _joinExistingAccount(phone);
      return false;
    }
    if (result == PhoneVerifyResult.verified) setState(() => _phoneVerified = true);
    return result == PhoneVerifyResult.verified;
  }

  /// Numéro jamais prouvé et aucune boutique liée : le corriger ne fait rien perdre.
  /// Sinon il se change dans « Mon compte client », qui dit ce que cela délie.
  Future<bool> _hasNoLinkedShop() async {
    try {
      return (await _account.overview()).links.isEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Faute de frappe corrigée depuis l'écran du code, sans repasser par le compte
  Future<void> _fixPhone(String phone) async {
    try {
      await _account.register(_name.text.trim(), phone);
    } on PostgrestException catch (e) {
      throw ClientCodeException(
        clientServerMessage(e, fallback: 'Numéro non modifié. Vérifiez votre connexion et réessayez.'),
      );
    }
  }

  /// Numéro déjà vérifié sur un compte d'un autre téléphone (téléphone changé,
  /// app réinstallée) : ce téléphone rejoint ce compte. La commande n'est pas
  /// passée tout de suite : le client revoit le formulaire avec le numéro du
  /// compte rejoint, puis touche « Commander ».
  Future<void> _joinExistingAccount(String phone) async {
    if (!await confirmJoinPhoneInUse(context, phone) || !mounted) return;
    final joined = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const JoinAccountScreen()),
    );
    if (joined != true || !mounted) return;
    final profile = _account.profile;
    if (profile != null) _phone.text = profile.phone;
    setState(() => _phoneVerified = null);
    await _loadVerification();
  }

  static const _partnerMessage = 'L’espace partenaire est connecté sur ce téléphone : déconnectez-vous de '
      'l’espace partenaire pour commander comme client.';

  /// Changer de numéro : dans « Mon compte client » (le numéro du compte suit
  /// toutes les boutiques), puis retour ici avec le nouveau numéro
  Future<void> _changePhone() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ClientAccountScreen(store: widget.store, repository: widget.repository),
      ),
    );
    if (!mounted) return;
    final profile = _account.profile;
    if (profile != null) _phone.text = profile.phone;
    setState(() => _phoneVerified = null);
    await _loadVerification();
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _phone2.dispose();
    _address.dispose();
    _notes.dispose();
    _livreurCode.dispose();
    _livreurName.dispose();
    _livreurPhone.dispose();
    super.dispose();
  }

  /// Coordonnées de la dernière commande : l'acheteur n'a pas à les retaper.
  Future<void> _prefill() async {
    final saved = await widget.store.customerDetails();
    if (!mounted) return;
    // Compte client : son numéro, le seul accepté pour commander
    final profile = _account.profile;
    if (profile != null) {
      _phone.text = profile.phone;
      if (_name.text.isEmpty) _name.text = saved?.name ?? profile.name;
    }
    if (saved == null) return;
    if (_name.text.isEmpty) _name.text = saved.name;
    if (_phone.text.isEmpty) _phone.text = saved.phone;
    if (_phone2.text.isEmpty) _phone2.text = saved.phone2 ?? '';
    if (_address.text.isEmpty) _address.text = saved.address ?? '';
    // Le point n'est repris qu'avec SON adresse, tant qu'elle reste inchangée
    final savedAddress = (saved.address ?? '').trim();
    if (_point == null && saved.location != null && savedAddress.isNotEmpty && _address.text.trim() == savedAddress) {
      setState(() {
        _point = saved.location;
        _savedPointAddress = savedAddress;
      });
    }
  }

  /// Carte : « Ma position » ou repère déplacé à la main. Sans adresse saisie,
  /// le champ est prérempli d'après le point (le client complète : repère, étage).
  Future<void> _pickLocation() async {
    final point = await Navigator.of(context).push<DeliveryPoint>(
      MaterialPageRoute(builder: (_) => LocationPickerScreen(initial: _point)),
    );
    if (point == null || !mounted) return;
    setState(() {
      _point = point;
      // Choisi maintenant : le client peut compléter l'adresse sans le perdre
      _savedPointAddress = null;
    });
    final typed = _address.text.trim();
    if (typed.isNotEmpty && typed != _autoAddress) return;
    setState(() => _lookingUpAddress = true);
    final address = await LocationService.addressOf(point.latitude, point.longitude);
    if (!mounted) return;
    setState(() => _lookingUpAddress = false);
    // Le client a pu taper ou rechoisir un point entre-temps : rien n'est écrasé
    final now = _address.text.trim();
    if (address == null || _point != point || (now.isNotEmpty && now != _autoAddress)) return;
    _address.text = address;
    _autoAddress = address;
  }

  Future<void> _submit() async {
    // Double appui avant que le bouton ne soit désactivé : une seule commande
    if (_submitting) return;
    if (!validateAndReveal(_formKey)) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    try {
      if (!await _ensureVerified()) {
        if (mounted) setState(() => _submitting = false);
        return;
      }
    } on ClientCodeException catch (e) {
      if (mounted) {
        setState(() {
          _submitError = e.message;
          _submitting = false;
        });
      }
      return;
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _submitError = clientServerMessage(
            e,
            fallback: 'Vérification du numéro impossible pour le moment. Réessayez dans un instant.',
          );
          _submitting = false;
        });
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitError = 'Vérification du numéro impossible. Vérifiez votre connexion et réessayez.';
          _submitting = false;
        });
      }
      return;
    }
    final isDelivery = _delivery == DeliveryType.delivery;
    final items = widget.cart.toOrderItems();
    // Figés ici : ce qui est envoyé est ce que le client a vu
    final deliveryFee = _deliveryFee ?? 0;
    final total = _total;
    final String token;
    final bool alreadySent;
    try {
      final sent = await widget.repository.createOrder(
        // Même identifiant si le client renvoie après une coupure : une seule commande
        requestId: await widget.store.orderRequestId(widget.info.id),
        businessId: widget.info.id,
        customerName: _name.text.trim(),
        // Numéro vérifié du compte, jamais un autre
        customerPhone: _account.profile?.phone ?? withCountryCode(_phone.text),
        customerPhone2: phoneOrNull(_phone2.text),
        deliveryType: _delivery,
        // Son livreur : aucun frais boutique, rien à vérifier côté serveur
        deliveryFee: isDelivery && !_withOwnLivreur ? deliveryFee : null,
        expectedSubtotal: widget.cart.total,
        livreurCode: _withOwnLivreur && !_invitesLivreur ? normalizeLivreurCode(_livreurCode.text) : null,
        livreurPhone: _invitesLivreur ? withCountryCode(_livreurPhone.text) : null,
        livreurName: _invitesLivreur ? _livreurName.text.trim() : null,
        paymentMethod: _payment,
        deliveryAddress: isDelivery ? _address.text.trim() : null,
        deliveryLocation: isDelivery ? _point?.withAddress(_address.text) : null,
        notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
        items: items,
      );
      token = sent.token;
      alreadySent = sent.changed;
      // Renvoi d'une commande déjà créée et modifiée entre-temps : déjà comptée
      if (!alreadySent) Analytics.orderSent(delivery: isDelivery, ownLivreur: _withOwnLivreur);
    } on PostgrestException catch (e) {
      // Erreur technique : jamais montrée telle quelle. Rien n'est créé deux fois en
      // réessayant (même identifiant d'envoi, migration 255).
      var message = isTechnicalServerError(e)
          ? 'La boutique n’a pas pu enregistrer la commande pour le moment. Réessayez dans un instant : '
              'elle ne sera pas envoyée deux fois.'
          : orderErrorMessage(e.message);
      if (e.message.startsWith('FRAIS_LIVRAISON_MODIFIES') || e.message.startsWith('PRIX_MODIFIES')) {
        // Nouveau total affiché : le client le revoit avant de commander. Les prix aussi
        // sont relus : les frais dépendent du sous-total (gratuits dès un montant).
        try {
          final fresh = await widget.repository.refreshBoutique(_info.id);
          if (fresh != null && mounted) setState(() => _setInfo(fresh));
          final changes = widget.cart.refresh(await widget.repository.products(_info.id));
          if (changes.isNotEmpty) {
            message = 'Des prix ont changé dans la boutique :\n${priceChangeLines(changes, _info.currency)}\n'
                'Vérifiez le nouveau total avant de commander.';
          }
        } catch (_) {
          // Réseau : relu au prochain essai
        }
      }
      if (e.hint == 'delivery_unavailable') {
        // La boutique a retiré ses frais entre-temps : retrait seulement
        try {
          final fresh = await widget.repository.refreshBoutique(_info.id);
          if (fresh != null && mounted) setState(() => _setInfo(fresh));
        } catch (_) {
          // Réseau : relu au prochain essai
        }
      }
      if (mounted) {
        setState(() {
          _submitError = message;
          _submitting = false;
        });
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitError = 'Pas de réponse de la boutique. Vérifiez votre connexion et réessayez : '
              'votre commande ne sera pas envoyée deux fois.';
          _submitting = false;
        });
      }
      return;
    }

    // La commande EXISTE désormais côté boutique. Une erreur locale ci-dessous ne
    // doit jamais être présentée comme un échec d'envoi : l'acheteur réessaierait
    // et passerait une seconde commande.
    try {
      await widget.store.clearOrderRequest(widget.info.id);
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Envoi de commande non oublié');
    }
    // Déjà reçue puis modifiée ici : ce formulaire n'est pas la commande de la boutique,
    // son détail est relu par jeton
    final invites = _invitesLivreur && !alreadySent;
    final placed = MyOrder(
      token: token,
      businessId: widget.info.id,
      businessName: widget.info.name,
      logoUrl: widget.info.logoUrl,
      currency: widget.info.currency,
      createdAt: DateTime.now(),
      total: alreadySent ? null : total,
      status: 'pending',
      source: 'boutique',
      deliveryType: alreadySent ? null : _delivery.apiValue,
      deliveryStatus: 'pending',
      items: [
        for (final line in alreadySent ? const <Map<String, Object?>>[] : items)
          MyOrderItem(
            productId: line['product_id'] as String?,
            variantId: line['variant_id'] as String?,
            name: '${line['name'] ?? ''}',
            quantity: (line['quantity'] as num?)?.toInt() ?? 1,
            total: ((line['price'] as num?) ?? 0).toDouble() * ((line['quantity'] as num?) ?? 1),
          ),
      ],
      placedInApp: true,
      // Consigne de paiement du détail de la commande (« Mon espace »)
      paymentMethod: alreadySent ? null : _payment.apiValue,
      ownLivreur: alreadySent ? null : _withOwnLivreur,
    );
    try {
      // Retrouvable ensuite dans « Mon espace », statut relu par son jeton
      await widget.store.saveMyOrder(placed);
      // Passée sur ce téléphone : sa livraison sera une réussite « vue ici » (AppRating)
      await AppRating.noteOpen([AppRating.orderKey(token: token)]);
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Commande non enregistrée sur le téléphone');
    }
    try {
      await widget.store.saveCustomerDetails(
        CustomerDetails(
          name: _name.text.trim(),
          phone: withCountryCode(_phone.text),
          phone2: phoneOrNull(_phone2.text),
          address: _address.text.trim().isEmpty ? null : _address.text.trim(),
          location: _point,
        ),
      );
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Coordonnées non enregistrées');
    }
    // Prévenu à chaque étape (paiement, préparation, remise) : permission demandée ici
    unawaited(PushService.instance.subscribeOrder(token));
    // Numéro vérifié : la boutique est liée au compte dès cette commande
    // (achats, services et fidélité chez elle dans « Mon espace »)
    unawaited(_account.linkAfterOrder(token));
    if (!mounted) {
      widget.cart.clear();
      return;
    }
    setState(() => _ordered = true);
    // Son livreur sans l'appli : invité depuis le WhatsApp du client (lien de
    // téléchargement, se connecter avec CE numéro) ; la commande l'attend 7 jours
    if (invites) {
      // Échec (pas de WhatsApp) : dit tout de suite, sinon le livreur n'est jamais invité
      unawaited(openExternal(
        context,
        failureMessage: 'WhatsApp ne s’est pas ouvert. Prévenez votre livreur : il installe '
            'ELM Boutique et se connecte avec son numéro, la commande l’attend 7 jours.',
        Uri.parse('https://wa.me/${whatsAppNumber(_livreurPhone.text)}?text=${Uri.encodeComponent(
          livreurInviteMessage(
            livreurName: _livreurName.text.trim(),
            shopName: widget.info.name,
            livreurPhone: withCountryCode(_livreurPhone.text),
          ),
        )}'),
      ));
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ConfirmationScreen(
          order: placed,
          customerName: _name.text.trim(),
          info: widget.info,
          repository: widget.repository,
          store: widget.store,
          alreadySent: alreadySent,
        ),
      ),
    );
    widget.cart.clear();
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.checkout);
    final currency = widget.info.currency;
    return Scaffold(
      appBar: AppBar(title: const Text('Votre commande')),
      body: ListenableBuilder(
        listenable: widget.cart,
        builder: (context, _) {
          if (widget.cart.isEmpty && !_ordered) {
            return _EmptyCart(onContinue: () => Navigator.of(context).pop());
          }
          return Form(
            key: _formKey,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            // Pas de ListView : elle ne construit que les champs proches de l'écran, et
            // validate() ignorait ceux plus bas (adresse, code livreur…)
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionTitle('Panier'),
                  _CartSummary(
                    cart: widget.cart,
                    currency: currency,
                    isDelivery: _delivery == DeliveryType.delivery,
                    deliveryFee: _deliveryFee,
                    awaitingLocation: _info.deliveryPricing.byDistance && _point == null,
                    ownLivreur: _withOwnLivreur,
                  ),
                  const SizedBox(height: 24),
                  const SectionTitle('Vos coordonnées'),
                  TextFormField(
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.next,
                    autofillHints: const [AutofillHints.name],
                    decoration: const InputDecoration(labelText: 'Nom complet', hintText: 'Ex : Amadou Diallo'),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Indiquez votre nom pour la commande.' : null,
                  ),
                  const SizedBox(height: 12),
                  PhoneField(
                    controller: _phone,
                    // Numéro du compte : il se change dans « Mon compte client »
                    readOnly: _account.hasAccount,
                    decoration: InputDecoration(
                      labelText: 'Téléphone (WhatsApp)',
                      hintText: 'Ex : 77 000 00 00',
                      helperText: !_account.hasAccount
                          ? 'Confirmé par un code SMS ou WhatsApp avant la commande'
                          : _phoneVerified == true
                              ? 'Numéro vérifié'
                              : 'À confirmer par un code SMS ou WhatsApp avant la commande',
                      helperMaxLines: 2,
                      suffixIcon: _account.hasAccount
                          ? TextButton(onPressed: _submitting ? null : _changePhone, child: const Text('Changer'))
                          : null,
                      prefixIcon: _phoneVerified == true
                          ? Icon(Icons.verified_rounded, color: Theme.of(context).colorScheme.primary)
                          : null,
                    ),
                    validator: (v) => digitsOnly(v ?? '').length < 9
                        ? 'Numéro incomplet : 9 chiffres minimum, ex. 77 000 00 00.'
                        : examplePhoneError(v),
                  ),
                  const SizedBox(height: 12),
                  PhoneField(
                    controller: _phone2,
                    autofill: false,
                    decoration: const InputDecoration(
                      labelText: 'Second numéro (optionnel)',
                      hintText: 'Ex : 70 000 00 00',
                      helperText: 'Appelé si le premier ne répond pas',
                    ),
                    validator: (v) => validateSecondPhone(v, _phone.text),
                  ),
                  const SizedBox(height: 24),
                  const SectionTitle('Réception'),
                  if (!_canDeliver)
                    const ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.storefront_outlined),
                      title: Text('Retrait en boutique'),
                      subtitle: Text('Cette boutique ne propose pas la livraison pour le moment.'),
                    )
                  else
                    SegmentedButton<DeliveryType>(
                      segments: const [
                        ButtonSegment(
                          value: DeliveryType.pickup,
                          icon: Icon(Icons.storefront_outlined),
                          label: Text('En boutique'),
                        ),
                        ButtonSegment(
                          value: DeliveryType.delivery,
                          icon: Icon(Icons.local_shipping_outlined),
                          label: Text('Livraison'),
                        ),
                      ],
                      selected: {_delivery},
                      onSelectionChanged: (s) => setState(() {
                        _delivery = s.first;
                        // Espèces cachées avec son propre livreur : jamais gardées sélectionnées
                        if (_withOwnLivreur && _payment == PaymentMethod.cash) _payment = PaymentMethod.mobileMoney;
                      }),
                    ),
                  if (_delivery == DeliveryType.delivery) ...[
                    if (!_withOwnLivreur) ...[
                      const SizedBox(height: 12),
                      DeliveryFeeNotice(info: _info, subtotal: widget.cart.total, point: _point),
                    ],
                    const SizedBox(height: 4),
                    // Cas rare : un lien discret, la section ne s'ouvre qu'à la demande
                    _OwnLivreurToggle(
                      on: _ownLivreur,
                      onChanged: _submitting
                          ? null
                          : (on) => setState(() {
                                _ownLivreur = on;
                                // Payé d'avance : le livreur du client n'encaisse pas pour la boutique
                                if (on && _payment == PaymentMethod.cash) _payment = PaymentMethod.mobileMoney;
                              }),
                    ),
                    if (_ownLivreur) ...[
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('Il a un code')),
                          ButtonSegment(value: true, label: Text('Pas encore l’appli')),
                        ],
                        selected: {_livreurWithoutApp},
                        onSelectionChanged: (s) => setState(() => _livreurWithoutApp = s.first),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_ownLivreur && _livreurWithoutApp) ...[
                      TextFormField(
                        controller: _livreurName,
                        textCapitalization: TextCapitalization.words,
                        decoration: const InputDecoration(labelText: 'Nom de votre livreur', hintText: 'Ex : Moussa'),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Indiquez le nom de votre livreur.' : null,
                      ),
                      const SizedBox(height: 12),
                      PhoneField(
                        controller: _livreurPhone,
                        autofill: false,
                        decoration: const InputDecoration(
                          labelText: 'Son numéro',
                          hintText: 'Ex : 77 000 00 00',
                          helperText: 'Après la commande, WhatsApp s’ouvre pour l’inviter. Il installe l’appli '
                              'et se connecte avec ce numéro : votre commande l’attend.',
                          helperMaxLines: 3,
                        ),
                        validator: (v) => digitsOnly(v ?? '').length < 9
                            ? 'Numéro incomplet : 9 chiffres minimum, ex. 77 000 00 00.'
                            : examplePhoneError(v),
                      ),
                    ],
                    if (_ownLivreur && !_livreurWithoutApp) ...[
                      TextFormField(
                        controller: _livreurCode,
                        textCapitalization: TextCapitalization.characters,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'Code livreur ELM',
                          hintText: 'Ex : LV-7K3Q9P',
                          helperText: 'Demandez-le à votre livreur (« Mon code livreur » dans son appli). '
                              'La boutique lui confie la commande une fois payée.',
                          helperMaxLines: 3,
                        ),
                        validator: (v) => normalizeLivreurCode(v ?? '') == null
                            ? 'Code incomplet : « LV- » suivi de 6 lettres ou chiffres, ex. LV-7K3Q9P.'
                            : null,
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _address,
                      textCapitalization: TextCapitalization.sentences,
                      autofillHints: const [AutofillHints.fullStreetAddress],
                      decoration: InputDecoration(
                        labelText: 'Adresse de livraison',
                        hintText: 'Ex : Rue 10, Médina — près de la pharmacie',
                        helperText: _lookingUpAddress ? 'Recherche de l’adresse du point…' : null,
                      ),
                      validator: (v) => (v ?? '').trim().isEmpty ? 'Indiquez l’adresse où livrer la commande.' : null,
                    ),
                    const SizedBox(height: 12),
                    _LocationField(
                      point: _point,
                      fromLastOrder: _savedPointAddress != null,
                      setsFee: _info.deliveryPricing.byDistance,
                      onPick: _submitting ? null : _pickLocation,
                      onRemove: _submitting
                          ? null
                          : () => setState(() {
                                _point = null;
                                _savedPointAddress = null;
                              }),
                    ),
                  ],
                  const SizedBox(height: 24),
                  const SectionTitle('Paiement'),
                  if (_withOwnLivreur) ...[
                    Text(
                      'À régler avant la livraison : la boutique confie la commande à votre livreur une fois payée.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 12),
                  ],
                  for (final option in _paymentOptions(_delivery))
                    if (!(_withOwnLivreur && option.method == PaymentMethod.cash))
                      _ChoiceTile(
                        selected: _payment == option.method,
                        icon: option.icon,
                        title: option.title,
                        subtitle: option.subtitle,
                        onTap: () => setState(() => _payment = option.method),
                      ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _notes,
                    maxLines: 2,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Notes (optionnel)',
                      hintText: 'Instructions spéciales, horaires…',
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          );
        },
      ),
      bottomNavigationBar: ListenableBuilder(
        listenable: widget.cart,
        builder: (context, _) {
          if (widget.cart.isEmpty && !_ordered) return const SizedBox.shrink();
          // Au-dessus du bouton, toujours visible : pourquoi il est grisé, ou pourquoi
          // la commande n'est pas partie (en bas du formulaire, on ne le voyait pas)
          final notice = _ownShop
              ? ownShopMessage
              : _partnerConnected
                  ? _partnerMessage
                  : _submitError;
          return SubmitBar(
            notice: notice,
            button: FilledButton(
              onPressed: _submitting || _partnerConnected || _ownShop ? null : _submit,
              child: _submitting
                  ? const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : Row(
                      children: [
                        Text(_phoneVerified == true ? 'Commander' : 'Vérifier et commander'),
                        const Spacer(),
                        Text(formatCurrency(_total, currency)),
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }
}

/// « J'ai mon propre livreur » : lien tant que c'est fermé, puis en-tête de la
/// section avec « Retirer » pour revenir à la livraison par la boutique.
class _OwnLivreurToggle extends StatelessWidget {
  const _OwnLivreurToggle({required this.on, required this.onChanged});

  final bool on;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!on) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
          onPressed: onChanged == null ? null : () => onChanged!(true),
          icon: const Icon(Icons.delivery_dining_outlined),
          label: const Text('J’ai mon propre livreur'),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Row(
        children: [
          Icon(Icons.delivery_dining_outlined, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Avec mon propre livreur', style: theme.textTheme.titleSmall),
                Text('Vous réglez la livraison directement avec lui', style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          TextButton(
            onPressed: onChanged == null ? null : () => onChanged!(false),
            child: const Text('Retirer'),
          ),
        ],
      ),
    );
  }
}

/// Panier vidé (dernier article retiré ici) : un état normal, pas une erreur.
class _EmptyCart extends StatelessWidget {
  const _EmptyCart({required this.onContinue});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shopping_bag_outlined, size: 48, color: theme.colorScheme.outline),
            const SizedBox(height: 16),
            Text('Votre panier est vide', textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Ajoutez des articles depuis la boutique pour commander.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 24),
            FilledButton(onPressed: onContinue, child: const Text('Continuer mes achats')),
          ],
        ),
      ),
    );
  }
}

/// Refus de create_boutique_order rendu lisible. Les codes techniques
/// (STOCK_INSUFFISANT, QUANTITE_INVALIDE) étaient affichés tels quels ; les autres
/// messages du serveur sont déjà rédigés pour l'acheteur.
@visibleForTesting
String orderErrorMessage(String raw) {
  final stock = RegExp(r'^STOCK_INSUFFISANT:\s*(.+?)\s*\(reste ([-\d.]+)').firstMatch(raw);
  if (stock != null) {
    final left = double.tryParse(stock.group(2)!) ?? 0;
    final name = stock.group(1)!;
    return left <= 0
        ? '« $name » n’est plus en stock. Retirez-le du panier pour commander.'
        : 'Stock insuffisant pour « $name ». Réduisez la quantité dans le panier.';
  }
  if (raw.startsWith('QUANTITE_INVALIDE')) {
    return 'Une quantité du panier n’est pas valide. Retirez l’article puis ajoutez-le à nouveau.';
  }
  // Messages déjà rédigés pour l'acheteur : tout code devant est retiré, même inconnu
  // de cette version (ajouté plus tard côté serveur)
  return raw.replaceFirst(RegExp(r'^[A-Z][A-Z_]+:\s*'), '').trim();
}

/// Invitation envoyée par le client à son livreur qui n'a pas encore l'appli
/// (migration 233) : il se connecte avec CE numéro, la commande l'attend
@visibleForTesting
String livreurInviteMessage({required String livreurName, required String shopName, required String livreurPhone}) =>
    'Bonjour${livreurName.isEmpty ? '' : ' $livreurName'}, j’ai commandé chez ${shopName.trim()} '
    'et je vous ai choisi pour me livrer.\n\n'
    '1. Installez l’appli ELM Boutique : ${AppConfig.downloadPageUrl}\n'
    '2. Ouvrez « Espace partenaire › Connexion livreur par numéro » avec ce numéro ($livreurPhone).\n\n'
    'La commande vous attend 7 jours dans « Mes livraisons ». La livraison se règle entre nous.';

/// Code livreur ELM saisi (« lv 7k3q9p », « LV-7K3Q9P », « 7K3Q9P ») au format du
/// serveur « LV-XXXXXX » (32 signes sans I, O, 0, 1) ; null s'il est incomplet
@visibleForTesting
String? normalizeLivreurCode(String input) {
  var code = input.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');
  if (code.length == 8 && code.startsWith('LV')) code = code.substring(2);
  return RegExp(r'^[A-HJ-NP-Z2-9]{6}$').hasMatch(code) ? 'LV-$code' : null;
}

/// Point de livraison sur la carte : bouton tant qu'aucun point n'est choisi,
/// puis aperçu (toucher l'aperçu ou « Modifier » rouvre la carte)
class _LocationField extends StatelessWidget {
  const _LocationField({
    required this.point,
    required this.onPick,
    required this.onRemove,
    this.fromLastOrder = false,
    this.setsFee = false,
  });

  final DeliveryPoint? point;

  /// Point repris de la dernière commande (retiré si l'adresse change)
  final bool fromLastOrder;

  /// Les frais dépendent de la distance (migration 216)
  final bool setsFee;
  final VoidCallback? onPick;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final point = this.point;
    if (point == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OutlinedButton.icon(
            onPressed: onPick,
            icon: const Icon(Icons.my_location),
            label: const Text('Indiquer ma position sur la carte'),
          ),
          const SizedBox(height: 4),
          Text(
            setsFee
                ? 'Pour connaître vos frais de livraison et guider le livreur.'
                : 'Recommandé : le livreur arrive directement à votre porte.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DeliveryMapPreview(point: point, onTap: onPick),
        Row(
          children: [
            Icon(Icons.check_circle_rounded, size: 18, color: scheme.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(fromLastOrder ? 'Position de votre dernière commande' : 'Position indiquée sur la carte'),
            ),
            TextButton(onPressed: onPick, child: const Text('Modifier')),
            TextButton(onPressed: onRemove, child: const Text('Retirer')),
          ],
        ),
      ],
    );
  }
}

class _PaymentOption {
  const _PaymentOption(this.method, this.icon, this.title, this.subtitle);

  final PaymentMethod method;
  final IconData icon;
  final String title;
  final String subtitle;
}

/// Mêmes libellés que la vitrine web (BoutiqueClient.tsx).
List<_PaymentOption> _paymentOptions(DeliveryType delivery) {
  final isDelivery = delivery == DeliveryType.delivery;
  return [
    _PaymentOption(
      PaymentMethod.cash,
      Icons.payments_outlined,
      isDelivery ? 'À la livraison' : 'Sur place',
      isDelivery ? 'Payez en espèces à la réception' : 'Payez en espèces en boutique',
    ),
    const _PaymentOption(
      PaymentMethod.mobileMoney,
      Icons.phone_android,
      'Mobile Money',
      'Wave, Orange Money…',
    ),
    const _PaymentOption(
      PaymentMethod.paymentLink,
      Icons.chat_outlined,
      'Lien de paiement sécurisé',
      'Lien envoyé sur WhatsApp',
    ),
  ];
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? scheme.primaryContainer : scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(icon, color: selected ? scheme.primary : scheme.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                Icon(
                  selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: selected ? scheme.primary : scheme.outline,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Frais de livraison annoncés dès que le client choisit « Livraison », avec ce
/// qu'il lui manque pour la livraison gratuite.
class DeliveryFeeNotice extends StatelessWidget {
  const DeliveryFeeNotice({super.key, required this.info, required this.subtotal, this.point});

  final BoutiqueInfo info;
  final double subtotal;

  /// Position de livraison choisie : le tarif peut en dépendre (migration 216)
  final DeliveryPoint? point;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pricing = info.deliveryPricing;
    final fee = pricing.feeFor(subtotal, point);
    final freeFrom = pricing.freeFrom;
    final distance = pricing.byDistance ? pricing.distanceTo(point) : null;
    final tooFar = distance != null && pricing.zoneFor(point) == null;
    // Livraison gratuite promise seulement là où elle s'applique
    final eligible = !pricing.byDistance || (distance != null && !tooFar);
    final missing = freeFrom == null || fee == 0 || !eligible ? null : freeFrom - subtotal;
    final details = [
      if (pricing.byDistance && distance == null) ...[
        if (fee != null) 'Indiquez votre position sur la carte : le tarif dépend de la distance.',
        pricing.zonesLabel(info.currency),
      ],
      if (distance != null)
        tooFar
            ? 'Livraison ${distanceLabel(distance)} de la boutique, au-delà de ${kmLabel(pricing.zones.last.km)}.'
            : 'Livraison ${distanceLabel(distance)} de la boutique.',
      if (missing != null && missing > 0)
        'Plus que ${formatCurrency(missing, info.currency)} d’achats pour la livraison gratuite.',
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.local_shipping_outlined, size: 20, color: scheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                switch (fee) {
                  null when pricing.byDistance && distance == null =>
                    'Frais selon la distance : indiquez votre position sur la carte.',
                  null when tooFar => 'Frais de livraison : à voir avec la boutique.',
                  null => 'Frais de livraison non indiqués : à voir avec la boutique.',
                  <= 0 => 'Livraison gratuite',
                  final f => 'Frais de livraison : ${formatCurrency(f, info.currency)}',
                },
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              for (final line in details)
                Text(line, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
      ],
    );
  }
}

class _CartSummary extends StatelessWidget {
  const _CartSummary({
    required this.cart,
    required this.currency,
    required this.isDelivery,
    required this.deliveryFee,
    this.awaitingLocation = false,
    this.ownLivreur = false,
  });

  /// Son propre livreur : la livraison se règle avec lui, pas avec la boutique
  final bool ownLivreur;

  final Cart cart;
  final String currency;
  final bool isDelivery;

  /// null : pas indiqués par la boutique
  final double? deliveryFee;

  /// Frais selon la distance, position pas encore indiquée
  final bool awaitingLocation;

  /// Le dernier « − » retire l'article : « Annuler » le remet à sa place
  void _decrement(BuildContext context, CartLine line) {
    if (line.quantity > 1) {
      cart.decrement(line.key);
      return;
    }
    final index = cart.lines.indexWhere((l) => l.key == line.key);
    cart.decrement(line.key);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('« ${line.name} » retiré du panier'),
          action: SnackBarAction(label: 'Annuler', onPressed: () => cart.reinsert(line, index)),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            for (final line in cart.lines)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(line.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                          Text(
                            formatCurrency(line.unitPrice, currency),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: line.quantity <= 1 ? 'Retirer du panier' : 'Retirer un',
                      onPressed: () => _decrement(context, line),
                      icon: Icon(line.quantity <= 1 ? Icons.delete_outline_rounded : Icons.remove_circle_outline),
                    ),
                    Text('${line.quantity}', style: theme.textTheme.titleMedium),
                    IconButton(
                      tooltip: 'Ajouter un',
                      onPressed: cart.canIncrement(line.key) ? () => cart.increment(line.key) : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                ),
              ),
            const Divider(),
            if (isDelivery)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Row(
                  children: [
                    const Text('Livraison'),
                    const Spacer(),
                    Text(switch (deliveryFee) {
                      null when ownLivreur => 'Avec votre livreur',
                      null => awaitingLocation ? 'Selon la distance' : 'À voir avec la boutique',
                      <= 0 => 'Gratuite',
                      final fee => formatCurrency(fee, currency),
                    }),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Text('Total', style: theme.textTheme.titleMedium),
                  const Spacer(),
                  Text(
                    formatCurrency(cart.total + (deliveryFee ?? 0), currency),
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
