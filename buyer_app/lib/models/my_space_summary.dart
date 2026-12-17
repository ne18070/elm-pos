import '../data/local_store.dart';
import 'appointment.dart';
import 'my_order.dart';

/// Ce que le client a en cours dans « Mon espace » : commandes pas encore payées ou
/// remises, services (suivis pas encore payés ni annulés, rendez-vous actifs).
/// Sert aux compteurs des onglets, à l'onglet d'ouverture et au point de l'accueil.
class MySpaceSummary {
  const MySpaceSummary({required this.openOrders, required this.openServices});

  static const empty = MySpaceSummary(openOrders: 0, openServices: 0);

  final int openOrders;
  final int openServices;

  bool get hasOpen => openOrders > 0 || openServices > 0;

  /// [removing] : clés retirées à l'écran en attente d'« Annuler » (`order:…`,
  /// `request:…`, `appointment:…`), déjà plus comptées
  factory MySpaceSummary.of({
    required Iterable<MyOrder> orders,
    required Iterable<TrackedRequest> requests,
    required Map<String, TrackedStatus> statuses,
    required Iterable<Appointment> appointments,
    Set<String> removing = const {},
  }) {
    // Suivi sans statut connu : pas encore lu, donc pas terminé (même règle que la
    // relecture des statuts de « Mon espace »)
    final requestsOpen = requests
        .where((r) => !removing.contains('request:${r.token}') && !(statuses[r.token]?.isFinal ?? false))
        .length;
    final appointmentsOpen =
        appointments.where((a) => !removing.contains('appointment:${a.token}') && a.isActive).length;
    return MySpaceSummary(
      openOrders: orders.where((o) => o.isOpen && !removing.contains('order:${o.key}')).length,
      openServices: requestsOpen + appointmentsOpen,
    );
  }

  /// Ce qui est enregistré sur ce téléphone (sans réseau : rapide, pour l'accueil).
  /// Les achats des boutiques liées, lus du serveur dans « Mon espace », n'y sont pas.
  static Future<MySpaceSummary> load(LocalStore store) async {
    final hidden = await store.hiddenOrders();
    return MySpaceSummary.of(
      orders: mergeMyOrders(await store.myOrders(), const [], hidden: hidden),
      requests: await store.trackedRequests(),
      statuses: await store.trackedStatuses(),
      appointments: await store.myAppointments(),
    );
  }

  /// Onglet d'ouverture de « Mon espace » quand rien n'est demandé (notification) :
  /// celui qui a quelque chose en cours, Commandes d'abord
  bool get opensOnServices => openOrders == 0 && openServices > 0;
}
