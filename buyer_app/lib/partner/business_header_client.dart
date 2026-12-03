import 'package:http/http.dart' as http;

/// Client HTTP du client Supabase partenaire : ajoute l'en-tête `x-business-id`
/// (boutique affichée dans l'espace partenaire) aux requêtes PostgREST.
///
/// La RLS (get_user_business_id / get_user_role, migration 189) retient cet
/// établissement si le compte en est membre. Sans lui, elle suivrait
/// users.business_id, partagé avec le web et la caisse : une bascule faite
/// ailleurs viderait les listes de l'app ou bloquerait ses écritures.
class BusinessHeaderClient extends http.BaseClient {
  BusinessHeaderClient._();

  static final instance = BusinessHeaderClient._();

  final http.Client _inner = http.Client();

  /// Boutique affichée ; null = pas d'en-tête (profil, comme avant).
  String? businessId;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final id = businessId;
    if (id != null && request.url.path.contains('/rest/v1/')) {
      request.headers['x-business-id'] = id;
    }
    return _inner.send(request);
  }
}
