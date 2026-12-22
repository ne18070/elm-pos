#!/usr/bin/env python3
"""Configure les projets natifs générés par `flutter create` pour la publication.

Usage (depuis buyer_app/, après flutter create) :
    flutter create --org com.elmapp --project-name elm_boutique --platforms android,ios .
    python3 tool/configure_platforms.py

Idempotent : peut être relancé sur des dossiers déjà configurés (ou commités).
Échoue bruyamment si le template Flutter a changé, plutôt que de publier une app mal configurée.
"""
from __future__ import annotations

import os
import plistlib
import re
import shutil
import sys
import uuid
from pathlib import Path

APP_ID = 'com.elmapp.mobile'          # identifiant existant sur Play Store / App Store
APP_NAME = 'ELM Boutique'

# Liens profonds (Universal Links / App Links) — garder aligné avec renderer/lib/mobile-app.ts
LINK_HOSTS = ['www.elm-app.click', 'elm-app.click']
# Domaine des clés d'accès du compte client (relying party WebAuthn) : l'hôte
# principal du site, celui qui sert /.well-known sans redirection
PASSKEY_RP_ID = 'www.elm-app.click'
LINK_PATH_PREFIXES = ['/boutique/', '/services/', '/track/']

# Notifications push iOS : seulement quand l'App ID et le profil de provisioning ont la
# capability « Push Notifications » (variable de dépôt IOS_PUSH_ENABLED=true en CI)
IOS_PUSH_ENABLED = os.environ.get('IOS_PUSH_ENABLED', '').lower() == 'true'

ROOT = Path(__file__).resolve().parent.parent

# Mesure d'usage (Google Analytics pour Firebase, lib/services/analytics.dart) : rien
# pour la publicité. Valeurs par défaut du mode de consentement + identifiants
# publicitaires coupés, écrans comptés par l'app elle-même (noms lisibles, pas
# « MainActivity »).
ANDROID_ANALYTICS_META = {
    'google_analytics_adid_collection_enabled': 'false',
    'google_analytics_default_allow_ad_personalization_signals': 'false',
    'google_analytics_default_allow_ad_storage': 'false',
    'google_analytics_default_allow_ad_user_data': 'false',
    'google_analytics_default_allow_analytics_storage': 'true',
    'google_analytics_automatic_screen_reporting_enabled': 'false',
}
# Permissions publicitaires fusionnées depuis le SDK Analytics : retirées (Play Console
# « identifiant publicitaire : non »)
ANDROID_AD_PERMISSIONS = (
    'com.google.android.gms.permission.AD_ID',
    'android.permission.ACCESS_ADSERVICES_AD_ID',
    'android.permission.ACCESS_ADSERVICES_ATTRIBUTION',
)
IOS_ANALYTICS_PLIST = {
    'GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED': False,
    'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS': False,
    'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_STORAGE': False,
    'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_USER_DATA': False,
    'GOOGLE_ANALYTICS_DEFAULT_ALLOW_ANALYTICS_STORAGE': True,
    'FirebaseAutomaticScreenReportingEnabled': False,
}
# Lu par le podspec de firebase_analytics : pod « FirebaseAnalytics/Core », sans
# AdSupport ni IDFA (pas de demande de suivi App Tracking Transparency). Seulement si le
# plugin passe par CocoaPods : avec Swift Package Manager (par défaut dans Flutter), c'est
# la variable d'environnement FIREBASE_ANALYTICS_WITHOUT_ADID=true du build
# (.github/workflows/mobile-ios.yml) qui choisit FirebaseAnalyticsCore.
IOS_PODFILE_FLAG = '$FirebaseAnalyticsWithoutAdIdSupport = true'


def fail(message: str) -> None:
    sys.exit(f'configure_platforms: {message}')


def configure_crashlytics_build_id() -> None:
    """Identifiant de build Crashlytics, normalement injecté par son plugin Gradle.

    Le SDK Android lit ces ressources au démarrage et plante si elles manquent. Un
    identifiant neuf à chaque configuration (une par build en CI) : Crashlytics regroupe
    les rapports par build. RequireBuildId=false en filet de sécurité, si une version du
    SDK cherchait un autre nom de ressource. Pas de fichier de mapping R8 : les traces
    Dart ne sont pas obfusquées.
    """
    values = ROOT / 'android' / 'app' / 'src' / 'main' / 'res' / 'values'
    if not values.is_dir():
        fail(f'{values} introuvable')
    build_id = uuid.uuid4().hex
    # tools:keep : le SDK lit ces ressources par leur nom (getIdentifier), le réducteur de
    # ressources du build release les supprimerait sinon. Dans tools:keep, les points du
    # nom deviennent des « _ » (nom du champ R), comme dans le fichier du plugin.
    keep = ','.join([
        '@string/com_google_firebase_crashlytics_mapping_file_id',
        '@string/com_crashlytics_android_build_id',
        '@bool/com_crashlytics_RequireBuildId',
    ])
    (values / 'crashlytics_build_id.xml').write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!-- Généré par tool/configure_platforms.py (remplace le plugin Gradle Crashlytics) -->\n'
        f'<resources xmlns:tools="http://schemas.android.com/tools" tools:keep="{keep}">\n'
        f'    <string name="com.google.firebase.crashlytics.mapping_file_id" translatable="false">{build_id}</string>\n'
        f'    <string name="com.crashlytics.android.build_id" translatable="false">{build_id}</string>\n'
        '    <bool name="com.crashlytics.RequireBuildId">false</bool>\n'
        '</resources>\n',
        encoding='utf-8',
    )


def android_firebase_values() -> dict[str, str] | None:
    """Configuration Firebase Android lue dans l'environnement (mêmes variables que les
    --dart-define, mêmes règles que AppConfig.isPushConfigured). None si absente ou
    invalide : l'app fonctionne alors sans Firebase."""
    app_id = os.environ.get('FIREBASE_ANDROID_APP_ID', '').strip()
    api_key = os.environ.get('FIREBASE_API_KEY', '').strip()
    sender = os.environ.get('FIREBASE_MESSAGING_SENDER_ID', '').strip()
    project = os.environ.get('FIREBASE_PROJECT_ID', '').strip()
    match = re.fullmatch(r'1:(\d+):android:[0-9a-f]+', app_id)
    if not (
        match
        and match.group(1) == sender
        and re.fullmatch(r'AIza[0-9A-Za-z_\-]{35}', api_key)
        and re.fullmatch(r'[a-z0-9][a-z0-9\-]{3,}', project)
    ):
        return None
    return {
        'google_app_id': app_id,
        'google_api_key': api_key,
        'gcm_defaultSenderId': sender,
        'project_id': project,
    }


def configure_firebase_resources() -> bool:
    """Configuration Firebase dans les ressources Android, comme le plugin google-services
    (qu'on n'utilise pas). Google Analytics enregistre ses premiers événements
    (first_open, session_start) AVANT le code Dart et y cherche l'identifiant de l'app :
    sans ces ressources, ils seraient perdus ou rangés sous un mauvais identifiant.
    Firebase s'initialise alors aussi en natif au démarrage, avec les mêmes valeurs que
    FirebaseSetup (lib/services/firebase_setup.dart reprend cette app)."""
    values_dir = ROOT / 'android' / 'app' / 'src' / 'main' / 'res' / 'values'
    if not values_dir.is_dir():
        fail(f'{values_dir} introuvable')
    target = values_dir / 'firebase_config.xml'
    values = android_firebase_values()
    if values is None:
        # Build sans Firebase : pas de reste d'une configuration précédente
        target.unlink(missing_ok=True)
        return False
    keep = ','.join(f'@string/{name}' for name in values)
    lines = ''.join(
        f'    <string name="{name}" translatable="false">{value}</string>\n' for name, value in values.items()
    )
    target.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!-- Généré par tool/configure_platforms.py (remplace le plugin google-services) -->\n'
        f'<resources xmlns:tools="http://schemas.android.com/tools" tools:keep="{keep}">\n'
        f'{lines}'
        '</resources>\n',
        encoding='utf-8',
    )
    return True


def configure_android_analytics(xml: str) -> str:
    """Réglages de confidentialité de Google Analytics dans le manifeste."""
    if 'xmlns:tools=' not in xml:
        xml, n = re.subn(r'<manifest ', '<manifest xmlns:tools="http://schemas.android.com/tools" ', xml, count=1)
        if n != 1:
            fail('balise <manifest> introuvable dans AndroidManifest.xml')
    for permission in ANDROID_AD_PERMISSIONS:
        line = f'<uses-permission android:name="{permission}" tools:node="remove"/>'
        if line not in xml:
            xml = re.sub(r'(<manifest[^>]*>)', r'\1\n    ' + line, xml, count=1)
    missing = [
        f'        <meta-data android:name="{name}" android:value="{value}"/>\n'
        for name, value in ANDROID_ANALYTICS_META.items()
        if f'android:name="{name}"' not in xml
    ]
    if missing:
        if '</application>' not in xml:
            fail('</application> introuvable dans AndroidManifest.xml')
        xml = xml.replace(
            '</application>',
            '    <!-- elm: analytics (aucune donnée publicitaire) -->\n' + ''.join(missing) + '    </application>',
            1,
        )
    return xml


def configure_android() -> None:
    gradle = ROOT / 'android' / 'app' / 'build.gradle.kts'
    if not gradle.exists():
        fail(f'{gradle} introuvable (template Groovy ? lancer flutter create avec un Flutter récent)')
    src = gradle.read_text(encoding='utf-8')

    src, n = re.subn(r'applicationId = "[^"]*"', f'applicationId = "{APP_ID}"', src)
    if n != 1:
        fail('applicationId introuvable dans build.gradle.kts')

    if '// elm: release signing' not in src:
        src = (
            '// elm: release signing — android/key.properties est écrit par la CI\n'
            'import java.io.FileInputStream\n'
            'import java.util.Properties\n\n'
            + src
        )
        src = src.replace(
            'android {',
            'val keystoreProperties = Properties()\n'
            'val keystorePropertiesFile = rootProject.file("key.properties")\n'
            'if (keystorePropertiesFile.exists()) {\n'
            '    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n'
            '}\n\n'
            'android {',
            1,
        )
        signing_block = (
            '    signingConfigs {\n'
            '        create("release") {\n'
            '            if (keystorePropertiesFile.exists()) {\n'
            '                keyAlias = keystoreProperties["keyAlias"] as String\n'
            '                keyPassword = keystoreProperties["keyPassword"] as String\n'
            '                storeFile = file(keystoreProperties["storeFile"] as String)\n'
            '                storePassword = keystoreProperties["storePassword"] as String\n'
            '            }\n'
            '        }\n'
            '    }\n\n'
            '    buildTypes {'
        )
        if '    buildTypes {' not in src:
            fail('bloc buildTypes introuvable dans build.gradle.kts')
        src = src.replace('    buildTypes {', signing_block, 1)
        debug_signing = 'signingConfig = signingConfigs.getByName("debug")'
        if debug_signing not in src:
            fail('signingConfig debug introuvable dans le buildType release')
        src = src.replace(
            debug_signing,
            'signingConfig = if (keystorePropertiesFile.exists()) '
            'signingConfigs.getByName("release") else signingConfigs.getByName("debug")',
            1,
        )
    # ota_update (mise à jour dans l'app) : core library desugaring requis
    if 'isCoreLibraryDesugaringEnabled' not in src:
        src, n = re.subn(r'(compileOptions \{\n)', r'\1        isCoreLibraryDesugaringEnabled = true\n', src, count=1)
        if n != 1:
            fail('bloc compileOptions introuvable dans build.gradle.kts')
    if 'coreLibraryDesugaring(' not in src:
        src += '\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")\n}\n'
    # Crashlytics (rapports de plantage) — SANS le plugin Gradle : il exige le plugin
    # google-services (« Google-Services plugin not found » à la création de la tâche
    # uploadCrashlyticsMappingFile), or la config Firebase passe par --dart-define, sans
    # google-services.json. Le plugin ne servait qu'à injecter l'identifiant de build que
    # le SDK Android exige au démarrage : on l'écrit nous-mêmes (configure_crashlytics_build_id).
    # Retrait de l'ancienne version de ce script (dossiers android/ déjà configurés) :
    src = src.replace('    id("com.google.firebase.crashlytics")\n', '')
    src = re.sub(
        r'\n// elm: crashlytics[^\n]*\n'
        r'tasks\.matching \{ it\.name\.startsWith\("uploadCrashlyticsMappingFile"\) \}'
        r'\.configureEach \{ enabled = false \}\n',
        '\n',
        src,
    )
    gradle.write_text(src, encoding='utf-8')

    settings = ROOT / 'android' / 'settings.gradle.kts'
    if settings.exists():
        settings_src = settings.read_text(encoding='utf-8')
        cleaned = re.sub(r' *id\("com\.google\.firebase\.crashlytics"\)[^\n]*\n', '', settings_src)
        if cleaned != settings_src:
            settings.write_text(cleaned, encoding='utf-8')

    configure_crashlytics_build_id()
    firebase_resources = configure_firebase_resources()

    manifest = ROOT / 'android' / 'app' / 'src' / 'main' / 'AndroidManifest.xml'
    xml = manifest.read_text(encoding='utf-8')
    xml, n = re.subn(r'android:label="[^"]*"', f'android:label="{APP_NAME}"', xml, count=1)
    if n != 1:
        fail('android:label introuvable dans AndroidManifest.xml')
    # Le template ne déclare INTERNET que pour debug/profile : indispensable en release (Supabase)
    if 'android.permission.INTERNET' not in xml:
        xml = re.sub(
            r'(<manifest[^>]*>)',
            r'\1\n    <uses-permission android:name="android.permission.INTERNET"/>',
            xml,
            count=1,
        )
    # Notifications push (Android 13+) : sans cette permission dans le manifeste,
    # requestPermission() échoue sans afficher la demande. firebase_messaging la déclare
    # normalement ; on la garantit ici plutôt que de dépendre de la fusion du plugin.
    if 'android.permission.POST_NOTIFICATIONS' not in xml:
        xml = re.sub(
            r'(<manifest[^>]*>)',
            r'\1\n    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>',
            xml,
            count=1,
        )
    # Commande en livraison : « Ma position » sur la carte (geolocator ne déclare pas
    # ces permissions). Demandées au moment du toucher, jamais en arrière-plan.
    # Espace partenaire « Inviter mes clients » : lecture seule des contacts
    # (flutter_contacts ne déclare rien), comparés sur le téléphone, jamais envoyés.
    for permission in ('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'READ_CONTACTS'):
        if f'android.permission.{permission}' not in xml:
            xml = re.sub(
                r'(<manifest[^>]*>)',
                rf'\1\n    <uses-permission android:name="android.permission.{permission}"/>',
                xml,
                count=1,
            )
    # App Links vérifiés : /boutique et /services s'ouvrent dans l'app. Le deep linking
    # Flutter par défaut est coupé, c'est le plugin app_links qui reçoit les liens.
    if 'elm: app links' not in xml:
        lines = [
            # 1re ligne insérée à la place de </activity>, qui garde son indentation (8 espaces)
            '    <!-- elm: app links -->',
            '            <meta-data android:name="flutter_deeplinking_enabled" android:value="false"/>',
            '            <intent-filter android:autoVerify="true">',
            '                <action android:name="android.intent.action.VIEW"/>',
            '                <category android:name="android.intent.category.DEFAULT"/>',
            '                <category android:name="android.intent.category.BROWSABLE"/>',
        ]
        for host in LINK_HOSTS:
            for prefix in LINK_PATH_PREFIXES:
                lines.append(
                    f'                <data android:scheme="https" android:host="{host}" '
                    f'android:pathPrefix="{prefix}"/>'
                )
        lines.append('            </intent-filter>')
        if '</activity>' not in xml:
            fail('</activity> introuvable dans AndroidManifest.xml')
        xml = xml.replace('</activity>', '\n'.join(lines) + '\n        </activity>', 1)
    # Mise à jour dans l'app (ota_update) : l'APK téléchargé est remis à l'installateur
    # Android via ce FileProvider ; l'utilisateur confirme l'installation (aucune
    # installation silencieuse possible hors Play Store).
    if 'android.permission.REQUEST_INSTALL_PACKAGES' not in xml:
        xml = re.sub(
            r'(<manifest[^>]*>)',
            r'\1\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>',
            xml,
            count=1,
        )
    if 'OtaUpdateFileProvider' not in xml:
        provider = (
            '    <provider\n'
            '            android:name="sk.fourq.otaupdate.OtaUpdateFileProvider"\n'
            '            android:authorities="${applicationId}.ota_update_provider"\n'
            '            android:exported="false"\n'
            '            android:grantUriPermissions="true">\n'
            '            <meta-data\n'
            '                android:name="android.support.FILE_PROVIDER_PATHS"\n'
            '                android:resource="@xml/filepaths" />\n'
            '        </provider>\n'
        )
        if '</application>' not in xml:
            fail('</application> introuvable dans AndroidManifest.xml')
        xml = xml.replace('</application>', provider + '    </application>', 1)
    # Aucune sauvegarde des données de l'app (Google Drive, transfert vers un nouveau
    # téléphone) : le secret du compte client et la session partenaire y étaient copiés,
    # et un téléphone restauré devenait un clone du compte (sans code de transfert ni
    # avis aux autres téléphones). Ils sont maintenant dans le Keystore
    # (lib/data/secure_values.dart), dont les clés ne se restaurent pas : une copie
    # restaurée serait de toute façon illisible (« Failed to unwrap key »).
    # allowBackup="false" ne coupe que la sauvegarde cloud à partir d'Android 12 : le
    # transfert d'appareil à appareil est exclu par dataExtractionRules.
    # Le compte client se retrouve sur un nouveau téléphone par code de transfert, code
    # de secours, clé d'accès ou SMS ; « Mon espace » revient avec le compte.
    backup_attributes = {
        'android:allowBackup': 'false',
        'android:fullBackupContent': 'false',
        'android:dataExtractionRules': '@xml/data_extraction_rules',
    }
    for name, value in backup_attributes.items():
        if f'{name}=' in xml:
            xml = re.sub(rf'{re.escape(name)}="[^"]*"', f'{name}="{value}"', xml, count=1)
        else:
            xml, n = re.subn(r'<application\b', f'<application\n        {name}="{value}"', xml, count=1)
            if n != 1:
                fail('balise <application> introuvable dans AndroidManifest.xml')
    xml = configure_android_analytics(xml)
    manifest.write_text(xml, encoding='utf-8')
    xml_dir = ROOT / 'android' / 'app' / 'src' / 'main' / 'res' / 'xml'
    xml_dir.mkdir(parents=True, exist_ok=True)
    excluded = ''.join(
        f'        <exclude domain="{domain}" path="."/>\n'
        for domain in ('root', 'file', 'database', 'sharedpref', 'external')
    )
    (xml_dir / 'data_extraction_rules.xml').write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!-- Généré par tool/configure_platforms.py : aucune donnée de l\'app ne quitte le téléphone -->\n'
        '<data-extraction-rules>\n'
        f'    <cloud-backup>\n{excluded}    </cloud-backup>\n'
        f'    <device-transfer>\n{excluded}    </device-transfer>\n'
        '</data-extraction-rules>\n',
        encoding='utf-8',
    )
    filepaths = ROOT / 'android' / 'app' / 'src' / 'main' / 'res' / 'xml' / 'filepaths.xml'
    filepaths.parent.mkdir(parents=True, exist_ok=True)
    filepaths.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<paths xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <files-path name="internal_apk_storage" path="ota_update/"/>\n'
        '</paths>\n',
        encoding='utf-8',
    )
    print(f'android: applicationId={APP_ID}, label={APP_NAME}, signature release, INTERNET, POST_NOTIFICATIONS, '
          'location, contacts, app links, in-app update (ota_update), no backup, analytics without ad id, '
          f'firebase resources={firebase_resources}')


def configure_ios() -> None:
    pbxproj = ROOT / 'ios' / 'Runner.xcodeproj' / 'project.pbxproj'
    if not pbxproj.exists():
        fail(f'{pbxproj} introuvable')
    project = pbxproj.read_text(encoding='utf-8')
    # Runner (+ RunnerTests) : quel que soit l'identifiant dérivé de --org/--project-name
    project = re.sub(
        r'PRODUCT_BUNDLE_IDENTIFIER = com\.elmapp\.[A-Za-z0-9_]+((?:\.RunnerTests)?);',
        lambda m: f'PRODUCT_BUNDLE_IDENTIFIER = {APP_ID}{m.group(1)};',
        project,
    )
    if f'PRODUCT_BUNDLE_IDENTIFIER = {APP_ID};' not in project:
        fail('PRODUCT_BUNDLE_IDENTIFIER de Runner introuvable dans project.pbxproj')
    pbxproj.write_text(project, encoding='utf-8')

    info_path = ROOT / 'ios' / 'Runner' / 'Info.plist'
    with info_path.open('rb') as f:
        info = plistlib.load(f)
    info['CFBundleDisplayName'] = APP_NAME
    # HTTPS standard uniquement → exemption, évite la question de conformité à chaque build
    info['ITSAppUsesNonExemptEncryption'] = False
    # Liens reçus par le plugin app_links, pas par le routeur Flutter
    info['FlutterDeepLinkingEnabled'] = False
    # Espace partenaire : photo produit (image_picker) et scan du code client au
    # comptoir (mobile_scanner) — sans ces textes, iOS ferme l'app
    info['NSCameraUsageDescription'] = (
        'Prenez en photo vos produits et scannez le code client de vos clients au comptoir.'
    )
    info['NSPhotoLibraryUsageDescription'] = (
        'Choisissez la photo d’un produit à afficher dans votre boutique ELM.'
    )
    # Partage d'un produit : « Enregistrer l'image » de la feuille de partage iOS
    # ferme l'app sans ce texte
    info['NSPhotoLibraryAddUsageDescription'] = (
        'Enregistrez la photo d’un produit partagé dans vos photos.'
    )
    # Commande en livraison : « Ma position » sur la carte (geolocator) — sans ce
    # texte, iOS refuse la demande de position
    location_text = (
        'Trouvez les boutiques proches de vous, indiquez votre position sur la carte '
        'pour être livré à votre porte et, si vous êtes livreur, enregistrez le lieu de '
        'chaque livraison.'
    )
    info['NSLocationWhenInUseUsageDescription'] = location_text
    # Jamais demandée (position « en cours d'utilisation » seulement), mais le plugin
    # référence l'API : App Store Connect signale l'envoi sans ce texte (ITMS-90683)
    info['NSLocationAlwaysAndWhenInUseUsageDescription'] = location_text
    # Espace partenaire « Inviter mes clients » (flutter_contacts)
    info['NSContactsUsageDescription'] = (
        'Retrouvez vos clients dans vos contacts pour les inviter dans votre boutique. '
        'Vos contacts restent sur ce téléphone.'
    )
    # Mesure d'usage : rien pour la publicité, écrans comptés par l'app
    info.update(IOS_ANALYTICS_PLIST)
    if IOS_PUSH_ENABLED:
        modes = info.setdefault('UIBackgroundModes', [])
        if 'remote-notification' not in modes:
            modes.append('remote-notification')
    with info_path.open('wb') as f:
        plistlib.dump(info, f)

    # Universal Links : nécessite la capability « Associated Domains » sur l'App ID
    # et un profil de provisioning régénéré après l'avoir activée.
    # Push (IOS_PUSH_ENABLED=true) : idem avec la capability « Push Notifications ».
    # webcredentials : clés d'accès (passkeys) du compte client, rattachées à
    # PASSKEY_RP_ID (même valeur que CLIENT_PASSKEY_RP_ID côté web) ; le fichier
    # apple-app-site-association du site déclare l'app pour ce domaine.
    entitlement_values = {
        'com.apple.developer.associated-domains': [f'applinks:{host}' for host in LINK_HOSTS]
        + [f'webcredentials:{PASSKEY_RP_ID}'],
    }
    if IOS_PUSH_ENABLED:
        entitlement_values['aps-environment'] = 'production'
    entitlements = ROOT / 'ios' / 'Runner' / 'Runner.entitlements'
    with entitlements.open('wb') as f:
        plistlib.dump(entitlement_values, f)
    project = pbxproj.read_text(encoding='utf-8')
    if 'CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;' not in project:
        # Configurations Debug / Release / Profile de la cible Runner (pas RunnerTests)
        project, n = re.subn(
            r'([ \t]*)(PRODUCT_BUNDLE_IDENTIFIER = ' + re.escape(APP_ID) + r';)',
            lambda m: f'{m.group(1)}CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;\n{m.group(1)}{m.group(2)}',
            project,
        )
        if n == 0:
            fail("impossible d'ajouter CODE_SIGN_ENTITLEMENTS à la cible Runner")
        pbxproj.write_text(project, encoding='utf-8')
    configure_ios_podfile()
    print(f'ios: bundle={APP_ID}, CFBundleDisplayName={APP_NAME}, ITSAppUsesNonExemptEncryption=false, '
          f'associated domains={LINK_HOSTS}, push={IOS_PUSH_ENABLED}, analytics without IDFA')


def flutter_root() -> Path:
    env = os.environ.get('FLUTTER_ROOT')
    if env:
        return Path(env)
    flutter = shutil.which('flutter')
    if not flutter:
        fail('flutter introuvable (FLUTTER_ROOT absent du PATH)')
    return Path(flutter).resolve().parent.parent


def configure_ios_podfile() -> None:
    """Podfile avec IOS_PODFILE_FLAG. `flutter create` n'écrit pas de Podfile : le
    premier `flutter build ios` le copie de son modèle, sans ce réglage, et il serait
    trop tard. On écrit donc le même modèle nous-mêmes avant (Flutter garde un Podfile
    existant)."""
    podfile = ROOT / 'ios' / 'Podfile'
    if podfile.exists():
        src = podfile.read_text(encoding='utf-8')
    else:
        template = flutter_root() / 'packages' / 'flutter_tools' / 'templates' / 'cocoapods' / 'Podfile-ios'
        if not template.exists():
            fail(f'modèle de Podfile introuvable : {template}')
        src = template.read_text(encoding='utf-8')
    if IOS_PODFILE_FLAG not in src:
        src = (
            '# elm: Google Analytics sans IDFA (pod FirebaseAnalytics/Core, pas d\'AdSupport)\n'
            f'{IOS_PODFILE_FLAG}\n\n' + src
        )
    podfile.write_text(src, encoding='utf-8')


# Permissions d'installation déclarées par ota_update : interdites dans une app
# distribuée par Google Play (elle ne se met à jour que par Play — règle « Device and
# Network Abuse » ; REQUEST_INSTALL_PACKAGES est une permission restreinte).
PLAY_REMOVED_PERMISSIONS = (
    'android.permission.REQUEST_INSTALL_PACKAGES',
    'android.permission.INSTALL_PACKAGES',
    'android.permission.WRITE_EXTERNAL_STORAGE',
)


def configure_android_play() -> None:
    """Build Google Play (AAB) : à lancer APRÈS configure_android, juste avant
    `flutter build appbundle`. Retire l'installateur de l'APK du site (FileProvider,
    permissions d'installation, y compris celles fusionnées depuis ota_update).
    L'app sait qu'elle vient de Play (--dart-define=ELM_DISTRIBUTION=play) et passe
    alors par les mises à jour Play (in_app_update)."""
    manifest = ROOT / 'android' / 'app' / 'src' / 'main' / 'AndroidManifest.xml'
    xml = manifest.read_text(encoding='utf-8')
    if 'xmlns:tools=' not in xml:
        xml, n = re.subn(r'<manifest ', '<manifest xmlns:tools="http://schemas.android.com/tools" ', xml, count=1)
        if n != 1:
            fail('balise <manifest> introuvable dans AndroidManifest.xml')
    xml = re.sub(
        r'\n\s*<uses-permission android:name="android\.permission\.REQUEST_INSTALL_PACKAGES"/>', '', xml
    )
    xml = re.sub(r'\n\s*<provider\s+android:name="sk\.fourq\.otaupdate\.OtaUpdateFileProvider".*?</provider>',
                 '', xml, flags=re.S)
    for permission in PLAY_REMOVED_PERMISSIONS:
        line = f'<uses-permission android:name="{permission}" tools:node="remove"/>'
        if line not in xml:
            xml = re.sub(r'(<manifest[^>]*>)', r'\1\n    ' + line, xml, count=1)
    manifest.write_text(xml, encoding='utf-8')
    print('android-play: permissions d\'installation retirees, FileProvider ota_update retire'
          .encode('ascii', 'replace').decode())


if __name__ == '__main__':
    targets = sys.argv[1:] or ['android', 'ios']
    if 'android' in targets:
        configure_android()
    if 'android-play' in targets:
        configure_android_play()
    if 'ios' in targets:
        configure_ios()
