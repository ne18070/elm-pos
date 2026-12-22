import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'config.dart';
import 'data/boutique_repository.dart';
import 'data/client_account.dart';
import 'data/local_store.dart';
import 'data/offline_cache.dart';
import 'partner/partner_session.dart';
import 'services/analytics.dart';
import 'services/crash_reporting.dart';
import 'services/push_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (!AppConfig.isConfigured) {
    runApp(const _MissingConfigApp());
    return;
  }

  // Rapports de plantage en premier : une erreur dès le démarrage est aussi remontée
  await CrashReporting.init();
  // Mesure d'usage (sans donnée personnelle, coupée en debug)
  await Analytics.init();

  await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);

  final repository = BoutiqueRepository(Supabase.instance.client, cache: OfflineCache());
  final store = LocalStore();
  // Compte client (code montré au comptoir) — chargé avant les notifications,
  // qui lui transmettent le jeton FCM
  ClientAccount.instance = ClientAccount(Supabase.instance.client, store);
  await ClientAccount.instance.load();
  await PartnerSession.loadLivreurOnly();
  Analytics.setSpace(PartnerSession.livreurOnly.value
      ? AnalyticsSpace.livreur
      : PartnerSession.teamHome.value
          ? AnalyticsSpace.partenaire
          : AnalyticsSpace.client);
  // Sans configuration Firebase : no-op, l'app fonctionne sans notifications
  PushService.instance = PushService(repository, store, scaffoldMessengerKey);
  await PushService.instance.init();

  runApp(ElmBoutiqueApp(repository: repository, store: store));
}

/// Build lancé sans --dart-define : message explicite plutôt qu'un crash au démarrage.
class _MissingConfigApp extends StatelessWidget {
  const _MissingConfigApp();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Configuration manquante : lancez avec\n'
              '--dart-define=SUPABASE_URL=… --dart-define=SUPABASE_ANON_KEY=…',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}
