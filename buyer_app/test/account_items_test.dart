import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/my_order.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Copie de « Mon espace » sur le compte client (migration 199)
class _RecordingSync implements AccountItemSync {
  final saved = <String>[];
  final removed = <String>[];

  @override
  void itemSaved(AccountItemKind kind, String token, Map<String, Object?> meta) => saved.add('${kind.name}:$token');

  @override
  void itemRemoved(AccountItemKind kind, String token) => removed.add('${kind.name}:$token');
}

MyOrder _order(String token, {int items = 1}) => MyOrder(
      token: token,
      businessName: 'Boutique',
      createdAt: DateTime(2026, 12, 1),
      items: [for (var i = 0; i < items; i++) MyOrderItem(name: 'Article $i', quantity: 1, total: 100)],
      placedInApp: true,
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('une nouvelle commande part sur le compte, pas une mise à jour de statut', () async {
    final store = LocalStore();
    final sync = _RecordingSync();
    store.sync = sync;

    await store.saveMyOrder(_order('a'));
    await store.saveMyOrder(_order('a'));

    expect(sync.saved, ['order:a']);
  });

  test('un suivi ouvert par lien part sur le compte, un ordre de boutique liée non', () async {
    final store = LocalStore();
    final sync = _RecordingSync();
    store.sync = sync;

    await store.rememberTracking(
      TrackedRequest(token: 't1', businessName: 'B', label: 'N° 0001', createdAt: DateTime(2026)),
    );
    await store.syncAccountTrackings([
      TrackedRequest(token: 't2', businessName: 'B', label: 'N° 0002', createdAt: DateTime(2026), fromAccount: true),
    ]);
    await store.forgetTracking('t1');

    expect(sync.saved, ['tracking:t1']);
    expect(sync.removed, ['tracking:t1']);
  });

  test('les articles envoyés au compte sont bornés à 5', () {
    final meta = LocalStore.orderMeta(_order('a', items: 9));
    expect((meta['items'] as List).length, 5);
  });

  test('la restauration ajoute ce qui manque sans le renvoyer au compte', () async {
    final store = LocalStore();
    final sync = _RecordingSync();
    store.sync = sync;
    await store.saveMyOrder(_order('deja-la'));
    sync.saved.clear();

    final added = await store.restoreAccountItems([
      AccountItem(kind: AccountItemKind.order, token: 'deja-la', meta: _order('deja-la').toJson().cast()),
      AccountItem(kind: AccountItemKind.order, token: 'nouvelle', meta: _order('nouvelle').toJson().cast()),
      AccountItem(
        kind: AccountItemKind.tracking,
        token: 't9',
        meta: {'token': 't9', 'business_name': 'B', 'label': 'N° 0009', 'created_at': '2026-11-01T10:00:00'},
      ),
    ]);

    expect(added, 2);
    expect((await store.myOrders()).map((o) => o.token), containsAll(['deja-la', 'nouvelle']));
    final tracked = await store.trackedRequests();
    expect(tracked.single.token, 't9');
    expect(tracked.single.fromAccount, isFalse);
    expect(sync.saved, isEmpty);
  });

  test('un suivi retiré à la main ne revient pas par le compte', () async {
    final store = LocalStore();
    await store.rememberTracking(
      TrackedRequest(token: 't1', businessName: 'B', label: 'N° 0001', createdAt: DateTime(2026)),
    );
    await store.forgetTracking('t1');

    final added = await store.restoreAccountItems([
      const AccountItem(kind: AccountItemKind.tracking, token: 't1', meta: {'token': 't1'}),
    ]);

    expect(added, 0);
    expect(await store.trackedRequests(), isEmpty);
  });

  test('la déconnexion efface les données du client, pas les favoris', () async {
    final store = LocalStore();
    await store.saveCustomerDetails(const CustomerDetails(name: 'Awa Diop', phone: '771234567'));
    await store.saveMyOrder(_order('a'));
    await store.rememberTracking(
      TrackedRequest(token: 't1', businessName: 'B', label: 'N° 0001', createdAt: DateTime(2026)),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('favorite_businesses', '[]');

    await store.clearAccountData();

    expect(await store.customerDetails(), isNull);
    expect(await store.myOrders(), isEmpty);
    expect(await store.trackedRequests(), isEmpty);
    expect(prefs.getString('favorite_businesses'), '[]');
  });
  group('rememberTracking', () {
    TrackedRequest req(String token, DateTime at, {String label = 'N° 0001'}) =>
        TrackedRequest(token: token, businessName: 'B', label: label, createdAt: at);

    test('rouvrir un suivi garde sa date et sa place', () async {
      final store = LocalStore();
      final sync = _RecordingSync();
      store.sync = sync;
      await store.rememberTracking(req('t1', DateTime(2026, 12, 1)));
      await store.rememberTracking(req('t2', DateTime(2026, 12, 2)));

      final entry = await store.rememberTracking(req('t1', DateTime(2026, 12, 10), label: 'Demande n° 1'));

      expect(entry.createdAt, DateTime(2026, 12, 1));
      final list = await store.trackedRequests();
      expect(list.map((r) => r.token), ['t2', 't1']);
      expect(list.last.label, 'Demande n° 1');
      expect(sync.saved, ['tracking:t1', 'tracking:t2']);
    });

    test('la date lue sur le serveur corrige une ancienne date d’ouverture', () async {
      final store = LocalStore();
      final sync = _RecordingSync();
      store.sync = sync;
      await store.rememberTracking(req('t1', DateTime(2026, 12, 10)));

      final entry = await store.rememberTracking(req('t1', DateTime(2026, 11, 3)), knownDate: true);

      expect(entry.createdAt, DateTime(2026, 11, 3));
      expect((await store.trackedRequests()).single.createdAt, DateTime(2026, 11, 3));
      // Copie du compte mise à jour une fois, pas à chaque ouverture
      await store.rememberTracking(req('t1', DateTime(2026, 11, 3)), knownDate: true);
      expect(sync.saved, ['tracking:t1', 'tracking:t1']);
    });

    test('un ordre de boutique liée reste du compte quand on l’ouvre', () async {
      final store = LocalStore();
      final sync = _RecordingSync();
      store.sync = sync;
      await store.syncAccountTrackings([
        TrackedRequest(token: 't2', businessName: 'B', label: 'N° 2', createdAt: DateTime(2026, 11, 1), fromAccount: true),
      ]);

      final entry = await store.rememberTracking(req('t2', DateTime(2026, 11, 1)), knownDate: true);

      expect(entry.fromAccount, isTrue);
      expect(sync.saved, isEmpty);
    });
  });
}
