import 'package:elm_boutique/data/secure_values.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Trousseau / Keystore simulé ; [failing] : en panne (PlatformException), comme le
/// Keystore de certains Android
class _FakeStorage extends FlutterSecureStorage {
  final data = <String, String>{};
  bool failing = false;

  void _check() {
    if (failing) throw PlatformException(code: 'keystore', message: 'Failed to unwrap key');
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    return data[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    data.remove(key);
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    data.clear();
  }
}

void main() {
  late _FakeStorage storage;
  const key = 'client_app_secret';

  Future<SharedPreferences> start(Map<String, Object> prefs, {Map<String, String> secure = const {}}) async {
    SharedPreferences.setMockInitialValues(prefs);
    storage = _FakeStorage()..data.addAll(secure);
    SecureValues.storage = storage;
    SecureValues.resetForTest();
    return SharedPreferences.getInstance();
  }

  test('mise à jour de l’app : le secret en clair passe dans le trousseau et quitte les préférences', () async {
    final prefs = await start({key: 'abc', SecureValues.installedKey: true});
    expect(await SecureValues.read(key), 'abc');
    expect(storage.data[key], 'abc');
    expect(prefs.getString(key), isNull);
    expect(await SecureValues.read(key), 'abc');
  });

  test('réinstallation (iOS : le trousseau survit) : l’ancien secret est effacé, jamais rouvert', () async {
    final prefs = await start({}, secure: {key: 'ancien'});
    expect(await SecureValues.read(key), isNull);
    expect(storage.data, isEmpty);
    expect(prefs.getBool(SecureValues.installedKey), isTrue);
  });

  test('installation déjà marquée : le trousseau est gardé', () async {
    await start({SecureValues.installedKey: true}, secure: {key: 'actuel'});
    expect(await SecureValues.read(key), 'actuel');
  });

  test('trousseau en panne à la lecture : illisible, pas « absent » (aucun nouveau secret)', () async {
    await start({SecureValues.installedKey: true}, secure: {key: 'actuel'});
    storage.failing = true;
    expect(SecureValues.read(key), throwsA(isA<SecureValueUnavailable>()));
  });

  test('trousseau en panne à l’écriture : la valeur reste en clair, puis passe dans le trousseau', () async {
    final prefs = await start({SecureValues.installedKey: true});
    storage.failing = true;
    await SecureValues.write(key, 'neuf');
    expect(prefs.getString(key), 'neuf');

    storage.failing = false;
    expect(await SecureValues.read(key), 'neuf');
    expect(storage.data[key], 'neuf');
    expect(prefs.getString(key), isNull);
  });

  test('migration ratée : la valeur en clair reste (jamais perdue)', () async {
    final prefs = await start({key: 'abc', SecureValues.installedKey: true});
    storage.failing = true;
    expect(await SecureValues.read(key), 'abc');
    expect(prefs.getString(key), 'abc');
  });

  test('suppression ratée : la valeur supprimée n’est jamais relue, effacée au prochain accès', () async {
    final prefs = await start({SecureValues.installedKey: true}, secure: {key: 'actuel'});
    storage.failing = true;
    await SecureValues.delete(key);
    expect(prefs.getString(key), '');

    storage.failing = false;
    expect(await SecureValues.read(key), isNull);
    expect(storage.data.containsKey(key), isFalse);
    expect(prefs.getString(key), isNull);
  });

  test('écriture réussie : rien en clair', () async {
    final prefs = await start({SecureValues.installedKey: true});
    await SecureValues.write(key, 'neuf');
    expect(storage.data[key], 'neuf');
    expect(prefs.getString(key), isNull);
  });

  test('nouvelle installation sans pouvoir vider le trousseau : rien n’y va pendant ce lancement', () async {
    final prefs = await start({}, secure: {key: 'ancien'});
    storage.failing = true;
    await SecureValues.write(key, 'neuf');
    expect(prefs.getString(key), 'neuf');
    expect(prefs.getBool(SecureValues.installedKey), isNull);
    expect(await SecureValues.read(key), 'neuf');
  });
}
