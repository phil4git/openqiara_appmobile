import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:openqiara_app/models/app_settings.dart';
import 'package:openqiara_app/models/openqiara_models.dart';
import 'package:openqiara_app/providers/app_providers.dart';
import 'package:openqiara_app/services/ip_resolver_client.dart';
import 'package:openqiara_app/services/notification_service.dart';
import 'package:openqiara_app/services/openqiara_client.dart';
import 'package:openqiara_app/services/settings_storage.dart';
import 'package:openqiara_app/ui/dashboard_screen.dart';
import 'package:openqiara_app/ui/sensor_pairing_screen.dart';
import 'package:openqiara_app/ui/settings_screen.dart';
import 'package:openqiara_app/ui/widgets/alarm_card.dart';
import 'package:openqiara_app/ui/widgets/camera_sensor_card.dart';
import 'package:openqiara_app/ui/widgets/camera_startup_countdown.dart';
import 'package:openqiara_app/ui/widgets/camera_tile_card.dart';
import 'package:openqiara_app/ui/widgets/room_group_section.dart';
import 'package:openqiara_app/ui/widgets/sensor_card.dart';

class _FakeSettingsStorage extends SettingsStorage {
  AppSettings _stored = const AppSettings.empty();

  @override
  Future<AppSettings> load() async => _stored;

  @override
  Future<void> save(AppSettings settings) async {
    _stored = settings;
  }

  @override
  Future<void> clear() async {
    _stored = const AppSettings.empty();
  }
}

class _FakeOpenQiaraNotifier extends OpenQiaraNotifier {
  final AlarmStatus? initialAlarm;
  final SirenConfigState initialSirenConfig;
  final ServerStatus? initialStatus;
  final bool initialWebUiEnabled;
  final bool initialHomeKitEnabled;
  final bool initialCameraUpsideDown;
  bool? lastAutoUpdate;
  bool? lastWebUiEnabled;
  bool? lastHomeKitEnabled;
  bool? lastCameraUpsideDown;
  String? lastNewPassword;
  bool rebooted = false;
  ({int arming, int pending, int wail})? lastSirenTimings;
  bool? lastDelayBeeps;
  bool? lastSirenDisabled;
  bool sirenTested = false;

  _FakeOpenQiaraNotifier({
    this.initialAlarm = const AlarmStatus(state: AlarmStateValue.disarmed),
    this.initialSirenConfig = const SirenConfigState(
      armingDelaySeconds: 30,
      pendingDelaySeconds: 20,
      wailDurationSeconds: 180,
      sirenSounds: 'all',
    ),
    this.initialStatus = const ServerStatus(
      uptime: 3600,
      mqttConnected: true,
      sensorCount: 2,
      version: 'v1.4.2',
    ),
    this.initialWebUiEnabled = true,
    this.initialHomeKitEnabled = false,
    this.initialCameraUpsideDown = false,
  });

  @override
  OpenQiaraState build() {
    return OpenQiaraState(
      connection: ConnectionStatus.connected,
      status: initialStatus,
      alarm: initialAlarm,
      sirenConfig: initialSirenConfig,
      autoUpdateEnabled: false,
      webUiEnabled: initialWebUiEnabled,
      homeKitEnabled: initialHomeKitEnabled,
      cameraUpsideDown: initialCameraUpsideDown,
    );
  }

  @override
  Future<void> setAutoUpdate(bool enabled) async {
    lastAutoUpdate = enabled;
    state = state.copyWith(autoUpdateEnabled: enabled);
  }

  @override
  Future<bool> setWebUiEnabled(bool enabled) async {
    lastWebUiEnabled = enabled;
    state = state.copyWith(webUiEnabled: enabled);
    return true;
  }

  @override
  Future<void> setHomeKitEnabled(bool enabled) async {
    lastHomeKitEnabled = enabled;
    state = state.copyWith(homeKitEnabled: enabled);
  }

  @override
  Future<void> setCameraUpsideDown(bool upsideDown) async {
    lastCameraUpsideDown = upsideDown;
    state = state.copyWith(cameraUpsideDown: upsideDown);
  }

  @override
  Future<void> changeAdminPassword(String newPassword) async {
    lastNewPassword = newPassword;
  }

  @override
  Future<void> rebootCamera() async {
    rebooted = true;
  }

  @override
  Future<void> updateSirenTimings({
    required int armingDelaySeconds,
    required int pendingDelaySeconds,
    required int wailDurationSeconds,
  }) async {
    lastSirenTimings = (
      arming: armingDelaySeconds,
      pending: pendingDelaySeconds,
      wail: wailDurationSeconds,
    );
    state = state.copyWith(
      sirenConfig: state.sirenConfig.copyWith(
        armingDelaySeconds: armingDelaySeconds,
        pendingDelaySeconds: pendingDelaySeconds,
        wailDurationSeconds: wailDurationSeconds,
      ),
    );
  }

  @override
  Future<void> setSirenDelayBeeps(bool enabled) async {
    lastDelayBeeps = enabled;
    state = state.copyWith(
      sirenConfig: state.sirenConfig.copyWith(
        sirenSounds: enabled ? 'all' : 'alarm_only',
        rememberedDelayBeeps: enabled,
      ),
    );
  }

  @override
  Future<void> setSirenDisabled(bool disabled) async {
    lastSirenDisabled = disabled;
    state = state.copyWith(
      sirenConfig: state.sirenConfig.copyWith(
        sirenSounds: disabled
            ? 'none'
            : (state.sirenConfig.delayBeeps ? 'all' : 'alarm_only'),
      ),
    );
  }

  @override
  Future<void> testSiren() async {
    sirenTested = true;
  }
}

class _FakeIpResolverClient extends IpResolverClient {
  String publicIp = '203.0.113.42';
  int publicIpFetchCount = 0;
  Object? publicIpError;

  @override
  Future<String> fetchPublicIpv4({
    List<String> endpoints = IpResolverClient.publicIpEndpoints,
  }) async {
    publicIpFetchCount++;
    if (publicIpError != null) {
      throw publicIpError!;
    }
    return publicIp;
  }
}

void main() {
  group('AppSettings et IpResolverClient', () {
    test('résout les URL locales/publiques, attribue les ports 8353/8354+ et expose les endpoints IP publique', () {
      final cam1 = Sensor.fromJson({
        'id': 30,
        'type': 'CAM',
        'label': 'Garage',
        'host': '192.168.1.60',
      });
      final cam2 = Sensor.fromJson({
        'id': 31,
        'type': 'CAM',
        'label': 'Jardin',
        'host': '192.168.1.61',
      });
      final secondaries = [cam1, cam2];

      // Sans accès Internet -> URLs locales utilisées
      const localOnly = AppSettings(
        adminPassword: '',
        localCameraIp: '192.168.1.50',
        internetAccessEnabled: false,
        fixedPublicIp: '198.51.100.25',
      );
      expect(localOnly.isConfigured, isTrue);
      expect(localOnly.primaryLocalBaseUrl, 'http://192.168.1.50');
      expect(localOnly.primaryPublicBaseUrl, isNull);
      expect(localOnly.effectivePrimaryBaseUrl, 'http://192.168.1.50');
      expect(
        localOnly.effectiveSecondaryBaseUrl(cam1, secondaries),
        'http://192.168.1.60',
      );

      // Avec accès Internet activé -> URLs publiques (8353, 8354, 8355) utilisées
      const withInternet = AppSettings(
        adminPassword: '',
        localCameraIp: '192.168.1.50',
        internetAccessEnabled: true,
        internetAccessMode: InternetAccessMode.fixedPublicIp,
        fixedPublicIp: '198.51.100.25',
      );
      expect(withInternet.primaryExternalPort, 8353);
      expect(withInternet.externalPortForSecondary(cam1, secondaries), 8354);
      expect(withInternet.externalPortForSecondary(cam2, secondaries), 8355);
      expect(withInternet.primaryPublicBaseUrl, 'http://198.51.100.25:8353');
      expect(withInternet.effectivePrimaryBaseUrl, 'http://198.51.100.25:8353');
      expect(
        withInternet.effectiveSecondaryBaseUrl(cam1, secondaries),
        'http://198.51.100.25:8354',
      );
      expect(
        withInternet.effectiveSecondaryBaseUrl(cam2, secondaries),
        'http://198.51.100.25:8355',
      );

      final secCtrl = SecondaryCameraController();
      expect(
        secCtrl.streamUrlFor(
          cam1,
          settings: withInternet,
          secondaryCameras: secondaries,
        ),
        'http://198.51.100.25:8354/stream/index.m3u8',
      );
      expect(
        secCtrl.streamUrlFor(
          cam1,
          settings: localOnly,
          secondaryCameras: secondaries,
        ),
        'http://192.168.1.60/stream/index.m3u8',
      );

      expect(
        IpResolverClient.publicIpEndpoints,
        const [
          'https://checkip.amazonaws.com',
          'https://ipv4.icanhazip.com',
          'https://api.ipify.org',
        ],
      );

      final ipv4Base = IpResolverClient.buildOpenQiaraBaseUrl('198.51.100.25');
      expect(ipv4Base, 'http://198.51.100.25:8353');
      expect(
        IpResolverClient.buildOpenQiaraBaseUrl('2001:db8::1'),
        'http://[2001:db8::1]:8353',
      );

      final appState = OpenQiaraState(resolvedBaseUrl: ipv4Base);
      expect(
        appState.effectiveStreamUrl,
        'http://198.51.100.25:8353/stream/720p/HLS_TEST.m3u8',
      );
    });
  });

  group('OpenQiara models', () {
    test('Sensor.mergeJson fusionne un patch SSE partiel sans perdre les champs', () {
      final initial = Sensor.fromJson({
        'id': 3,
        'type': 'DWS',
        'label': 'Porte entrée',
        'night_allowed': false,
        'instant': true,
        'battery': 98,
        'reachable': true,
        'open': false,
      });

      final updated = initial.mergeJson({'open': true, 'battery': 95});

      expect(updated.id, 3);
      expect(updated.type, 'DWS');
      expect(updated.label, 'Porte entrée');
      expect(updated.instant, isTrue);
      expect(updated.open, isTrue);
      expect(updated.stateLabel, 'Ouvert');
      expect(updated.battery, 95);
      expect(updated.batteryLabel, '95%');
      expect(updated.isAlertState, isTrue);
    });

    test('Sensor.stateLabel et batteryLabel couvrent DWS, PIR, SRN et KPD', () {
      final dwsUnknown = Sensor.fromJson({
        'id': 1,
        'type': 'DWS',
        'battery': 0,
        'reachable': true,
      });
      expect(dwsUnknown.stateLabel, 'Inconnu');
      expect(dwsUnknown.hasKnownBattery, isFalse);
      expect(dwsUnknown.batteryLabel, '—');

      final pirMotion = Sensor.fromJson({
        'id': 2,
        'type': 'PIR',
        'battery': 100,
        'motion': true,
        'reachable': true,
      });
      expect(pirMotion.stateLabel, 'Mouvement détecté');
      expect(pirMotion.isAlertState, isTrue);
      expect(pirMotion.batteryLabel, '100%');

      final pirCalm = pirMotion.mergeJson({'motion': false});
      expect(pirCalm.stateLabel, 'Au repos');
      expect(pirCalm.isAlertState, isFalse);

      final sirenLow = Sensor.fromJson({
        'id': 4,
        'type': 'SRN',
        'battery': 15,
        'battery_low': true,
        'siren_state': 'off',
        'reachable': true,
      });
      expect(sirenLow.stateLabel, 'Au repos');
      expect(sirenLow.typeLabel, 'Sirène');
      expect(sirenLow.isBatteryLow, isTrue);
      expect(sirenLow.batteryLabel, '15%');

      final kpd = Sensor.fromJson({
        'id': 5,
        'type': 'KPD',
        'battery': 100,
        'kpd_state': 'armed_night',
        'reachable': false,
      });
      expect(kpd.stateLabel, 'Armée · nuit');
      expect(kpd.typeLabel, 'Clavier');
      expect(kpd.reachable, isFalse);

      final cam = Sensor.fromJson({
        'id': 30,
        'type': 'CAM',
        'label': 'Salon',
        'night_allowed': true,
        'instant': false,
        'battery': 0,
        'reachable': true,
        'shutter_open': true,
        'human': true,
        'pet': false,
        'host': '192.168.1.21',
        'version': 'v0.1.0-rc.11',
      });
      expect(cam.isCamera, isTrue);
      expect(cam.typeLabel, 'Caméra secondaire');
      expect(cam.hasHost, isTrue);
      expect(cam.localBaseUrl, 'http://192.168.1.21');
      expect(cam.cameraDetectionLabel, 'Personne détectée');
      expect(cam.cameraShutterLabel, 'Cache ouvert');
      expect(cam.isCameraAlertState, isTrue);
      expect(cam.stateLabel, 'Personne détectée');

      final camCalm = cam.mergeJson({'human': false, 'shutter_open': false});
      expect(camCalm.cameraDetectionLabel, 'Au repos');
      expect(camCalm.cameraShutterLabel, 'Cache fermé');
      expect(camCalm.isCameraAlertState, isFalse);
    });

    test('KpdCode.toJson omet le libellé lorsqu\'il est vide', () {
      const codeWithoutLabel = KpdCode(password: '1234', label: '   ');
      const codeWithLabel = KpdCode(password: '5678', label: 'Famille');

      expect(codeWithoutLabel.toJson(), {'password': '1234'});
      expect(codeWithLabel.toJson(), {'password': '5678', 'label': 'Famille'});
    });
  });

  test('IpResolverClient valide IP/domaine et construit les URLs locale (80) et extérieure (8353)', () {
    expect(IpResolverClient.isValidIpAddress('203.0.113.42'), isTrue);
    expect(IpResolverClient.isValidIpAddress('2001:db8::1'), isTrue);
    expect(IpResolverClient.isValidIpAddress('maison.exemple.fr'), isFalse);

    expect(IpResolverClient.isValidDomainName('maison.exemple.fr'), isTrue);
    expect(IpResolverClient.isValidDomainName('203.0.113.42'), isFalse);
    expect(IpResolverClient.isValidDomainName('invalide'), isFalse);

    expect(
      IpResolverClient.buildLocalCameraBaseUrl('192.168.1.62'),
      'http://192.168.1.62',
    );
    expect(
      IpResolverClient.buildExternalCameraBaseUrl('203.0.113.42'),
      'http://203.0.113.42:8353',
    );
    expect(
      IpResolverClient.buildExternalCameraBaseUrl('maison.exemple.fr'),
      'http://maison.exemple.fr:8353',
    );
    expect(
      IpResolverClient.buildExternalCameraBaseUrl('http://maison.exemple.fr/'),
      'http://maison.exemple.fr:8353',
    );

    // Déclenchement automatique au démarrage si l'IP locale n'est pas configurée
    expect(shouldLaunchAssociationOnStartup(const AppSettings.empty()), isTrue);
    expect(
      shouldLaunchAssociationOnStartup(
        const AppSettings(
          adminPassword: '',
          localCameraIp: '',
        ),
      ),
      isTrue,
    );
    expect(
      shouldLaunchAssociationOnStartup(
        const AppSettings(
          adminPassword: '',
          localCameraIp: '192.168.1.62',
        ),
      ),
      isFalse,
    );
  });

  testWidgets('Association caméra principale simplifiée : recherche auto, saisie IP locale et création mot de passe', (
    WidgetTester tester,
  ) async {
    final storage = _FakeSettingsStorage();
    final probedUrls = <String>[];
    final configuredPasswords = <({String baseUrl, String password})>[];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(storage),
          openQiaraProvider.overrideWith(_FakeOpenQiaraNotifier.new),
          localCameraProbeProvider.overrideWithValue((
            String baseUrl, {
            String adminPassword = '',
          }) async {
            probedUrls.add(baseUrl);
            if (baseUrl == 'http://openqiara.local') {
              throw Exception('mDNS indisponible');
            }
            if (baseUrl == 'http://192.168.1.50') {
              return const LocalCameraProbeResult(
                status: ServerStatus(
                  uptime: 120,
                  mqttConnected: true,
                  sensorCount: 3,
                  version: '1.0.0',
                ),
                cameraIp: '192.168.1.50',
                authState: CameraAuthProbeState.noPasswordRequired,
              );
            }
            throw Exception('Hôte inattendu: $baseUrl');
          }),
          localCameraSetAdminPasswordProvider.overrideWithValue((
            String baseUrl,
            String newPassword, {
            String currentPassword = '',
          }) async {
            configuredPasswords.add((baseUrl: baseUrl, password: newPassword));
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Connexion depuis le domicile'), findsOneWidget);
    expect(find.text('Connexion depuis Internet'), findsOneWidget);
    expect(find.text('Associer la caméra principale'), findsOneWidget);
    expect(find.text('Associer la caméra OpenQiara'), findsNothing);
    expect(
      find.textContaining('Mise à jour automatique de l\'URL activée'),
      findsNothing,
    );

    await tester.tap(find.text('Associer la caméra principale'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Associer la caméra principale'),
      ),
      findsOneWidget,
    );
    expect(find.text('Connexion locale'), findsOneWidget);
    final ipField = find.widgetWithText(
      TextFormField,
      'IP locale de la caméra (optionnel)',
    );
    expect(ipField, findsOneWidget);

    // IP vide -> essaie http://openqiara.local
    await tester.tap(find.text('Connexion Caméra'));
    await tester.pumpAndSettle();
    expect(probedUrls, ['http://openqiara.local']);
    expect(
      find.text(
        'L\'application n\'a pas pu trouver la caméra sur le réseau. Saisir l\'IP locale de la caméra',
      ),
      findsOneWidget,
    );

    // IP saisie -> caméra sans mot de passe -> demande création mot de passe admin
    await tester.enterText(ipField, '192.168.1.50');
    await tester.tap(find.text('Connexion Caméra'));
    await tester.pumpAndSettle();

    expect(find.text('Nouveau mot de passe de la caméra'), findsOneWidget);
    final newPassField = find.widgetWithText(
      TextFormField,
      'Mot de passe admin',
    );
    final confirmPassField = find.widgetWithText(
      TextFormField,
      'Confirmation du mot de passe',
    );

    await tester.enterText(newPassField, 'court');
    await tester.enterText(confirmPassField, 'autre');
    await tester.tap(find.text('Valider'));
    await tester.pump();
    expect(find.text('Minimum 8 caractères requis.'), findsOneWidget);
    expect(find.text('Les mots de passe ne correspondent pas.'), findsOneWidget);

    await tester.enterText(newPassField, 'NouveauMdp2026');
    await tester.enterText(confirmPassField, 'NouveauMdp2026');
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();

    // Plus d'étape Mode de connexion / NAT dans la popup : l'association se termine directement
    expect(find.byType(AlertDialog), findsNothing);
    expect(configuredPasswords, [
      (baseUrl: 'http://192.168.1.50', password: 'NouveauMdp2026'),
    ]);

    final saved = await storage.load();
    expect(saved.adminPassword, 'NouveauMdp2026');
    expect(saved.localCameraIp, '192.168.1.50');
    expect(saved.internetAccessEnabled, isFalse);
    expect(saved.effectivePrimaryBaseUrl, 'http://192.168.1.50');
    expect(find.text('192.168.1.50'), findsOneWidget);
  });

  testWidgets('Association caméra principale : mot de passe admin déjà paramétré (test connu refusé puis saisie)', (
    WidgetTester tester,
  ) async {
    final storage = _FakeSettingsStorage();
    await storage.save(
      const AppSettings.empty().copyWith(adminPassword: 'AncienMdp123'),
    );
    final probedPasswords = <String>[];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(storage),
          openQiaraProvider.overrideWith(_FakeOpenQiaraNotifier.new),
          localCameraProbeProvider.overrideWithValue((
            String baseUrl, {
            String adminPassword = '',
          }) async {
            probedPasswords.add(adminPassword);
            if (adminPassword == 'AdminPass2026') {
              return const LocalCameraProbeResult(
                status: ServerStatus(
                  uptime: 42,
                  mqttConnected: false,
                  sensorCount: 1,
                  version: '1.0.0',
                ),
                cameraIp: '192.168.1.62',
                authState: CameraAuthProbeState.authenticated,
              );
            }
            return const LocalCameraProbeResult(
              cameraIp: '192.168.1.62',
              authState: CameraAuthProbeState.passwordRequired,
            );
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Associer la caméra principale'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Connexion Caméra'));
    await tester.pumpAndSettle();

    expect(probedPasswords, ['AncienMdp123']);
    expect(find.text('Saisir le mot de passe admin'), findsOneWidget);
    expect(find.text('Confirmation du mot de passe'), findsNothing);

    final passField = find.widgetWithText(TextFormField, 'Mot de passe admin');
    await tester.enterText(passField, 'MauvaisMdp');
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(
      find.text('Mot de passe admin refusé par la caméra. Veuillez réessayer.'),
      findsOneWidget,
    );

    await tester.enterText(passField, 'AdminPass2026');
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(probedPasswords.take(3).toList(), [
      'AncienMdp123',
      'MauvaisMdp',
      'AdminPass2026',
    ]);

    final saved = await storage.load();
    expect(saved.localCameraIp, '192.168.1.62');
    expect(saved.adminPassword, 'AdminPass2026');
    expect(saved.internetAccessEnabled, isFalse);
    expect(saved.effectivePrimaryBaseUrl, 'http://192.168.1.62');
  });

  testWidgets('Carte Connexion depuis le domicile affiche les IP locales et les icônes de joignabilité uniquement sur le réseau local', (
    WidgetTester tester,
  ) async {
    final storage = _FakeSettingsStorage();
    await storage.save(
      const AppSettings(
        adminPassword: 'SecretPass2026',
        localCameraIp: '192.168.1.50',
      ),
    );
    var onLocalNetwork = true;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(storage),
          openQiaraProvider.overrideWith(_FakeOpenQiaraNotifierWithCam.new),
          localCameraProbeProvider.overrideWithValue((
            String baseUrl, {
            String adminPassword = '',
          }) async {
            if (!onLocalNetwork) {
              throw Exception('Hors réseau local');
            }
            if (baseUrl == 'http://192.168.1.50') {
              return const LocalCameraProbeResult(
                cameraIp: '192.168.1.50',
                authState: CameraAuthProbeState.authenticated,
              );
            }
            // Caméra secondaire 192.168.1.60 injoignable localement
            throw Exception('Timeout secondaire');
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Connexion depuis le domicile'), findsOneWidget);
    expect(find.text('Caméra principale'), findsOneWidget);
    expect(find.text('192.168.1.50'), findsOneWidget);
    expect(find.text('Salon'), findsOneWidget);
    expect(find.text('192.168.1.21'), findsOneWidget);

    // Sur le réseau local : icône verte (wifi) pour la principale, orange (wifi_off) pour Salon
    final wifiIcon = tester.widget<Icon>(find.byIcon(Icons.wifi));
    expect(wifiIcon.color, Colors.green);
    final wifiOffIcon = tester.widget<Icon>(find.byIcon(Icons.wifi_off));
    expect(wifiOffIcon.color, Colors.orange);

    // Hors du réseau local : aucune icône de joignabilité locale affichée
    onLocalNetwork = false;
    await tester.tap(find.byTooltip('Tester la connexion locale'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.wifi), findsNothing);
    expect(find.byIcon(Icons.wifi_off), findsNothing);
  });

  testWidgets('Carte Connexion depuis Internet gère switch, 3 modes (IP fixe pré-remplie, domaine, IP dynamique), NAT (8353/8354) et test externe', (
    WidgetTester tester,
  ) async {
    final storage = _FakeSettingsStorage();
    await storage.save(
      const AppSettings(
        adminPassword: 'SecretPass2026',
        localCameraIp: '192.168.1.50',
      ),
    );
    final fakeResolver = _FakeIpResolverClient()..publicIp = '203.0.113.42';
    var onLocalNetwork = false;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(storage),
          openQiaraProvider.overrideWith(_FakeOpenQiaraNotifierWithCam.new),
          ipResolverProvider.overrideWithValue(fakeResolver),
          localCameraProbeProvider.overrideWithValue((
            String baseUrl, {
            String adminPassword = '',
          }) async {
            if (onLocalNetwork && baseUrl == 'http://192.168.1.50') {
              return const LocalCameraProbeResult(
                cameraIp: '192.168.1.50',
                authState: CameraAuthProbeState.authenticated,
              );
            }
            // Seul le port 8353 répond en externe
            if (baseUrl.contains(':8353')) {
              return const LocalCameraProbeResult(
                cameraIp: '203.0.113.42',
                authState: CameraAuthProbeState.authenticated,
              );
            }
            throw Exception('Injoignable: $baseUrl');
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    // Déplie la tuile accordéon « Connexion depuis Internet » (repliée par défaut)
    expect(find.text('Connexion depuis Internet'), findsOneWidget);
    expect(find.text('Accès depuis internet'), findsNothing);
    await tester.tap(find.text('Connexion depuis Internet'));
    await tester.pumpAndSettle();

    // Switch désactivé au départ -> pas d'URL publique ni de règles NAT affichées
    expect(find.text('Accès depuis internet'), findsOneWidget);
    expect(find.text('URL de connexion du domicile'), findsNothing);

    // 1. Active le switch -> pré-remplit automatiquement l'IP fixe + affiche NAT 8353/8354 + test externe
    await tester.tap(find.text('Accès depuis internet'));
    await tester.pumpAndSettle();

    expect(find.text('URL de connexion du domicile'), findsOneWidget);
    expect(
      find.text(
        'Veuillez paramétrer les redirections de port suivantes dans votre routeur',
      ),
      findsOneWidget,
    );
    final fixedIpField = tester.widget<TextFormField>(
      find.widgetWithText(TextFormField, 'IP publique fixe'),
    );
    expect(fixedIpField.controller?.text, '203.0.113.42');

    // Ports NAT par défaut : 8353 (principale) et 8354 (Garage), port interne 80
    final primaryPortField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('nat_port___primary__')),
    );
    final secondaryPortField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('nat_port_30')),
    );
    expect(primaryPortField.controller?.text, '8353');
    expect(secondaryPortField.controller?.text, '8354');
    expect(find.text('80'), findsNWidgets(2));

    var saved = await storage.load();
    expect(saved.internetAccessEnabled, isTrue);
    expect(saved.internetAccessMode, InternetAccessMode.fixedPublicIp);
    expect(saved.effectivePrimaryBaseUrl, 'http://203.0.113.42:8353');

    // Test externe : principale (8353) joignable en vert, secondaire (8354) injoignable en orange
    await tester.scrollUntilVisible(
      find.text('Test de connexion externe'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('http://203.0.113.42:8353'), findsOneWidget);
    expect(find.text('http://203.0.113.42:8354'), findsOneWidget);
    expect(tester.widget<Icon>(find.byIcon(Icons.wifi)).color, Colors.green);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.wifi_off)).color,
      Colors.orange,
    );

    // 2. Bascule sur Nom de domaine -> prise en compte immédiate sans bouton Enregistrer
    expect(find.text('Enregistrer la configuration Internet'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Nom de domaine'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nom de domaine'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Nom de domaine'),
      'maison.exemple.fr',
    );
    await tester.pumpAndSettle();

    saved = await storage.load();
    expect(saved.internetAccessMode, InternetAccessMode.domainName);
    expect(saved.effectivePrimaryBaseUrl, 'http://maison.exemple.fr:8353');

    // Modification immédiate d'un port externe (8354 -> 8360)
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('nat_port_30')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('nat_port_30')),
      '8360',
    );
    await tester.pumpAndSettle();

    saved = await storage.load();
    expect(saved.cameraExternalPorts['30'], 8360);

    // 3. Bascule sur IP dynamique hors domicile -> refresh désactivé et IP non écrasée
    fakeResolver.publicIp = '198.51.100.77';
    const dynamicRadioLabel =
        'IP dynamique : (mise à jour automatique depuis le domicile)';
    await tester.scrollUntilVisible(
      find.text(dynamicRadioLabel),
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(dynamicRadioLabel));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Actualisation impossible : le téléphone doit être sur le réseau local du domicile.',
      ),
      findsOneWidget,
    );
    final disabledRefreshBtn = tester.widget<IconButton>(
      find.byKey(const ValueKey('refresh_dynamic_ip_button')),
    );
    expect(disabledRefreshBtn.onPressed, isNull);

    // Une fois de retour sur le réseau local du domicile -> refresh autorisé et IP mise à jour
    onLocalNetwork = true;
    await tester.scrollUntilVisible(
      find.text('Connexion depuis le domicile'),
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connexion depuis le domicile'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Tester la connexion locale'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connexion depuis Internet'));
    await tester.pumpAndSettle();

    final enabledRefreshBtn = tester.widget<IconButton>(
      find.byKey(const ValueKey('refresh_dynamic_ip_button')),
    );
    expect(enabledRefreshBtn.onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('refresh_dynamic_ip_button')));
    await tester.pumpAndSettle();

    expect(find.text('Dernière IP détectée : 198.51.100.77'), findsOneWidget);

    saved = await storage.load();
    expect(saved.internetAccessMode, InternetAccessMode.dynamicPublicIp);
    expect(saved.usesDynamicPublicIp, isTrue);
    expect(saved.effectivePrimaryBaseUrl, 'http://198.51.100.77:8353');

    // 4. Désactive le switch -> retour aux URL locales
    await tester.scrollUntilVisible(
      find.text('Accès depuis internet'),
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Accès depuis internet'));
    await tester.pumpAndSettle();

    saved = await storage.load();
    expect(saved.internetAccessEnabled, isFalse);
    expect(saved.usesDynamicPublicIp, isFalse);
    expect(saved.primaryPublicBaseUrl, isNull);
    expect(saved.effectivePrimaryBaseUrl, 'http://192.168.1.50');
  });

  test('localCameraProbeProvider distingue caméra ouverte, protégée (401) et authentifiée', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      var passwordSet = false;
      const expectedAuth = 'Basic YWRtaW46U2VjcmV0MjAyNg=='; // admin:Secret2026

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) {
        if (passwordSet && req.headers.value('authorization') != expectedAuth) {
          req.response.statusCode = 401;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"error":"unauthorized"}');
          req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path == '/api/v1/config/admin') {
          req.response.write('{"password_set":$passwordSet}');
        } else {
          req.response.write(
            '{"uptime":10,"mqtt_connected":false,"sensor_count":0,"version":"1.0"}',
          );
        }
        req.response.close();
      });

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final probe = container.read(localCameraProbeProvider);
      final url = 'http://127.0.0.1:${server.port}';

      // 1. Caméra ouverte sans mot de passe
      final openNoPass = await probe(url);
      expect(openNoPass.authState, CameraAuthProbeState.noPasswordRequired);
      expect(openNoPass.cameraIp, '127.0.0.1');

      // 2. Caméra ouverte alors que l'app envoie un ancien mot de passe
      final openWithOldPass = await probe(url, adminPassword: 'AncienMdp');
      expect(
        openWithOldPass.authState,
        CameraAuthProbeState.noPasswordRequired,
      );

      // 3. Mot de passe activé côté caméra -> 401 si absent ou erroné (mais URL joignable)
      passwordSet = true;
      final protectedNoPass = await probe(url);
      expect(protectedNoPass.authState, CameraAuthProbeState.passwordRequired);
      expect(protectedNoPass.cameraIp, '127.0.0.1');

      final protectedWrongPass = await probe(url, adminPassword: 'Mauvais');
      expect(
        protectedWrongPass.authState,
        CameraAuthProbeState.passwordRequired,
      );

      // 4. Mot de passe valide -> authentifié
      final protectedGoodPass = await probe(url, adminPassword: 'Secret2026');
      expect(protectedGoodPass.authState, CameraAuthProbeState.authenticated);
    }, _PassthroughHttpOverrides());
  });

  testWidgets('AlarmCard aligne les 3 boutons sur la même ligne et déclenche les commandes', (
    WidgetTester tester,
  ) async {
    final sent = <AlarmCommand>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlarmCard(
            alarm: const AlarmStatus(state: AlarmStateValue.disarmed),
            commandInProgress: false,
            onCommand: sent.add,
          ),
        ),
      ),
    );

    final totalBtn = find.text('Armer total');
    final nightBtn = find.text('Armer nuit');
    final disarmBtn = find.text('Désarmer');

    expect(find.text('Désarmée'), findsOneWidget);
    expect(totalBtn, findsOneWidget);
    expect(nightBtn, findsOneWidget);
    expect(disarmBtn, findsOneWidget);

    // Vérifie l'alignement horizontal sur la même ligne
    final totalY = tester.getCenter(totalBtn).dy;
    final nightY = tester.getCenter(nightBtn).dy;
    final disarmY = tester.getCenter(disarmBtn).dy;
    expect((totalY - nightY).abs(), lessThan(1.0));
    expect((nightY - disarmY).abs(), lessThan(1.0));

    await tester.tap(totalBtn);
    await tester.tap(nightBtn);
    await tester.tap(disarmBtn);
    await tester.pump();

    expect(sent, [
      AlarmCommand.armAway,
      AlarmCommand.armNight,
      AlarmCommand.disarm,
    ]);
  });

  testWidgets('SensorCard déplie les options et appelle les actions API', (
    WidgetTester tester,
  ) async {
    bool? nightValue;
    bool? instantValue;
    String? renamedTo;
    bool deleted = false;

    final sensor = Sensor.fromJson({
      'id': 23,
      'type': 'DWS',
      'label': 'Ouverture 01',
      'night_allowed': false,
      'instant': false,
      'battery': 95,
      'reachable': true,
      'open': false,
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SensorCard(
            sensor: sensor,
            onToggleNightAllowed: (v) async => nightValue = v,
            onToggleInstant: (v) async => instantValue = v,
            onRename: (name) async => renamedTo = name,
            onDelete: () async => deleted = true,
          ),
        ),
      ),
    );

    // Replié au départ
    expect(find.text('Autoriser en mode nuit'), findsNothing);

    // Déplier la carte
    await tester.tap(find.text('Ouverture 01'));
    await tester.pumpAndSettle();

    expect(find.text('Autoriser en mode nuit'), findsOneWidget);
    expect(
      find.text('Ne déclenche pas l\'alarme en mode nuit'),
      findsOneWidget,
    );
    expect(find.text('Déclenchement instantané'), findsOneWidget);
    expect(
      find.text('Sonne sans délai d\'entrée, pour une fenêtre par exemple'),
      findsOneWidget,
    );
    expect(find.text('Renommer'), findsOneWidget);
    expect(find.text('Supprimer'), findsOneWidget);

    // Cocher les deux options
    await tester.tap(find.text('Autoriser en mode nuit'));
    await tester.pumpAndSettle();
    expect(nightValue, isTrue);

    await tester.tap(find.text('Déclenchement instantané'));
    await tester.pumpAndSettle();
    expect(instantValue, isTrue);

    // Renommer via le dialogue
    await tester.tap(find.text('Renommer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Fenêtre cuisine');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(renamedTo, 'Fenêtre cuisine');

    // Supprimer avec confirmation
    await tester.tap(find.text('Supprimer'));
    await tester.pumpAndSettle();
    expect(find.text('Supprimer le capteur ?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Supprimer'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  testWidgets('SensorCard pour une Sirène masque les 2 cases et affiche Tester la sirène', (
    WidgetTester tester,
  ) async {
    bool sirenTested = false;

    final siren = Sensor.fromJson({
      'id': 6,
      'type': 'SRN',
      'label': 'Sirène intérieure',
      'night_allowed': false,
      'instant': false,
      'battery': 85,
      'reachable': true,
      'siren_state': 'off',
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SensorCard(
            sensor: siren,
            onToggleNightAllowed: (_) async {},
            onToggleInstant: (_) async {},
            onRename: (_) async {},
            onDelete: () async {},
            onTestSiren: () async => sirenTested = true,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Sirène intérieure'));
    await tester.pumpAndSettle();

    expect(find.text('Autoriser en mode nuit'), findsNothing);
    expect(find.text('Déclenchement instantané'), findsNothing);
    expect(find.text('Tester la sirène'), findsOneWidget);
    expect(find.text('Renommer'), findsOneWidget);
    expect(find.text('Supprimer'), findsOneWidget);

    await tester.tap(find.text('Tester la sirène'));
    await tester.pumpAndSettle();
    expect(sirenTested, isTrue);
  });

  testWidgets('SensorCard pour un Clavier masque le statut et les 2 options, garde la batterie, Renommer et Supprimer', (
    WidgetTester tester,
  ) async {
    final keypad = Sensor.fromJson({
      'id': 5,
      'type': 'KPD',
      'label': 'Clavier entrée',
      'battery': 90,
      'kpd_state': 'disarmed',
      'reachable': true,
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SensorCard(
            sensor: keypad,
            onToggleNightAllowed: (_) async {},
            onToggleInstant: (_) async {},
            onRename: (_) async {},
            onDelete: () async {},
          ),
        ),
      ),
    );

    // Pas de statut affiché, uniquement la batterie
    expect(find.text('Désarmée'), findsNothing);
    expect(find.text('Batterie · 90%'), findsOneWidget);

    // Déplié : pas d'options nuit/instantané, uniquement Renommer et Supprimer
    await tester.tap(find.text('Clavier entrée'));
    await tester.pumpAndSettle();

    expect(find.text('Autoriser en mode nuit'), findsNothing);
    expect(find.text('Déclenchement instantané'), findsNothing);
    expect(find.text('Tester la sirène'), findsNothing);
    expect(find.text('Renommer'), findsOneWidget);
    expect(find.text('Supprimer'), findsOneWidget);
  });

  test('CameraSensorState mappe shutter_follows vers nightAllowed', () {
    expect(const CameraSensorState(shutterFollows: 'away').nightAllowed, isTrue);
    expect(const CameraSensorState(shutterFollows: 'away').isManualShutter, isFalse);
    expect(const CameraSensorState(shutterFollows: 'none').nightAllowed, isTrue);
    expect(const CameraSensorState(shutterFollows: 'none').isManualShutter, isTrue);
    expect(
      const CameraSensorState(
        shutterFollows: 'none',
        rememberedNightAllowed: false,
      ).nightAllowed,
      isFalse,
    );
    expect(const CameraSensorState(shutterFollows: 'all').nightAllowed, isFalse);
    expect(const CameraSensorState(shutterFollows: 'all').isManualShutter, isFalse);

    const active = CameraSensorState(
      motion: true,
      shutterOpen: true,
      shutterFollows: 'all',
    );
    expect(active.motionLabel, 'Mouvement détecté');
    expect(active.shutterLabel, 'Cache ouvert');

    // Règle de fermeture du cache sur Stop
    expect(
      const CameraSensorState(shutterFollows: 'all')
          .shouldCloseShutterOnStop(AlarmStateValue.disarmed),
      isTrue,
    );
    expect(
      const CameraSensorState(shutterFollows: 'away')
          .shouldCloseShutterOnStop(AlarmStateValue.armedNight),
      isTrue,
    );
    expect(
      const CameraSensorState(shutterFollows: 'all')
          .shouldCloseShutterOnStop(AlarmStateValue.armedNight),
      isFalse,
    );
    expect(
      const CameraSensorState(shutterFollows: 'none')
          .shouldCloseShutterOnStop(AlarmStateValue.armedNight),
      isFalse,
    );
    expect(
      const CameraSensorState(shutterFollows: 'away')
          .shouldCloseShutterOnStop(AlarmStateValue.armedAway),
      isFalse,
    );
    expect(
      const CameraSensorState(shutterFollows: 'away')
          .shouldCloseShutterOnStop(AlarmStateValue.triggered),
      isFalse,
    );
    expect(
      const CameraSensorState(shutterFollows: 'away')
          .shouldCloseShutterOnStop(null),
      isFalse,
    );
  });

  testWidgets('CameraSensorCard affiche mouvement/cache sans batterie et gère mode nuit et mode manuel', (
    WidgetTester tester,
  ) async {
    bool? nightToggled;
    bool? manualToggled;
    bool opened = false;
    bool closed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraSensorCard(
            camera: const CameraSensorState(
              motion: false,
              shutterOpen: false,
              shutterFollows: 'away',
            ),
            onToggleNightAllowed: (v) async => nightToggled = v,
            onToggleManualShutter: (v) async => manualToggled = v,
            onOpenShutter: () async => opened = true,
            onCloseShutter: () async => closed = true,
          ),
        ),
      ),
    );

    expect(find.text('Caméra'), findsOneWidget);
    expect(find.text('Au repos'), findsOneWidget);
    expect(find.text('Cache fermé'), findsOneWidget);
    expect(find.textContaining('Batterie'), findsNothing);
    expect(find.textContaining('Pile'), findsNothing);

    await tester.tap(find.text('Caméra'));
    await tester.pumpAndSettle();

    final switchesAuto =
        tester.widgetList<SwitchListTile>(find.byType(SwitchListTile)).toList();
    expect(switchesAuto.length, 2);
    expect(switchesAuto[0].value, isTrue);
    expect(switchesAuto[0].onChanged, isNotNull);
    expect(switchesAuto[1].value, isFalse);
    expect(switchesAuto[1].onChanged, isNotNull);

    // En mode auto, Ouvrir et Fermer sont grisés (désactivés)
    final openBtnAuto = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Ouvrir'),
    );
    final closeBtnAuto = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Fermer'),
    );
    expect(openBtnAuto.onPressed, isNull);
    expect(closeBtnAuto.onPressed, isNull);

    await tester.tap(find.text('Autoriser en mode nuit'));
    await tester.pumpAndSettle();
    expect(nightToggled, isFalse);

    await tester.tap(find.text('Mode manuel du cache objectif'));
    await tester.pumpAndSettle();
    expect(manualToggled, isTrue);

    // Passe en mode manuel (shutter_follows == 'none')
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CameraSensorCard(
            camera: const CameraSensorState(
              motion: false,
              shutterOpen: false,
              shutterFollows: 'none',
              rememberedNightAllowed: false,
            ),
            onToggleNightAllowed: (v) async => nightToggled = v,
            onToggleManualShutter: (v) async => manualToggled = v,
            onOpenShutter: () async => opened = true,
            onCloseShutter: () async => closed = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final switchesManual =
        tester.widgetList<SwitchListTile>(find.byType(SwitchListTile)).toList();
    // Autoriser en mode nuit est grisé, Mode manuel est coché
    expect(switchesManual[0].value, isFalse);
    expect(switchesManual[0].onChanged, isNull);
    expect(switchesManual[1].value, isTrue);
    expect(switchesManual[1].onChanged, isNotNull);

    // Ouvrir et Fermer sont actifs
    await tester.tap(find.widgetWithText(OutlinedButton, 'Ouvrir'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Fermer'));
    await tester.pumpAndSettle();
    expect(closed, isTrue);

    await tester.tap(find.text('Mode manuel du cache objectif'));
    await tester.pumpAndSettle();
    expect(manualToggled, isFalse);
  });

  group('buildAlarmNotification', () {
    final sensors = [
      Sensor.fromJson({
        'id': 23,
        'type': 'DWS',
        'label': 'Porte d\'entrée',
        'night_allowed': false,
        'instant': false,
      }),
    ];

    test('ne notifie pas sur l\'état initial ni sur état identique ou transitoire', () {
      expect(
        buildAlarmNotification(
          previous: null,
          next: const AlarmStatus(state: AlarmStateValue.disarmed),
          sensors: sensors,
        ),
        isNull,
      );
      expect(
        buildAlarmNotification(
          previous: const AlarmStatus(state: AlarmStateValue.armedAway),
          next: const AlarmStatus(state: AlarmStateValue.armedAway),
          sensors: sensors,
        ),
        isNull,
      );
      expect(
        buildAlarmNotification(
          previous: const AlarmStatus(state: AlarmStateValue.armedAway),
          next: const AlarmStatus(state: AlarmStateValue.pending),
          sensors: sensors,
        ),
        isNull,
      );
      expect(
        buildAlarmNotification(
          previous: const AlarmStatus(state: AlarmStateValue.disarmed),
          next: const AlarmStatus(state: AlarmStateValue.arming),
          sensors: sensors,
        ),
        isNull,
      );
    });

    test('notifie en priorité urgente sur déclenchement avec le nom du capteur', () {
      final triggeredKnown = buildAlarmNotification(
        previous: const AlarmStatus(state: AlarmStateValue.armedAway),
        next: const AlarmStatus(
          state: AlarmStateValue.triggered,
          triggeredBy: '23',
        ),
        sensors: sensors,
      );
      expect(triggeredKnown, isNotNull);
      expect(triggeredKnown!.isUrgent, isTrue);
      expect(triggeredKnown.title, 'Alarme déclenchée !');
      expect(triggeredKnown.body, 'Déclenchée par : Porte d\'entrée');

      final triggeredUnknownId = buildAlarmNotification(
        previous: const AlarmStatus(state: AlarmStateValue.armedAway),
        next: const AlarmStatus(
          state: AlarmStateValue.triggered,
          triggeredBy: '99',
        ),
        sensors: sensors,
      );
      expect(triggeredUnknownId!.body, 'Déclenchée par : Capteur 99');

      final triggeredNoSource = buildAlarmNotification(
        previous: const AlarmStatus(state: AlarmStateValue.armedAway),
        next: const AlarmStatus(state: AlarmStateValue.triggered),
        sensors: sensors,
      );
      expect(triggeredNoSource!.isUrgent, isTrue);
      expect(triggeredNoSource.body, contains('Intrusion détectée'));
    });

    test('notifie les changements de mode disarmed, armed_night et armed_away', () {
      final armedNight = buildAlarmNotification(
        previous: const AlarmStatus(state: AlarmStateValue.disarmed),
        next: const AlarmStatus(state: AlarmStateValue.armedNight),
        sensors: sensors,
      );
      expect(armedNight, isNotNull);
      expect(armedNight!.isUrgent, isFalse);
      expect(armedNight.title, 'Alarme armée · nuit');

      final armedAway = buildAlarmNotification(
        previous: const AlarmStatus(state: AlarmStateValue.disarmed),
        next: const AlarmStatus(state: AlarmStateValue.armedAway),
        sensors: sensors,
      );
      expect(armedAway!.isUrgent, isFalse);
      expect(armedAway.title, 'Alarme armée · total');

      final disarmed = buildAlarmNotification(
        previous: const AlarmStatus(state: AlarmStateValue.armedAway),
        next: const AlarmStatus(state: AlarmStateValue.disarmed),
        sensors: sensors,
      );
      expect(disarmed!.isUrgent, isFalse);
      expect(disarmed.title, 'Alarme désarmée');
    });

    test('associe le fichier son personnalisé uniquement au déclenchement d\'alarme', () {
      final urgentDetails = NotificationService.buildNotificationDetails(
        const AlarmNotificationPayload(
          title: 'Alarme déclenchée !',
          body: 'Déclenchée par : Porte d\'entrée',
          isUrgent: true,
        ),
      );
      expect(
        urgentDetails.android?.channelId,
        NotificationService.alarmAlertChannelId,
      );
      expect(
        urgentDetails.android?.sound,
        isA<RawResourceAndroidNotificationSound>().having(
          (s) => s.sound,
          'sound',
          NotificationService.androidAlarmSoundResource,
        ),
      );
      expect(
        urgentDetails.android?.audioAttributesUsage,
        AudioAttributesUsage.alarm,
      );
      expect(
        urgentDetails.android?.additionalFlags,
        contains(NotificationService.androidFlagInsistent),
      );
      expect(urgentDetails.iOS?.sound, NotificationService.iosAlarmSoundFile);
      expect(
        urgentDetails.linux?.sound,
        isA<AssetsLinuxSound>().having(
          (s) => s.relativePath,
          'relativePath',
          NotificationService.linuxAlarmSoundAsset,
        ),
      );

      final modeDetails = NotificationService.buildNotificationDetails(
        const AlarmNotificationPayload(
          title: 'Alarme armée · total',
          body: 'L\'alarme est passée en mode total.',
          isUrgent: false,
        ),
      );
      expect(
        modeDetails.android?.channelId,
        NotificationService.alarmModeChannelId,
      );
      expect(modeDetails.android?.sound, isNull);
      expect(modeDetails.android?.additionalFlags, isNull);
      expect(modeDetails.iOS?.sound, isNull);
      expect(modeDetails.linux?.sound, isNull);

      expect(
        File('android/app/src/main/res/raw/alarm_trigger.mp3').existsSync(),
        isTrue,
      );
      expect(
        File('assets/sounds/alarm_trigger.mp3').existsSync(),
        isTrue,
      );
      expect(
        File('ios/Runner/alarm_trigger.wav').existsSync(),
        isTrue,
      );
    });
  });

  test('openQiaraProvider gère le chargement asynchrone de settingsProvider sans erreur Riverpod', () async {
    final container = ProviderContainer(
      overrides: [
        settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
      ],
    );
    addTearDown(container.dispose);

    // Lecture initiale pendant que settingsProvider est encore en AsyncLoading
    final sub = container.listen(openQiaraProvider, (_, __) {});
    addTearDown(sub.close);

    // Laisse settingsProvider résoudre AsyncData -> déclenche onDispose puis rebuild
    await container.read(settingsProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(
      container.read(openQiaraProvider).connection,
      ConnectionStatus.unconfigured,
    );
  });

  testWidgets('SettingsForm masque la carte Caméra et gère la carte Système (version, mises à jour, HomeKit, mot de passe, redémarrage)', (
    WidgetTester tester,
  ) async {
    late _FakeOpenQiaraNotifier fakeNotifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(() {
            fakeNotifier = _FakeOpenQiaraNotifier();
            return fakeNotifier;
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    // La carte Caméra / "Caméra montée à l'envers" a été déplacée dans l'onglet Caméras
    expect(find.text('Caméra montée à l\'envers'), findsNothing);
    expect(find.text('Caméra'), findsNothing);

    // Déplie la carte accordéon Système
    await tester.scrollUntilVisible(
      find.text('Système'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Système'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Redémarrer la caméra'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('Système'), findsOneWidget);
    expect(find.text('Version d\'openqiarad'), findsOneWidget);
    expect(find.text('v1.4.2'), findsOneWidget);
    expect(find.text('Exécution en arrière-plan (Android)'), findsOneWidget);
    expect(
      find.text('Réception des alarmes même écran verrouillé'),
      findsOneWidget,
    );

    // 1. Switch mises à jour de la caméra (nouveau libellé)
    expect(find.text('Activer les mises à jour de la caméra'), findsOneWidget);
    expect(find.text('Activer les mises à jour automatiques'), findsNothing);
    await tester.ensureVisible(
      find.text('Activer les mises à jour de la caméra'),
    );
    await tester.tap(find.text('Activer les mises à jour de la caméra'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.lastAutoUpdate, isTrue);

    // 2. Bouton HomeKit (libellé dynamique + texte rouge) et absence du bouton interface web
    const dangerRed = Color(0xFFE53935);
    await tester.scrollUntilVisible(
      find.text('Redémarrer la caméra'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('Désactiver l\'interface web'), findsNothing);
    expect(find.text('Activer l\'interface web'), findsNothing);

    final hkBtnFinder = find.ancestor(
      of: find.text('Activer HomeKit'),
      matching: find.byType(OutlinedButton),
    );
    expect(hkBtnFinder, findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(hkBtnFinder)
          .style
          ?.foregroundColor
          ?.resolve({}),
      dangerRed,
    );
    await tester.tap(find.text('Activer HomeKit'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.lastHomeKitEnabled, isTrue);
    expect(find.text('Désactiver HomeKit'), findsOneWidget);

    // 3. Dialogue changer le mot de passe admin
    await tester.tap(find.text('Changer le mot de passe admin'));
    await tester.pumpAndSettle();
    expect(find.text('Nouveau mot de passe admin'), findsOneWidget);
    expect(find.text('Confirmation'), findsOneWidget);
    expect(find.text('Annuler'), findsOneWidget);
    expect(find.text('Confirmer'), findsOneWidget);

    // Validation mot de passe trop court / non concordant
    final dialogFields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(dialogFields.at(0), 'short');
    await tester.enterText(dialogFields.at(1), 'other');
    await tester.tap(find.text('Confirmer'));
    await tester.pump();
    expect(find.text('Minimum 8 caractères requis.'), findsOneWidget);
    expect(find.text('Les mots de passe ne correspondent pas.'), findsOneWidget);

    // Soumission valide
    await tester.enterText(dialogFields.at(0), 'MonSuperMdp2026');
    await tester.enterText(dialogFields.at(1), 'MonSuperMdp2026');
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.lastNewPassword, 'MonSuperMdp2026');

    // 4. Redémarrer la caméra avec confirmation
    await tester.tap(find.text('Redémarrer la caméra'));
    await tester.pumpAndSettle();
    expect(find.text('Redémarrer la caméra ?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Redémarrer'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.rebooted, isTrue);
  });

  testWidgets('SettingsForm gère les paramètres Sirène et grise les contrôles si alarme armée/nuit', (
    WidgetTester tester,
  ) async {
    late _FakeOpenQiaraNotifier fakeNotifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(() {
            fakeNotifier = _FakeOpenQiaraNotifier(
              initialAlarm: const AlarmStatus(state: AlarmStateValue.disarmed),
            );
            return fakeNotifier;
          }),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    // Déplie la carte accordéon Sirène
    await tester.tap(find.text('Sirène'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Enregistrer les délais'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    // Validation des bornes (255 s max / 510 s max)
    final exitField = find.widgetWithText(TextFormField, '30');
    final entryField = find.widgetWithText(TextFormField, '20');
    final wailField = find.widgetWithText(TextFormField, '180');
    await tester.ensureVisible(exitField);
    await tester.enterText(exitField, '300');
    await tester.enterText(entryField, '15');
    await tester.enterText(wailField, '600');
    await tester.ensureVisible(find.text('Enregistrer les délais'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enregistrer les délais'));
    await tester.pump();
    expect(find.text('0 à 255 s'), findsWidgets);
    expect(find.text('1 à 510 s'), findsOneWidget);

    // Enregistrement valide
    await tester.enterText(find.widgetWithText(TextFormField, '300'), '45');
    await tester.enterText(find.widgetWithText(TextFormField, '600'), '240');
    await tester.ensureVisible(find.text('Enregistrer les délais'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enregistrer les délais'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.lastSirenTimings, (arming: 45, pending: 15, wail: 240));

    // Défile jusqu'aux switches & bouton Tester la sirène
    await tester.ensureVisible(find.text('Bip délais'));
    await tester.pumpAndSettle();

    // Switches & Tester la sirène actifs quand désarmée
    await tester.tap(find.text('Bip délais'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.lastDelayBeeps, isFalse);

    await tester.ensureVisible(find.text('Tester la sirène'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tester la sirène'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.sirenTested, isTrue);

    await tester.ensureVisible(find.text('Désactiver la sirène'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Désactiver la sirène'));
    await tester.pumpAndSettle();
    expect(fakeNotifier.lastSirenDisabled, isTrue);

    // Vérifie le verrouillage quand l'alarme est armée nuit
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('armed_night_scope'),
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(
            () => _FakeOpenQiaraNotifier(
              initialAlarm:
                  const AlarmStatus(state: AlarmStateValue.armedNight),
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sirène'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Tester la sirène'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    final beepsTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Bip délais'),
    );
    final disableTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Désactiver la sirène'),
    );
    final testBtn = tester.widget<OutlinedButton>(
      find.ancestor(
        of: find.text('Tester la sirène'),
        matching: find.byType(OutlinedButton),
      ),
    );
    expect(beepsTile.onChanged, isNull);
    expect(disableTile.onChanged, isNull);
    expect(testBtn.onPressed, isNull);

    expect(
      SirenConfigState.isLockedForAlarmState(AlarmStateValue.armedAway),
      isTrue,
    );
    expect(
      SirenConfigState.isLockedForAlarmState(AlarmStateValue.armedNight),
      isTrue,
    );
    expect(
      SirenConfigState.isLockedForAlarmState(AlarmStateValue.disarmed),
      isFalse,
    );
  });

  test('openEventsStream ne produit aucune DioException non gérée lors de l\'annulation de session', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) {
        req.response.bufferOutput = false;
        req.response.statusCode = 200;
        req.response.headers.set('content-type', 'text/event-stream');
        req.response.write(': connected\n\n');
        req.response.write('event: alarm\ndata: {"state":"disarmed"}\n\n');
        req.response.flush();
      });

      final client = OpenQiaraClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        adminPassword: '',
      );

      final uncaughtErrors = <Object>[];
      final streamErrors = <Object>[];
      final done = Completer<void>();

      runZonedGuarded(() async {
        try {
          // Ordre 1 : annulation du CancelToken puis du StreamSubscription
          final token1 = CancelToken();
          final stream1 = await client.openEventsStream(token1);
          final received1 = Completer<SseMessage>();
          final sub1 = stream1.listen(
            (msg) {
              if (!received1.isCompleted) received1.complete(msg);
            },
            onError: streamErrors.add,
          );
          final firstMsg = await received1.future;
          expect(firstMsg.event, 'alarm');

          token1.cancel('Arrêt session');
          await sub1.cancel();
          await Future<void>.delayed(const Duration(milliseconds: 50));

          // Ordre 2 : annulation du StreamSubscription puis du CancelToken
          final token2 = CancelToken();
          final stream2 = await client.openEventsStream(token2);
          final received2 = Completer<SseMessage>();
          final sub2 = stream2.listen(
            (msg) {
              if (!received2.isCompleted) received2.complete(msg);
            },
            onError: streamErrors.add,
          );
          await received2.future;

          unawaited(sub2.cancel());
          token2.cancel('Arrêt session');
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } finally {
          if (!done.isCompleted) done.complete();
        }
      }, (error, _) {
        uncaughtErrors.add(error);
        if (!done.isCompleted) done.complete();
      });

      await done.future;

      expect(uncaughtErrors, isEmpty);
      expect(streamErrors, isEmpty);
    }, _PassthroughHttpOverrides());
  });

  testWidgets('SensorPairingScreen propose CAM - Caméra secondaire et lance l\'appairage CAM', (
    WidgetTester tester,
  ) async {
    String? startedType;
    final fakeNotifier = _FakeOpenQiaraNotifier();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(
            () => _PairingFakeOpenQiaraNotifier(
              onStartPairing: (type) async {
                startedType = type;
                return 'sess-cam-1';
              },
            ),
          ),
        ],
        child: const MaterialApp(home: SensorPairingScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Ouvre la liste déroulante et sélectionne CAM - Caméra secondaire
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    expect(find.text('CAM - Caméra secondaire'), findsOneWidget);
    await tester.tap(find.text('CAM - Caméra secondaire').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Démarrer l\'appairage'));
    await tester.pump();
    expect(startedType, 'CAM');
    expect(
      find.textContaining('allumez la caméra secondaire'),
      findsOneWidget,
    );

    // Annule proprement pour éviter un Timer actif en fin de test
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(fakeNotifier, isNotNull);
  });

  testWidgets('CameraSensorCard pour une caméra secondaire affiche détection/clapet, options nuit/manuel, Ouvrir/Fermer, Renommer et Supprimer', (
    WidgetTester tester,
  ) async {
    bool nightAllowed = false;
    bool manualShutter = false;
    bool opened = false;
    bool closed = false;
    String? renamedTo;
    bool deleted = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SingleChildScrollView(
              child: CameraSensorCard(
                title: 'Salon',
                subtitle: 'Caméra secondaire',
                detectionLabel: 'Personne détectée',
                isAlert: true,
                reachable: true,
                camera: CameraSensorState(
                  motion: true,
                  shutterOpen: true,
                  shutterFollows:
                      manualShutter ? 'none' : (nightAllowed ? 'away' : 'all'),
                  rememberedNightAllowed: nightAllowed,
                ),
                onToggleNightAllowed: (v) async =>
                    setState(() => nightAllowed = v),
                onToggleManualShutter: (v) async =>
                    setState(() => manualShutter = v),
                onOpenShutter: () async => opened = true,
                onCloseShutter: () async => closed = true,
                onRename: (label) async => renamedTo = label,
                onDelete: () async => deleted = true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Salon'), findsOneWidget);
    expect(find.text('Caméra secondaire'), findsOneWidget);
    expect(find.text('Personne détectée'), findsOneWidget);
    expect(find.text('Cache ouvert'), findsOneWidget);

    await tester.tap(find.text('Salon'));
    await tester.pumpAndSettle();

    expect(find.text('Autoriser en mode nuit'), findsOneWidget);
    expect(find.text('Mode manuel du cache objectif'), findsOneWidget);
    expect(find.text('Ouvrir'), findsOneWidget);
    expect(find.text('Fermer'), findsOneWidget);
    expect(find.text('Renommer'), findsOneWidget);
    expect(find.text('Supprimer'), findsOneWidget);

    // Active le mode nuit
    await tester.tap(find.text('Autoriser en mode nuit'));
    await tester.pumpAndSettle();
    expect(nightAllowed, isTrue);

    // Active le mode manuel -> débloque Ouvrir / Fermer
    await tester.tap(find.text('Mode manuel du cache objectif'));
    await tester.pumpAndSettle();
    expect(manualShutter, isTrue);

    await tester.ensureVisible(find.text('Ouvrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ouvrir'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);

    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    expect(closed, isTrue);

    // Renommer
    await tester.tap(find.text('Renommer'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'Entrée',
    );
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(renamedTo, 'Entrée');

    // Supprimer
    await tester.tap(find.text('Supprimer'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Supprimer'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  test('OpenQiaraClient.setShutter transmet sensor_id pour une caméra satellite et startCameraStream lit le chemin HLS', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      Map<String, dynamic>? lastShutterBody;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/api/v1/commands/shutter' && req.method == 'POST') {
          final body = await utf8.decoder.bind(req).join();
          lastShutterBody = jsonDecode(body) as Map<String, dynamic>;
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"ok":true,"open":${lastShutterBody!['open']}}');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/commands/stream/start' &&
            req.method == 'POST') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            '{"ok":true,"hls":"/stream/index.m3u8","720":"/stream/720p/HLS_TEST.m3u8"}',
          );
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final client = OpenQiaraClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        adminPassword: '',
      );

      expect(await client.setShutter(open: true, sensorId: 30), isTrue);
      expect(lastShutterBody, {'open': true, 'sensor_id': 30});

      expect(await client.setShutter(open: false), isFalse);
      expect(lastShutterBody, {'open': false});

      expect(await client.startCameraStream(), '/stream/720p/HLS_TEST.m3u8');
    }, _PassthroughHttpOverrides());
  });

  test('Changement du mot de passe admin : modifie uniquement le hub (les satellites se synchronisent automatiquement)', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      var primaryFailPasswordUpdate = true;
      String primaryPassword = 'OldPass2026';
      var satelliteAdminPutCount = 0;

      final satSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => satSrv.close(force: true));
      satSrv.listen((req) async {
        if (req.uri.path == '/api/v1/config/admin') {
          satelliteAdminPutCount++;
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"role":"satellite","version":"1.0","uptime":10}');
        await req.response.close();
      });

      final primarySrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => primarySrv.close(force: true));
      primarySrv.listen((req) async {
        final expected =
            OpenQiaraClient.buildAuthHeaders(primaryPassword)['Authorization'];
        if (expected != null &&
            req.headers.value('authorization') != expected) {
          req.response.statusCode = 401;
          await req.response.close();
          return;
        }
        if (req.method == 'PUT' && req.uri.path == '/api/v1/config/admin') {
          if (primaryFailPasswordUpdate) {
            req.response.statusCode = 500;
            await req.response.close();
            return;
          }
          final body = await utf8.decoder.bind(req).join();
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          primaryPassword = decoded['password'].toString();
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"ok":true}');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/sensors') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode([
              {
                'id': 30,
                'type': 'CAM',
                'label': 'Garage',
                'night_allowed': false,
                'instant': false,
                'battery': 0,
                'reachable': true,
                'host': '127.0.0.1:${satSrv.port}',
              },
            ]),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/events') {
          req.response.bufferOutput = false;
          req.response.statusCode = 200;
          req.response.headers.set('content-type', 'text/event-stream');
          req.response.write(': connected\n\n');
          await req.response.flush();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          '{"uptime":1,"mqtt_connected":false,"sensor_count":1,"version":"1.0"}',
        );
        await req.response.close();
      });

      final storage = _FakeSettingsStorage();
      await storage.save(
        AppSettings(
          adminPassword: primaryPassword,
          backgroundMonitoring: false,
          localCameraIp: '127.0.0.1',
          internetAccessEnabled: true,
          internetAccessMode: InternetAccessMode.fixedPublicIp,
          fixedPublicIp: '127.0.0.1',
          cameraExternalPorts: {
            AppSettings.primaryCameraPortKey: primarySrv.port,
          },
        ),
      );

      final container = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      final sub = container.listen(openQiaraProvider, (_, __) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 180));

      // 1. Si le hub échoue -> mot de passe inchangé
      await expectLater(
        () => container
            .read(openQiaraProvider.notifier)
            .changeAdminPassword('NewPass2026'),
        throwsA(isA<DioException>()),
      );
      expect(primaryPassword, 'OldPass2026');
      expect((await storage.load()).adminPassword, 'OldPass2026');

      // 2. Hub réussit -> persiste le nouveau mot de passe sans appeler /config/admin sur le satellite
      primaryFailPasswordUpdate = false;
      await container
          .read(openQiaraProvider.notifier)
          .changeAdminPassword('NewPass2026');
      expect(primaryPassword, 'NewPass2026');
      expect((await storage.load()).adminPassword, 'NewPass2026');
      expect(satelliteAdminPutCount, 0);
    }, _PassthroughHttpOverrides());
  });

  testWidgets('SettingsForm informe de la synchronisation automatique des satellites après changement du mot de passe admin', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(
            () => _FakeOpenQiaraNotifierWithCam(),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Système'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Changer le mot de passe admin'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Changer le mot de passe admin'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Nouveau mot de passe admin'),
      'NouveauPass2026',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Confirmation'),
      'NouveauPass2026',
    );
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Mot de passe admin mis à jour. Les caméras secondaires se synchroniseront automatiquement dans la minute.',
      ),
      findsOneWidget,
    );
  });

  test('Mises à jour automatiques : modifie uniquement le hub (les satellites suivent automatiquement sa version)', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      bool hubAutoUpdate = false;
      var hubUpdatePutCount = 0;
      var satelliteUpdatePutCount = 0;

      final satSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => satSrv.close(force: true));
      satSrv.listen((req) async {
        if (req.uri.path == '/api/v1/config/update') {
          satelliteUpdatePutCount++;
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"role":"satellite","version":"1.0","uptime":10}');
        await req.response.close();
      });

      final primarySrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => primarySrv.close(force: true));
      primarySrv.listen((req) async {
        if (req.uri.path == '/api/v1/config/update') {
          if (req.method == 'PUT') {
            hubUpdatePutCount++;
            final body = await utf8.decoder.bind(req).join();
            final decoded = jsonDecode(body) as Map<String, dynamic>;
            hubAutoUpdate = decoded['auto'] == true;
          }
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'auto': hubAutoUpdate}));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/sensors') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode([
              {
                'id': 30,
                'type': 'CAM',
                'label': 'Garage',
                'night_allowed': false,
                'instant': false,
                'battery': 0,
                'reachable': true,
                'host': '127.0.0.1:${satSrv.port}',
              },
            ]),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/events') {
          req.response.bufferOutput = false;
          req.response.statusCode = 200;
          req.response.headers.set('content-type', 'text/event-stream');
          req.response.write(': connected\n\n');
          await req.response.flush();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          '{"uptime":1,"mqtt_connected":false,"sensor_count":1,"version":"1.0"}',
        );
        await req.response.close();
      });

      final storage = _FakeSettingsStorage();
      await storage.save(
        AppSettings(
          adminPassword: '',
          backgroundMonitoring: false,
          localCameraIp: '127.0.0.1',
          internetAccessEnabled: true,
          internetAccessMode: InternetAccessMode.fixedPublicIp,
          fixedPublicIp: '127.0.0.1',
          cameraExternalPorts: {
            AppSettings.primaryCameraPortKey: primarySrv.port,
          },
        ),
      );

      final container = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      final sub = container.listen(openQiaraProvider, (_, __) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 180));

      await container.read(openQiaraProvider.notifier).setAutoUpdate(true);
      expect(hubAutoUpdate, isTrue);
      expect(container.read(openQiaraProvider).autoUpdateEnabled, isTrue);
      expect(hubUpdatePutCount, 1);
      expect(satelliteUpdatePutCount, 0);

      await container.read(openQiaraProvider.notifier).setAutoUpdate(false);
      expect(hubAutoUpdate, isFalse);
      expect(container.read(openQiaraProvider).autoUpdateEnabled, isFalse);
      expect(hubUpdatePutCount, 2);
      expect(satelliteUpdatePutCount, 0);
    }, _PassthroughHttpOverrides());
  });

  testWidgets('SettingsForm informe du suivi automatique des satellites pour les mises à jour de la caméra', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(
            () => _FakeOpenQiaraNotifierWithCam(),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Système'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Activer les mises à jour de la caméra'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Vérifie toutes les 6 h et installe alarme désarmée. '
        'Les caméras secondaires suivent automatiquement la version de la caméra principale.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Activer les mises à jour de la caméra'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Mises à jour de la caméra principale activées. Les caméras secondaires suivront automatiquement sa version.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Activer les mises à jour de la caméra'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Mises à jour automatiques de la caméra principale désactivées.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('CameraTileCard aligne Lire, Stop et Retourner sur une seule ligne sans Renommer/Supprimer', (
    WidgetTester tester,
  ) async {
    bool played = false;
    bool stopped = false;
    bool expanded = false;
    bool isPlaying = false;
    bool upsideDown = false;
    bool? toggledUpsideDownTo;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SingleChildScrollView(
              child: CameraTileCard(
                cameraKey: 'cam-30',
                name: 'Salon',
                connectionStatus: CameraTileConnectionStatus.connected,
                expanded: expanded,
                onToggleExpand: () => setState(() => expanded = !expanded),
                activeVideoController: null,
                isPlaying: isPlaying,
                actionInProgress: false,
                upsideDown: upsideDown,
                onToggleUpsideDown: (next) async {
                  toggledUpsideDownTo = next;
                  setState(() => upsideDown = next);
                },
                onPlay: () async {
                  played = true;
                  setState(() => isPlaying = true);
                },
                onStop: () async {
                  stopped = true;
                  setState(() => isPlaying = false);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Repliée par défaut
    expect(find.text('Salon'), findsOneWidget);
    expect(find.text('Connectée'), findsOneWidget);
    expect(find.text('Lire'), findsNothing);

    // Dépliage
    await tester.tap(find.text('Salon'));
    await tester.pumpAndSettle();
    expect(find.text('Lire'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Retourner'), findsOneWidget);
    expect(find.text('Renommer'), findsNothing);
    expect(find.text('Supprimer'), findsNothing);

    final flipBtnFinder = find.byKey(const ValueKey('camera_upside_down_button'));
    final playBtnFinder = find.ancestor(
      of: find.text('Lire'),
      matching: find.byType(OutlinedButton),
    );
    final stopBtnFinder = find.ancestor(
      of: find.text('Stop'),
      matching: find.byType(OutlinedButton),
    );

    // Lire, Stop et Retourner sur la même ligne dans l'ordre
    final playCenter = tester.getCenter(playBtnFinder);
    final stopCenter = tester.getCenter(stopBtnFinder);
    final flipCenter = tester.getCenter(flipBtnFinder);
    expect((playCenter.dy - stopCenter.dy).abs(), lessThan(2.0));
    expect((playCenter.dy - flipCenter.dy).abs(), lessThan(2.0));
    expect(playCenter.dx, lessThan(stopCenter.dx));
    expect(stopCenter.dx, lessThan(flipCenter.dx));

    // Même police bleue au repos
    final playBlue = tester
        .widget<OutlinedButton>(playBtnFinder)
        .style!
        .foregroundColor
        ?.resolve({});
    expect(
      tester
          .widget<OutlinedButton>(stopBtnFinder)
          .style!
          .foregroundColor
          ?.resolve({}),
      playBlue,
    );
    expect(
      tester
          .widget<OutlinedButton>(flipBtnFinder)
          .style!
          .foregroundColor
          ?.resolve({}),
      playBlue,
    );

    // Bascule Retourner -> état enfoncé (FilledButton)
    await tester.tap(flipBtnFinder);
    await tester.pumpAndSettle();
    expect(toggledUpsideDownTo, isTrue);
    expect(tester.widget(flipBtnFinder), isA<FilledButton>());

    // Lecture -> Lire et Retourner grisés
    await tester.tap(playBtnFinder);
    await tester.pumpAndSettle();
    expect(played, isTrue);
    expect(tester.widget<OutlinedButton>(playBtnFinder).onPressed, isNull);
    expect(tester.widget<FilledButton>(flipBtnFinder).onPressed, isNull);

    // Stop -> réactivés
    await tester.tap(stopBtnFinder);
    await tester.pumpAndSettle();
    expect(stopped, isTrue);
    expect(tester.widget<OutlinedButton>(playBtnFinder).onPressed, isNotNull);
    expect(tester.widget<FilledButton>(flipBtnFinder).onPressed, isNotNull);
  });

  testWidgets('Accordéon des tuiles Caméra : une seule ouverte (principale par défaut) et arrêt du flux au repli', (
    WidgetTester tester,
  ) async {
    String? expandedId = 'primary';
    String? playingId;
    final stoppedIds = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              void toggle(String id) {
                setState(() {
                  if (expandedId == id) {
                    if (playingId == id) {
                      stoppedIds.add(id);
                      playingId = null;
                    }
                    expandedId = null;
                  } else {
                    if (playingId != null && playingId != id) {
                      stoppedIds.add(playingId!);
                      playingId = null;
                    }
                    expandedId = id;
                  }
                });
              }

              return SingleChildScrollView(
                child: Column(
                  children: [
                    CameraTileCard(
                      cameraKey: 'primary',
                      name: 'Caméra principale',
                      connectionStatus: CameraTileConnectionStatus.connected,
                      expanded: expandedId == 'primary',
                      onToggleExpand: () => toggle('primary'),
                      activeVideoController: null,
                      isPlaying: playingId == 'primary',
                      actionInProgress: false,
                      onPlay: () async => setState(() => playingId = 'primary'),
                      onStop: () async => setState(() => playingId = null),
                    ),
                    CameraTileCard(
                      cameraKey: '30',
                      name: 'Garage',
                      connectionStatus: CameraTileConnectionStatus.connected,
                      expanded: expandedId == '30',
                      onToggleExpand: () => toggle('30'),
                      activeVideoController: null,
                      isPlaying: playingId == '30',
                      actionInProgress: false,
                      onPlay: () async => setState(() => playingId = '30'),
                      onStop: () async => setState(() => playingId = null),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Caméra principale'), findsOneWidget);
    expect(find.text('Garage'), findsOneWidget);
    expect(find.text('Connectée'), findsNWidgets(2));
    expect(
      tester.widget<Text>(find.text('Connectée').first).style?.color,
      Colors.green,
    );
    expect(find.text('Lire'), findsOneWidget);

    OutlinedButton playButton() => tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text('Lire'),
            matching: find.byType(OutlinedButton),
          ),
        );

    await tester.ensureVisible(find.text('Lire'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lire'));
    await tester.pumpAndSettle();
    expect(playingId, 'primary');
    expect(playButton().onPressed, isNull);

    await tester.ensureVisible(find.text('Garage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Garage'));
    await tester.pumpAndSettle();
    expect(stoppedIds, ['primary']);
    expect(expandedId, '30');
    expect(playButton().onPressed, isNotNull);

    await tester.ensureVisible(find.text('Lire'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lire'));
    await tester.pumpAndSettle();
    expect(playingId, '30');

    await tester.ensureVisible(find.text('Garage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Garage'));
    await tester.pumpAndSettle();
    expect(stoppedIds, ['primary', '30']);
    expect(expandedId, isNull);
    expect(find.text('Lire'), findsNothing);
  });

  test('IpResolverClient.fetchPublicIpv4 interroge les services en cascade et n\'accepte que les IPv4 valides', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final requestedPaths = <String>[];
      server.listen((req) {
        requestedPaths.add(req.uri.path);
        if (req.uri.path == '/fail') {
          req.response.statusCode = 503;
          req.response.close();
          return;
        }
        if (req.uri.path == '/ipv6') {
          req.response.statusCode = 200;
          req.response.write('2001:db8::1\n');
          req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.write('92.162.140.242\n');
        req.response.close();
      });

      final client = IpResolverClient();
      final base = 'http://127.0.0.1:${server.port}';
      final ip = await client.fetchPublicIpv4(
        endpoints: ['$base/fail', '$base/ipv6', '$base/ok'],
      );
      expect(ip, '92.162.140.242');
      expect(requestedPaths, ['/fail', '/ipv6', '/ok']);
    }, _PassthroughHttpOverrides());
  });

  test('refreshDynamicPublicIpIfAtHome met à jour l\'URL principale dynamique uniquement au domicile', () async {
    final storage = _FakeSettingsStorage();
    await storage.save(
      const AppSettings(
        adminPassword: 'PrimaryPass2026',
        localCameraIp: '192.168.1.50',
        internetAccessEnabled: true,
        internetAccessMode: InternetAccessMode.dynamicPublicIp,
        dynamicPublicIp: '92.162.140.10',
      ),
    );

    final resolver = _FakeIpResolverClient()..publicIp = '92.162.140.99';
    var atHome = false;

    Future<LocalCameraProbeResult> probe(
      String baseUrl, {
      String adminPassword = '',
    }) async {
      if (!atHome) throw Exception('Hors réseau local');
      expect(baseUrl, 'http://192.168.1.50');
      expect(adminPassword, 'PrimaryPass2026');
      return const LocalCameraProbeResult(
        cameraIp: '192.168.1.50',
        authState: CameraAuthProbeState.authenticated,
      );
    }

    final container = ProviderContainer(
      overrides: [settingsStorageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
    await container.read(settingsProvider.future);

    // 1. Hors du domicile -> aucune modification
    expect(
      await container
          .read(settingsProvider.notifier)
          .refreshDynamicPublicIpIfAtHome(probe: probe, resolver: resolver),
      isFalse,
    );
    expect(
      (await storage.load()).effectivePrimaryBaseUrl,
      'http://92.162.140.10:8353',
    );

    // 2. Au domicile + IP inchangée -> aucune écriture inutile
    atHome = true;
    resolver.publicIp = '92.162.140.10';
    expect(
      await container
          .read(settingsProvider.notifier)
          .refreshDynamicPublicIpIfAtHome(probe: probe, resolver: resolver),
      isFalse,
    );

    // 3. Au domicile + nouvelle IP publique -> met à jour principale (:8353) et secondaires (:8354+)
    resolver.publicIp = '92.162.140.99';
    expect(
      await container
          .read(settingsProvider.notifier)
          .refreshDynamicPublicIpIfAtHome(probe: probe, resolver: resolver),
      isTrue,
    );
    final updated = await storage.load();
    expect(updated.dynamicPublicIp, '92.162.140.99');
    expect(updated.effectivePrimaryBaseUrl, 'http://92.162.140.99:8353');
  });

  testWidgets('CameraStartupCountdown décompte 6→1 (principale) et 3→1 (secondaire) puis bascule en attente fluide', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 202,
            child: CameraStartupCountdown(countdownSeconds: 6),
          ),
        ),
      ),
    );

    expect(find.text('6'), findsOneWidget);
    expect(find.text('Ouverture du flux vidéo…'), findsOneWidget);

    for (var expected = 5; expected >= 1; expected--) {
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('$expected'), findsOneWidget);
    }

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('0'), findsNothing);
    expect(
      find.byKey(const ValueKey('countdown_connecting_icon')),
      findsOneWidget,
    );
    expect(find.text('Connexion au flux…'), findsOneWidget);

    // Variante caméra secondaire (3 s)
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 202,
            child: CameraStartupCountdown(
              key: ValueKey('secondary_countdown'),
              countdownSeconds: 3,
            ),
          ),
        ),
      ),
    );

    expect(find.text('3'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.byKey(const ValueKey('countdown_connecting_icon')),
      findsOneWidget,
    );
  });

  testWidgets('CameraTileCard affiche le compte à rebours (6 s principale / 3 s secondaire) et l\'arrête dès que le flux démarre', (
    WidgetTester tester,
  ) async {
    bool isLoading = true;
    late void Function(VoidCallback) update;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return SingleChildScrollView(
                child: CameraTileCard(
                  cameraKey: 'primary',
                  name: 'Caméra principale',
                  connectionStatus: CameraTileConnectionStatus.connected,
                  expanded: true,
                  onToggleExpand: () {},
                  activeVideoController: null,
                  isPlaying: false,
                  isLoadingStream: isLoading,
                  countdownSeconds: 6,
                  actionInProgress: false,
                  onPlay: () async {},
                  onStop: () async {},
                ),
              );
            },
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.byType(CameraStartupCountdown), findsOneWidget);
    expect(find.text('6'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    expect(find.text('4'), findsOneWidget);

    final playBtn = tester.widget<OutlinedButton>(
      find.ancestor(
        of: find.text('Lire'),
        matching: find.byType(OutlinedButton),
      ),
    );
    expect(playBtn.onPressed, isNull);

    update(() => isLoading = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(CameraStartupCountdown), findsNothing);
  });

  test('isCameraFirstFrameReady détecte correctement l\'arrivée de la première image vidéo', () {
    expect(isCameraFirstFrameReady(const PlayerState()), isFalse);
    expect(
      isCameraFirstFrameReady(
        const PlayerState(playing: true, buffering: false),
      ),
      isFalse,
    );
    expect(
      isCameraFirstFrameReady(
        const PlayerState(
          playing: false,
          width: 1280,
          height: 720,
          buffering: false,
        ),
      ),
      isFalse,
    );
    expect(
      isCameraFirstFrameReady(
        const PlayerState(
          playing: true,
          width: 1280,
          height: 720,
          buffering: true,
          position: Duration.zero,
        ),
      ),
      isTrue,
    );
    expect(
      isCameraFirstFrameReady(
        const PlayerState(
          playing: true,
          videoParams: VideoParams(w: 1280, h: 720),
          buffering: true,
        ),
      ),
      isTrue,
    );
    expect(
      isCameraFirstFrameReady(
        const PlayerState(
          playing: true,
          position: Duration(milliseconds: 250),
        ),
      ),
      isTrue,
    );
  });

  test('SecondaryCameraController lit et règle upside_down via GET/PUT /api/v1/config/camera de la caméra CAM ciblée', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      var serverUpsideDown = false;
      String? lastAuthHeader;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        lastAuthHeader = req.headers.value('authorization');
        if (req.uri.path == '/api/v1/config/camera' && req.method == 'GET') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"upside_down":$serverUpsideDown}');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/config/camera' && req.method == 'PUT') {
          final body = await utf8.decoder.bind(req).join();
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          serverUpsideDown = decoded['upside_down'] == true;
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"upside_down":$serverUpsideDown}');
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final cam = Sensor.fromJson({
        'id': 30,
        'type': 'CAM',
        'label': 'Jardin',
        'host': '127.0.0.1:${server.port}',
      });
      final controller = SecondaryCameraController();

      expect(
        controller.streamUrlFor(cam),
        'http://127.0.0.1:${server.port}/stream/index.m3u8',
      );
      expect(
        ServerStatus.fromJson(const {
          'role': 'satellite',
          'version': 'v0.1.0',
          'uptime': 42,
        }).isSatellite,
        isTrue,
      );

      expect(
        await controller.fetchUpsideDown(cam, adminPassword: 'SecretPass2026'),
        isFalse,
      );
      expect(
        await controller.setUpsideDown(
          cam,
          true,
          adminPassword: 'SecretPass2026',
        ),
        isTrue,
      );
      expect(serverUpsideDown, isTrue);
      expect(
        await controller.fetchUpsideDown(cam, adminPassword: 'SecretPass2026'),
        isTrue,
      );
      expect(
        lastAuthHeader,
        'Basic ${base64Encode(utf8.encode('admin:SecretPass2026'))}',
      );
    }, _PassthroughHttpOverrides());
  });

  test('SettingsNotifier gère la création, l\'unicité d\'affectation, le réordonnancement et la suppression des pièces', () async {
    final storage = _FakeSettingsStorage();
    final container = ProviderContainer(
      overrides: [settingsStorageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    final notifier = container.read(settingsProvider.notifier);

    // 1. Création de deux pièces vides
    final sejour = await notifier.addRoom('Séjour');
    final salon = await notifier.addRoom('Salon');
    expect(sejour.sensorKeys, isEmpty);
    expect(salon.sensorKeys, isEmpty);
    expect((await storage.load()).rooms.map((r) => r.name), ['Séjour', 'Salon']);

    // 2. Association de la caméra principale et du capteur 3 à Séjour
    await notifier.assignSensorsToRoom(
      sejour.id,
      {RoomGroup.primaryCameraSensorKey, '3'},
    );
    var rooms = (await storage.load()).rooms;
    expect(
      rooms.firstWhere((r) => r.id == sejour.id).sensorKeys,
      containsAll([RoomGroup.primaryCameraSensorKey, '3']),
    );

    // 3. Associer les capteurs ['5', '3'] (ordre conservé + retrait de '3' de Séjour)
    await notifier.assignSensorsToRoom(salon.id, ['5', '3']);
    rooms = (await storage.load()).rooms;
    expect(
      rooms.firstWhere((r) => r.id == sejour.id).sensorKeys,
      [RoomGroup.primaryCameraSensorKey],
    );
    expect(
      rooms.firstWhere((r) => r.id == salon.id).sensorKeys,
      ['5', '3'],
    );

    // 4. Désélection d'un capteur dans Salon
    await notifier.assignSensorsToRoom(salon.id, {'3'});
    rooms = (await storage.load()).rooms;
    expect(rooms.firstWhere((r) => r.id == salon.id).sensorKeys, ['3']);

    // 5. Réordonnancement haut / bas
    await notifier.moveRoom(salon.id, delta: -1);
    expect((await storage.load()).rooms.map((r) => r.name), ['Salon', 'Séjour']);

    await notifier.moveRoom(salon.id, delta: 1);
    expect((await storage.load()).rooms.map((r) => r.name), ['Séjour', 'Salon']);

    // 6. Suppression d'une pièce -> ses capteurs ne sont plus associés à aucune pièce
    await notifier.deleteRoom(salon.id);
    rooms = (await storage.load()).rooms;
    expect(rooms.map((r) => r.name), ['Séjour']);
    expect(rooms.expand((r) => r.sensorKeys).contains('3'), isFalse);
  });

  testWidgets('RoomGroupSection et dialogues d\'ajout / sélection de capteurs fonctionnent sans overflow', (
    WidgetTester tester,
  ) async {
    bool movedUp = false;
    bool movedDown = false;
    bool edited = false;
    bool deleted = false;
    String? createdRoomName;
    List<String>? selectedSensors;

    const room = RoomGroup(
      id: 'room_1',
      name: 'Séjour principal',
      sensorKeys: [RoomGroup.primaryCameraSensorKey],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: Builder(
              builder: (context) => SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    RoomGroupSection(
                      room: room,
                      canMoveUp: false,
                      canMoveDown: true,
                      onMoveUp: () => movedUp = true,
                      onMoveDown: () => movedDown = true,
                      onEditSensors: () async {
                        edited = true;
                        selectedSensors = await showRoomSensorsDialog(
                          context,
                          roomName: room.name,
                          options: const [
                            RoomSensorOption(
                              key: RoomGroup.primaryCameraSensorKey,
                              label: 'Caméra principale',
                              typeLabel: 'Caméra principale',
                            ),
                            RoomSensorOption(
                              key: '3',
                              label: 'Porte entrée',
                              typeLabel: 'Détecteur d\'ouverture',
                              otherRoomName: 'Cuisine',
                            ),
                            RoomSensorOption(
                              key: '7',
                              label: 'Fenêtre',
                              typeLabel: 'Détecteur d\'ouverture',
                            ),
                          ],
                          initiallySelected: const [
                            RoomGroup.primaryCameraSensorKey,
                          ],
                        );
                      },
                      onDelete: () async {
                        final confirmed = await showDeleteRoomDialog(
                          context,
                          roomName: room.name,
                        );
                        if (confirmed) deleted = true;
                      },
                      children: const [Text('Tuile Caméra principale')],
                    ),
                    TextButton(
                      onPressed: () async {
                        createdRoomName = await showAddRoomDialog(context);
                        if (createdRoomName != null && context.mounted) {
                          selectedSensors = await showRoomSensorsDialog(
                            context,
                            roomName: createdRoomName!,
                            options: const [
                              RoomSensorOption(
                                key: RoomGroup.primaryCameraSensorKey,
                                label: 'Caméra principale',
                                typeLabel: 'Caméra principale',
                              ),
                            ],
                            initiallySelected: const [],
                            cancelLabel: 'Plus tard',
                          );
                        }
                      },
                      child: const Text('Ouvrir ajout pièce'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Vérifie la présence sur la même ligne des boutons flèche haut, flèche bas, Capteurs et Supprimer
    final upBtn = tester.widget<IconButton>(
      find.byKey(const ValueKey('room_up_room_1')),
    );
    final downBtn = tester.widget<IconButton>(
      find.byKey(const ValueKey('room_down_room_1')),
    );
    expect(upBtn.onPressed, isNull);
    expect(downBtn.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('room_down_room_1')));
    await tester.pumpAndSettle();
    expect(movedUp, isFalse);
    expect(movedDown, isTrue);

    // Dialogue Capteurs : désélectionne la caméra principale et sélectionne un capteur issu d'une autre pièce
    await tester.tap(find.byKey(const ValueKey('room_sensors_room_1')));
    await tester.pumpAndSettle();
    expect(find.text('Capteurs — Séjour principal'), findsOneWidget);
    expect(
      find.textContaining('Actuellement dans : Cuisine'),
      findsOneWidget,
    );

    // Les capteurs associés sont affichés en premier, avant les autres capteurs
    expect(find.text('Associés à la pièce'), findsOneWidget);
    expect(find.text('Autres capteurs'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Caméra principale')).dy,
      lessThan(tester.getTopLeft(find.text('Porte entrée')).dy),
    );

    // Sélectionne « Porte entrée » -> monte dynamiquement dans la section des associés
    await tester.tap(find.text('Porte entrée'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('room_sensor_selected_3')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.text('Porte entrée')).dy,
      lessThan(tester.getTopLeft(find.text('Fenêtre')).dy),
    );

    // Monte « Porte entrée » au-dessus de « Caméra principale » via la flèche haut
    await tester.tap(find.byKey(const ValueKey('room_sensor_up_3')));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Porte entrée')).dy,
      lessThan(tester.getTopLeft(find.text('Caméra principale')).dy),
    );

    // Désélectionne « Caméra principale » -> redescend dynamiquement dans « Autres capteurs »
    await tester.tap(find.text('Caméra principale'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        const ValueKey(
          'room_sensor_unselected_${RoomGroup.primaryCameraSensorKey}',
        ),
      ),
      findsOneWidget,
    );

    // Sélectionne « Fenêtre » -> ajouté en fin des associés : ordre ['3', '7']
    await tester.tap(find.text('Fenêtre'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(edited, isTrue);
    expect(selectedSensors, ['3', '7']);

    // Bouton Supprimer -> demande confirmation (Annuler ne supprime pas, Supprimer confirme)
    await tester.tap(find.byKey(const ValueKey('room_delete_room_1')));
    await tester.pumpAndSettle();
    expect(find.text('Supprimer la pièce ?'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(deleted, isFalse);

    await tester.tap(find.byKey(const ValueKey('room_delete_room_1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Supprimer'),
      ),
    );
    await tester.pumpAndSettle();
    expect(deleted, isTrue);

    // Dialogue Ajouter une pièce -> propose aussitôt d'associer des capteurs
    await tester.tap(find.text('Ouvrir ajout pièce'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Nom de la pièce'),
      '  Salon  ',
    );
    await tester.tap(find.text('Ajouter'));
    await tester.pumpAndSettle();
    expect(createdRoomName, 'Salon');
    expect(find.text('Capteurs — Salon'), findsOneWidget);
    expect(find.text('Plus tard'), findsOneWidget);
    await tester.tap(find.text('Caméra principale'));
    await tester.tap(find.text('Valider'));
    await tester.pumpAndSettle();
    expect(selectedSensors, [RoomGroup.primaryCameraSensorKey]);
  });

  test('updateSensor réussit sans erreur si PUT expire (receiveTimeout) mais que GET /sensors confirme le renommage', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      var currentLabel = 'Caméra Garage';
      var applyOnPut = true;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.method == 'PUT' && req.uri.path == '/api/v1/sensors/30') {
          final body = await utf8.decoder.bind(req).join();
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          if (applyOnPut && decoded['label'] != null) {
            currentLabel = decoded['label'].toString();
          }
          // Simule une réponse plus lente que receiveTimeout
          await Future<void>.delayed(const Duration(milliseconds: 250));
          try {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write('{"ok":true}');
            await req.response.close();
          } catch (_) {}
          return;
        }
        if (req.uri.path == '/api/v1/sensors') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode([
              {
                'id': 30,
                'type': 'CAM',
                'label': currentLabel,
                'night_allowed': false,
                'instant': false,
                'battery': 0,
                'reachable': true,
                'host': '192.168.1.21',
              },
            ]),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/events') {
          req.response.bufferOutput = false;
          req.response.statusCode = 200;
          req.response.headers.set('content-type', 'text/event-stream');
          req.response.write(': connected\n\n');
          await req.response.flush();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          '{"uptime":1,"mqtt_connected":false,"sensor_count":1,"version":"1.0"}',
        );
        await req.response.close();
      });

      final storage = _FakeSettingsStorage();
      await storage.save(
        AppSettings(
          adminPassword: '',
          backgroundMonitoring: false,
          localCameraIp: '127.0.0.1',
          internetAccessEnabled: true,
          internetAccessMode: InternetAccessMode.fixedPublicIp,
          fixedPublicIp: '127.0.0.1',
          cameraExternalPorts: {
            AppSettings.primaryCameraPortKey: server.port,
          },
        ),
      );

      final container = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      final sub = container.listen(openQiaraProvider, (_, __) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 180));

      // 1. Timeout sur PUT, mais le serveur a bien appliqué le nouveau nom -> succès silencieux
      await container.read(openQiaraProvider.notifier).updateSensor(
            30,
            label: 'Caméra Entrée',
            receiveTimeout: const Duration(milliseconds: 80),
          );
      expect(
        container.read(openQiaraProvider).sensors.first.label,
        'Caméra Entrée',
      );

      // 2. Timeout sur PUT et le serveur n'a PAS appliqué le nouveau nom -> lève bien DioException
      applyOnPut = false;
      await expectLater(
        () => container.read(openQiaraProvider.notifier).updateSensor(
              30,
              label: 'Nom Refusé',
              receiveTimeout: const Duration(milliseconds: 80),
            ),
        throwsA(isA<DioException>()),
      );
    }, _PassthroughHttpOverrides());
  });

  testWidgets('SettingsForm replie et déplie ses tuiles en accordéon (une seule tuile ouverte à la fois)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_FakeSettingsStorage()),
          openQiaraProvider.overrideWith(_FakeOpenQiaraNotifier.new),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsForm())),
      ),
    );
    await tester.pumpAndSettle();

    // Par défaut : seule "Connexion aux caméras" est dépliée
    expect(find.text('Associer la caméra principale'), findsOneWidget);
    expect(find.text('Accès depuis internet'), findsNothing);
    expect(find.text('Enregistrer les délais'), findsNothing);
    expect(find.text('Version d\'openqiarad'), findsNothing);

    // Ouvrir "Connexion depuis Internet" replie "Connexion aux caméras"
    await tester.tap(find.text('Connexion depuis Internet'));
    await tester.pumpAndSettle();
    expect(find.text('Associer la caméra principale'), findsNothing);
    expect(find.text('Accès depuis internet'), findsOneWidget);

    // Ouvrir "Sirène" replie "Connexion depuis Internet"
    await tester.tap(find.text('Sirène'));
    await tester.pumpAndSettle();
    expect(find.text('Accès depuis internet'), findsNothing);
    expect(find.text('Enregistrer les délais'), findsOneWidget);

    // Cliquer à nouveau sur "Sirène" replie toutes les tuiles
    await tester.tap(find.text('Sirène'));
    await tester.pumpAndSettle();
    expect(find.text('Enregistrer les délais'), findsNothing);
  });

  testWidgets('RoomGroupSection en lecture seule (Non localisé) masque flèches, Capteurs et Supprimer', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RoomGroupSection(
            room: RoomGroup(id: '__unassigned__', name: 'Non localisé'),
            readOnly: true,
            children: [Text('Porte entrée')],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Non localisé'), findsOneWidget);
    expect(find.text('Porte entrée'), findsOneWidget);
    expect(find.text('Capteurs'), findsNothing);
    expect(find.text('Supprimer'), findsNothing);
    expect(find.byIcon(Icons.arrow_upward), findsNothing);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);
  });
}

class _PairingFakeOpenQiaraNotifier extends _FakeOpenQiaraNotifier {
  final Future<String> Function(String type) onStartPairing;

  _PairingFakeOpenQiaraNotifier({required this.onStartPairing});

  @override
  Future<String> startSensorPairing(String type) => onStartPairing(type);

  @override
  Future<Map<String, dynamic>> pollSensorPairing(String session) async =>
      {'done': false};

  @override
  Future<void> cancelSensorPairing(String session) async {}
}

class _FakeOpenQiaraNotifierWithCam extends _FakeOpenQiaraNotifier {
  @override
  OpenQiaraState build() {
    return super.build().copyWith(
      sensors: [
        Sensor.fromJson({
          'id': 30,
          'type': 'CAM',
          'label': 'Salon',
          'host': '192.168.1.21',
        }),
      ],
    );
  }
}

class _PassthroughHttpOverrides extends HttpOverrides {}
