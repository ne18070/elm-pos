import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elm_boutique/partner/partner_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Téléphone sans réseau : toute connexion échoue comme une résolution DNS ratée.
class _OfflineOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (uri, proxyHost, proxyPort) =>
            throw const SocketException('Failed host lookup');
}

String _expiredSession() {
  String part(Map<String, dynamic> json) => base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  final token = '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part({'sub': 'u1', 'exp': 1000000000})}.c2ln';
  return jsonEncode({
    'access_token': token,
    'refresh_token': 'refresh',
    'token_type': 'bearer',
    'expires_in': 3600,
    'expires_at': 1000000000,
    'user': {
      'id': 'u1',
      'aud': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, dynamic>{},
      'user_metadata': <String, dynamic>{},
    },
  });
}

void main() {
  test('hors ligne, un jeton expiré ne provoque pas d\'erreur non attrapée et la session est conservée', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = _OfflineOverrides();
    addTearDown(() => HttpOverrides.global = null);
    SharedPreferences.setMockInitialValues({'partner_session_v1': _expiredSession()});

    final uncaught = <Object>[];
    late bool pending;
    final done = Completer<void>();
    runZonedGuarded(() async {
      final session = PartnerSession.instance;
      await session.restore();
      // L'erreur du flux arrive après celle de l'appel
      await Future<void>.delayed(const Duration(milliseconds: 50));
      pending = session.restorePending;
      done.complete();
    }, (error, _) => uncaught.add(error));
    await done.future;

    expect(uncaught, isEmpty);
    expect(pending, isTrue);
    expect(await PartnerSession.hasSavedSession(), isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
