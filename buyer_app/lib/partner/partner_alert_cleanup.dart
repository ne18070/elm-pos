import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'partner_models.dart';
import 'partner_repository.dart';

/// Type d'alerte de l'espace partenaire, lu dans le tag de la notification posé par
/// /api/client-push/shop-alert (`shop-order-<id>`, `shop-echec-<id>`, `shop-probleme-<id>`, `livreur-order-<id>`, `shop-rdv-<id>`)
enum PartnerAlertKind { shopOrder, shopFailure, shopProblem, livreurOrder, appointment }

class PartnerAlertTag {
  const PartnerAlertTag(this.kind, this.id);

  final PartnerAlertKind kind;
  final String id;

  static const _prefixes = {
    'shop-order-': PartnerAlertKind.shopOrder,
    'shop-echec-': PartnerAlertKind.shopFailure,
    'shop-probleme-': PartnerAlertKind.shopProblem,
    'livreur-order-': PartnerAlertKind.livreurOrder,
    'shop-rdv-': PartnerAlertKind.appointment,
  };

  /// null pour toute autre notification (suivi client, test, …) : jamais touchée
  static PartnerAlertTag? parse(String? tag) {
    if (tag == null) return null;
    for (final entry in _prefixes.entries) {
      if (tag.startsWith(entry.key)) {
        final id = tag.substring(entry.key.length);
        return id.isEmpty ? null : PartnerAlertTag(entry.value, id);
      }
    }
    return null;
  }

  static String orderTag(String orderId) => 'shop-order-$orderId';
  static String failureTag(String orderId) => 'shop-echec-$orderId';
  static String problemTag(String orderId) => 'shop-probleme-$orderId';
  static String livreurTag(String orderId) => 'livreur-order-$orderId';
}

// Alerte introuvable (null ci-dessous) : [missingIsDone] dit si elle est traitée.
// - partner_alert_states (migration 209) lit toutes les boutiques du compte :
//   absente = supprimée, accès retiré ou confiée à un autre livreur → retirée.
// - Sans elle, la RLS ne renvoie que la boutique affichée : absente peut aussi
//   être l'alerte d'une AUTRE boutique du compte, pas encore traitée. Elle n'est
//   alors retirée que si le compte n'a qu'une boutique.

/// « Nouvelle commande » traitée par la boutique : annulée, remise, ou confiée à un
/// livreur.
bool shopOrderAlertDone(PartnerOrder? order, {required bool missingIsDone}) => order == null
    ? missingIsDone
    : order.isCancelled || order.isHandedOver || (order.isDelivery && order.livreurId != null);

/// « Non livrée » (migration 218) traitée : relancée, confiée à un autre livreur
/// (delivery_failed_at effacé), repartie ou annulée. Colonne absente de la réponse
/// (partner_alert_states d'avant la migration 220) : on ne sait pas, l'alerte reste.
bool shopFailureAlertDone(PartnerOrder? order, {required bool missingIsDone}) =>
    order == null
        ? missingIsDone
        : order.isCancelled ||
            order.deliveryStatus != 'assigned' ||
            (order.canReportDelivery && order.deliveryFailedAt == null);

/// « Commande attribuée » traitée par le livreur : sortie, livrée, annulée, ou
/// retirée (elle ne lui est plus renvoyée).
bool livreurOrderAlertDone(PartnerOrder? order, {required bool missingIsDone}) =>
    order == null ? missingIsDone : order.isCancelled || order.isHandedOver || order.isOutForDelivery;

/// Demande de rendez-vous à laquelle la boutique a répondu
bool appointmentAlertDone(String? status, {required bool missingIsDone}) =>
    status == null ? missingIsDone : status != 'requested';

/// Retire de la barre de notifications (Android) les alertes de l'espace partenaire
/// déjà traitées — dans l'app ou sur le web — ou ouvertes : sinon elles restent, et
/// avec elles le nombre sur l'icône de l'app (le lanceur compte les notifications
/// affichées). iOS n'expose pas les notifications Firebase affichées : la pastille y
/// est effacée à l'ouverture (PushService.clearBadge).
class PartnerAlertCleanup {
  PartnerAlertCleanup._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static Future<bool>? _init;
  static bool _sweeping = false;

  static bool get _supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> _ready() => _init ??= _plugin
      .initialize(settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')))
      .then((ok) => ok ?? true)
      .catchError((Object error) {
        debugPrint('Notifications locales indisponibles : $error');
        return false;
      });

  /// Commande ouverte dans l'app : ses alertes sont vues
  static Future<void> dismissOrder(String orderId) async {
    if (!_supported) return;
    try {
      if (!await _ready()) return;
      final tags = {
        PartnerAlertTag.orderTag(orderId),
        PartnerAlertTag.failureTag(orderId),
        PartnerAlertTag.problemTag(orderId),
        PartnerAlertTag.livreurTag(orderId),
      };
      for (final n in await _plugin.getActiveNotifications()) {
        if (tags.contains(n.tag)) await _plugin.cancel(id: n.id ?? 0, tag: n.tag);
      }
    } catch (error) {
      debugPrint('Notification non retirée : $error');
    }
  }

  /// « À la une » partagé : le résumé du matin (tag `shop-matin-<boutique>`,
  /// migration 260) a servi
  static Future<void> dismissMorningSummary(String businessId) async {
    if (!_supported) return;
    try {
      if (!await _ready()) return;
      final tag = 'shop-matin-$businessId';
      for (final n in await _plugin.getActiveNotifications()) {
        if (n.tag == tag) await _plugin.cancel(id: n.id ?? 0, tag: n.tag);
      }
    } catch (error) {
      debugPrint('Notification non retirée : $error');
    }
  }

  /// Relit l'état des commandes / rendez-vous des alertes affichées et retire celles
  /// déjà traitées. Sans réseau : rien n'est retiré.
  static Future<void> sweep(PartnerRepository repository) async {
    if (!_supported || _sweeping) return;
    _sweeping = true;
    try {
      if (!await _ready()) return;
      final shown = <(ActiveNotification, PartnerAlertTag)>[
        for (final n in await _plugin.getActiveNotifications())
          if (PartnerAlertTag.parse(n.tag) case final tag?) (n, tag),
      ];
      if (shown.isEmpty) return;
      final orderIds = [
        for (final (_, tag) in shown)
          if (tag.kind != PartnerAlertKind.appointment && tag.kind != PartnerAlertKind.shopProblem) tag.id,
      ];
      final problemIds = [
        for (final (_, tag) in shown)
          if (tag.kind == PartnerAlertKind.shopProblem) tag.id,
      ];
      final appointmentIds = [
        for (final (_, tag) in shown)
          if (tag.kind == PartnerAlertKind.appointment) tag.id,
      ];
      // Toutes les boutiques du compte (migration 209) ; sans elle, la boutique affichée
      final states = await repository.alertStates(orderIds, appointmentIds);
      final orders = states?.orders ?? await repository.ordersByIds(orderIds);
      final appointments = states?.appointments ?? await repository.appointmentStatuses(appointmentIds);
      // Problèmes signalés (migration 251) : absent = la boutique a répondu, ou c'est clos
      final awaiting = problemIds.isEmpty ? const <String>{} : await repository.orderProblemsAwaiting(problemIds);
      final missingIsDone = states != null || repository.hasSingleBusiness;
      for (final (n, tag) in shown) {
        final done = switch (tag.kind) {
          PartnerAlertKind.shopOrder => shopOrderAlertDone(orders[tag.id], missingIsDone: missingIsDone),
          PartnerAlertKind.shopFailure => shopFailureAlertDone(orders[tag.id], missingIsDone: missingIsDone),
          PartnerAlertKind.shopProblem => !awaiting.contains(tag.id),
          PartnerAlertKind.livreurOrder => livreurOrderAlertDone(orders[tag.id], missingIsDone: missingIsDone),
          PartnerAlertKind.appointment => appointmentAlertDone(appointments[tag.id], missingIsDone: missingIsDone),
        };
        if (done) await _plugin.cancel(id: n.id ?? 0, tag: n.tag);
      }
    } catch (error) {
      debugPrint('Nettoyage des notifications impossible : $error');
    } finally {
      _sweeping = false;
    }
  }
}
