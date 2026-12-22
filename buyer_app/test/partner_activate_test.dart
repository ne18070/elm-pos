import 'dart:convert';

import 'package:elm_boutique/partner/partner_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Ouvrir une boutique dans l'espace partenaire ne doit plus basculer le profil du
/// compte (switch_business), qui change la boutique active du web et de la caisse.
void main() {
  const shop = '11111111-1111-1111-1111-111111111111';
  const other = '22222222-2222-2222-2222-222222222222';
  const json = {'content-type': 'application/json; charset=utf-8'};

  /// Appels reçus par le « serveur » : `rpc:<nom>` ou `update:<table>`
  late List<String> calls;

  Future<PartnerRepository> repo({
    required String effective,
    bool switchRefused = false,
    List<bool> updates = const [],
  }) async {
    calls = [];
    var updateIndex = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path.contains('/rpc/')) {
        final name = path.split('/rpc/').last;
        calls.add('rpc:$name');
        if (name == 'get_user_business_id') {
          return http.Response(jsonEncode(effective), 200, headers: json, request: request);
        }
        if (name == 'switch_business') {
          if (switchRefused) {
            return http.Response(
              jsonEncode({'code': 'P0001', 'message': 'Vous n\'êtes pas membre de cet établissement'}),
              400,
              headers: json,
              request: request,
            );
          }
          effective = shop;
          return http.Response('', 204, request: request);
        }
      }
      if (request.method == 'PATCH') {
        calls.add('update:${path.split('/').last}');
        final ok = updateIndex < updates.length ? updates[updateIndex++] : true;
        return http.Response(jsonEncode(ok ? [{'id': shop}] : []), 200, headers: json, request: request);
      }
      return http.Response('[]', 200, headers: json, request: request);
    });
    final db = SupabaseClient(
      'https://x.test',
      'k',
      httpClient: client,
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    await db.auth.setInitialSession(jsonEncode({
      'access_token': _jwt(),
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': 'r',
      'user': {
        'id': 'u1',
        'aud': 'authenticated',
        'app_metadata': <String, Object>{},
        'user_metadata': <String, Object>{},
        'created_at': '2026-01-01T00:00:00Z',
      },
    }));
    return PartnerRepository(db);
  }

  test('boutique retenue par l’en-tête : aucune bascule du profil', () async {
    final r = await repo(effective: shop);
    await r.activate(shop);
    expect(calls, ['rpc:get_user_business_id']);
  });

  test('serveur sans en-tête (migration 189 absente) : bascule en secours', () async {
    final r = await repo(effective: other);
    await r.activate(shop);
    expect(calls, ['rpc:get_user_business_id', 'rpc:switch_business']);
  });

  test('plus membre : message clair', () async {
    final r = await repo(effective: other, switchRefused: true);
    await expectLater(
      r.activate(shop),
      throwsA(isA<PartnerException>().having((e) => e.message, 'message', contains('plus accessible'))),
    );
  });

  test('fiche boutique : écrite sans bascule quand la RLS suit la boutique affichée', () async {
    final r = await repo(effective: shop);
    await r.setDirectoryListed(shop, false);
    expect(calls, ['rpc:get_user_business_id', 'update:businesses']);
  });

  test('fiche boutique refusée par un serveur sans la migration 258 : bascule puis 2e essai', () async {
    final r = await repo(effective: shop, updates: [false, true]);
    await r.setDirectoryListed(shop, false);
    expect(calls, ['rpc:get_user_business_id', 'update:businesses', 'rpc:switch_business', 'update:businesses']);
  });

  test('fiche boutique refusée même après bascule : refus affiché', () async {
    final r = await repo(effective: shop, updates: [false, false]);
    await expectLater(r.setDirectoryListed(shop, false), throwsA(isA<PartnerException>()));
  });
}

/// Jeton non signé valable une heure (le client ne vérifie que l'expiration)
String _jwt() {
  String part(Map<String, Object> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  final exp = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part({'sub': 'u1', 'exp': exp, 'role': 'authenticated'})}.sig';
}
