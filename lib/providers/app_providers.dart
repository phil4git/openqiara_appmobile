import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/app_settings.dart';
import '../models/openqiara_models.dart';
import '../services/fcm_service.dart';
import '../services/ip_resolver_client.dart';
import '../services/notification_service.dart';
import '../services/openqiara_client.dart';
import '../services/settings_storage.dart';

final settingsStorageProvider = Provider<SettingsStorage>(
  (ref) => SettingsStorage(),
);

final notificationServiceProvider = Provider<NotificationService>(
  (ref) => NotificationService.instance,
);

final fcmServiceProvider = Provider<FcmService>(
  (ref) => FcmService.instance,
);

final ipResolverProvider = Provider<IpResolverClient>(
  (ref) => IpResolverClient(),
);

enum CameraAuthProbeState {
  /// Caméra joignable sans mot de passe (aucun mot de passe admin défini).
  noPasswordRequired,

  /// Caméra joignable et authentifiée avec le mot de passe admin fourni.
  authenticated,

  /// Caméra joignable mais accès refusé (401/403) : mot de passe admin requis.
  passwordRequired,
}

class LocalCameraProbeResult {
  final ServerStatus? status;
  final String cameraIp;
  final CameraAuthProbeState authState;

  const LocalCameraProbeResult({
    this.status,
    required this.cameraIp,
    this.authState = CameraAuthProbeState.noPasswordRequired,
  });
}

typedef LocalCameraProbe = Future<LocalCameraProbeResult> Function(
  String baseUrl, {
  String adminPassword,
});

typedef LocalCameraSetAdminPassword = Future<void> Function(
  String baseUrl,
  String newPassword, {
  String currentPassword,
});

/// Sonde de connectivité locale vers `GET <baseUrl>/api/v1/status` d'openqiarad,
/// détecte si un mot de passe admin est exigé (401/403) ou absent, et résout l'IPv4 locale.
final localCameraProbeProvider = Provider<LocalCameraProbe>(
  (ref) => (String baseUrl, {String adminPassword = ''}) async {
    final host = Uri.tryParse(baseUrl)?.host ?? '';

    Future<String> resolveIp() async {
      var resolvedIp = host;
      final parsed = InternetAddress.tryParse(host);
      if (parsed != null) {
        resolvedIp = parsed.address;
      } else if (host.isNotEmpty) {
        try {
          final addrs = await InternetAddress.lookup(
            host,
            type: InternetAddressType.IPv4,
          );
          if (addrs.isNotEmpty) {
            resolvedIp = addrs.first.address;
          }
        } catch (_) {
          // Garde l'hôte en repli si la résolution IPv4 échoue
        }
      }
      return resolvedIp;
    }

    final client = OpenQiaraClient(
      baseUrl: baseUrl,
      adminPassword: adminPassword,
    );

    try {
      final status = await client.fetchStatus();
      final resolvedIp = await resolveIp();

      if (adminPassword.isEmpty) {
        return LocalCameraProbeResult(
          status: status,
          cameraIp: resolvedIp,
          authState: CameraAuthProbeState.noPasswordRequired,
        );
      }

      // Un mot de passe était déjà connu : vérifie si l'authentification est
      // activée côté caméra (sinon la caméra est ouverte et sans mot de passe).
      bool? passwordSet;
      try {
        passwordSet = await client.fetchAdminPasswordSet();
      } catch (_) {
        passwordSet = null;
      }

      return LocalCameraProbeResult(
        status: status,
        cameraIp: resolvedIp,
        authState: passwordSet == false
            ? CameraAuthProbeState.noPasswordRequired
            : CameraAuthProbeState.authenticated,
      );
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 401 || code == 403) {
        final resolvedIp = await resolveIp();
        return LocalCameraProbeResult(
          status: null,
          cameraIp: resolvedIp,
          authState: CameraAuthProbeState.passwordRequired,
        );
      }
      rethrow;
    }
  },
);

/// Configure un nouveau mot de passe admin sur une caméra locale (`PUT /api/v1/config/admin`).
final localCameraSetAdminPasswordProvider =
    Provider<LocalCameraSetAdminPassword>(
  (ref) => (
    String baseUrl,
    String newPassword, {
    String currentPassword = '',
  }) async {
    await OpenQiaraClient(
      baseUrl: baseUrl,
      adminPassword: currentPassword,
    ).setAdminPassword(newPassword);
  },
);

/// Charge et persiste la configuration dans flutter_secure_storage
class SettingsNotifier extends AsyncNotifier<AppSettings> {
  @override
  Future<AppSettings> build() async {
    return ref.read(settingsStorageProvider).load();
  }

  Future<void> updateSettings(AppSettings next) async {
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
  }

  /// Recharge les réglages depuis le stockage chiffré (utile au retour au
  /// premier plan si le handler FCM en arrière-plan a mis à jour `dynamicPublicIp`).
  Future<void> reloadFromStorage() async {
    final loaded = await ref.read(settingsStorageProvider).load();
    final current = state.valueOrNull;
    if (current != null &&
        current.dynamicPublicIp == loaded.dynamicPublicIp &&
        current.localCameraIp == loaded.localCameraIp &&
        current.adminPassword == loaded.adminPassword) {
      return;
    }
    state = AsyncData(loaded);
  }

  /// Applique en mémoire une nouvelle IP publique dynamique reçue par notification
  /// `public_ip_changed` de la caméra.
  Future<void> applyDynamicPublicIp(String newIp) async {
    final cleanIp = IpResolverClient.extractCleanHost(newIp);
    if (!IpResolverClient.isValidIpv4Address(cleanIp)) return;
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    if (IpResolverClient.extractCleanHost(current.dynamicPublicIp) == cleanIp) {
      return;
    }
    final next = current.copyWith(dynamicPublicIp: cleanIp);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
  }

  /// Persiste immédiatement l'IP locale connue de la caméra principale (validée à l'étape 1),
  /// indépendamment du mode de connexion choisi ensuite (local ou Internet).
  Future<void> saveLocalCameraIp(String localIp) async {
    final cleanIp = IpResolverClient.extractCleanHost(localIp);
    if (cleanIp.isEmpty) return;
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    if (current.knownLocalCameraIp == cleanIp) return;
    final next = current.copyWith(localCameraIp: cleanIp);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
  }

  /// Vérifie si le téléphone est sur le réseau local du domicile (en sondant
  /// la caméra principale sur son IP locale). Si c'est le cas et que le mode
  /// IP publique dynamique est actif, vérifie l'IPv4 publique courante et met
  /// automatiquement à jour l'IP publique dynamique si elle a changé.
  Future<bool> refreshDynamicPublicIpIfAtHome({
    required LocalCameraProbe probe,
    required IpResolverClient resolver,
  }) async {
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    if (!current.usesDynamicPublicIp) return false;

    final localUrl = current.primaryLocalBaseUrl.isNotEmpty
        ? current.primaryLocalBaseUrl
        : 'http://openqiara.local';

    try {
      final probeResult = await probe(
        localUrl,
        adminPassword: current.adminPassword,
      );
      if (probeResult.authState == CameraAuthProbeState.passwordRequired) {
        return false;
      }
    } catch (_) {
      // Hors du réseau local du domicile (4G/5G ou autre Wi-Fi) : ne rien modifier
      return false;
    }

    final String newPublicIp;
    try {
      newPublicIp = await resolver.fetchPublicIpv4();
    } catch (_) {
      return false;
    }
    if (!IpResolverClient.isValidIpv4Address(newPublicIp)) return false;

    final latest = state.valueOrNull ?? current;
    if (!latest.usesDynamicPublicIp) return false;

    final currentDynamic =
        IpResolverClient.extractCleanHost(latest.dynamicPublicIp);
    if (currentDynamic == newPublicIp) {
      return false;
    }

    final next = latest.copyWith(dynamicPublicIp: newPublicIp);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
    return true;
  }

  /// Ajoute une pièce vide dans l'onglet Accueil.
  Future<RoomGroup> addRoom(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Le nom de la pièce ne peut pas être vide.');
    }
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    final existingIds = current.rooms.map((r) => r.id).toSet();
    var seq = DateTime.now().microsecondsSinceEpoch;
    var id = 'room_$seq';
    while (existingIds.contains(id)) {
      seq++;
      id = 'room_$seq';
    }
    final room = RoomGroup(id: id, name: trimmed);
    final next = current.copyWith(rooms: [...current.rooms, room]);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
    return room;
  }

  /// Supprime une pièce ; les capteurs qui y étaient rattachés deviennent non associés.
  Future<void> deleteRoom(String roomId) async {
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    final nextRooms = current.rooms.where((r) => r.id != roomId).toList();
    if (nextRooms.length == current.rooms.length) return;
    final next = current.copyWith(rooms: nextRooms);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
  }

  /// Associe exactement [selectedSensorKeys] (en conservant leur ordre) à la
  /// pièce [roomId] et retire automatiquement ces capteurs de toute autre pièce.
  Future<void> assignSensorsToRoom(
    String roomId,
    Iterable<String> selectedSensorKeys,
  ) async {
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    if (!current.rooms.any((r) => r.id == roomId)) return;

    final ordered = <String>[];
    final seen = <String>{};
    for (final raw in selectedSensorKeys) {
      final k = raw.trim();
      if (k.isNotEmpty && seen.add(k)) {
        ordered.add(k);
      }
    }

    final nextRooms = current.rooms.map((room) {
      if (room.id == roomId) {
        return room.copyWith(sensorKeys: ordered);
      }
      final remaining =
          room.sensorKeys.where((k) => !seen.contains(k)).toList();
      return room.copyWith(sensorKeys: remaining);
    }).toList();

    final next = current.copyWith(rooms: nextRooms);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
  }

  /// Déplace une pièce vers le haut (`delta = -1`) ou vers le bas (`delta = 1`).
  Future<void> moveRoom(String roomId, {required int delta}) async {
    final current = state.valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    final index = current.rooms.indexWhere((r) => r.id == roomId);
    if (index < 0) return;
    final targetIndex = index + delta;
    if (targetIndex < 0 || targetIndex >= current.rooms.length) return;

    final nextRooms = [...current.rooms];
    final moved = nextRooms.removeAt(index);
    nextRooms.insert(targetIndex, moved);

    final next = current.copyWith(rooms: nextRooms);
    await ref.read(settingsStorageProvider).save(next);
    state = AsyncData(next);
  }
}

/// Service d'accès aux caméras secondaires (satellites) découvertes via
/// `/api/v1/sensors` (`type == "CAM"`, IP locale dans `sensor.host`).
/// Utilise l'URL publique (`http://<hôte>:<port>`) lorsque l'accès depuis
/// Internet est configuré, sinon l'URL locale (`http://<host>`).
/// Un satellite expose `GET /api/v1/status` et `GET /stream/index.m3u8` ;
/// le pilotage du clapet passe par le hub (`POST /api/v1/commands/shutter` + `sensor_id`).
class SecondaryCameraController {
  SecondaryCameraController();

  String requireBaseUrl(
    Sensor camera, {
    AppSettings? settings,
    List<Sensor> secondaryCameras = const [],
  }) {
    final url = settings != null
        ? settings.effectiveSecondaryBaseUrl(camera, secondaryCameras)
        : camera.localBaseUrl;
    if (url == null || url.isEmpty) {
      throw StateError(
        'Adresse IP locale de « ${camera.label} » non encore annoncée par la caméra.',
      );
    }
    return url;
  }

  /// URL directe du flux HLS servi par une caméra satellite (`<baseUrl>/stream/index.m3u8`).
  String streamUrlFor(
    Sensor camera, {
    AppSettings? settings,
    List<Sensor> secondaryCameras = const [],
  }) =>
      '${requireBaseUrl(camera, settings: settings, secondaryCameras: secondaryCameras)}/stream/index.m3u8';

  OpenQiaraClient _clientFor(
    Sensor camera, {
    required String adminPassword,
    AppSettings? settings,
    List<Sensor> secondaryCameras = const [],
  }) =>
      OpenQiaraClient(
        baseUrl: requireBaseUrl(
          camera,
          settings: settings,
          secondaryCameras: secondaryCameras,
        ),
        adminPassword: adminPassword,
      );

  /// Vérifie si la caméra secondaire est joignable sur son URL effective (`GET /api/v1/status`).
  Future<bool> checkReachable(
    Sensor camera, {
    required String adminPassword,
    AppSettings? settings,
    List<Sensor> secondaryCameras = const [],
  }) async {
    final url = settings != null
        ? settings.effectiveSecondaryBaseUrl(camera, secondaryCameras)
        : camera.localBaseUrl;
    if (url == null || url.isEmpty) return false;
    try {
      await _clientFor(
        camera,
        adminPassword: adminPassword,
        settings: settings,
        secondaryCameras: secondaryCameras,
      ).fetchStatus();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Lit le paramètre `upside_down` d'une caméra secondaire (`GET /api/v1/config/camera`).
  Future<bool> fetchUpsideDown(
    Sensor camera, {
    required String adminPassword,
    AppSettings? settings,
    List<Sensor> secondaryCameras = const [],
  }) async {
    return _clientFor(
      camera,
      adminPassword: adminPassword,
      settings: settings,
      secondaryCameras: secondaryCameras,
    ).fetchCameraUpsideDown();
  }

  /// Modifie le paramètre `upside_down` d'une caméra secondaire (`PUT /api/v1/config/camera`).
  Future<bool> setUpsideDown(
    Sensor camera,
    bool upsideDown, {
    required String adminPassword,
    AppSettings? settings,
    List<Sensor> secondaryCameras = const [],
  }) async {
    return _clientFor(
      camera,
      adminPassword: adminPassword,
      settings: settings,
      secondaryCameras: secondaryCameras,
    ).setCameraUpsideDown(upsideDown);
  }
}

final secondaryCameraControllerProvider = Provider<SecondaryCameraController>(
  (ref) => SecondaryCameraController(),
);

final settingsProvider =
    AsyncNotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

enum ConnectionStatus {
  unconfigured,
  connecting,
  connected,
  reconnecting,
  paused,
}

class OpenQiaraState {
  final ConnectionStatus connection;
  final String? resolvedBaseUrl;
  final ServerStatus? status;
  final AlarmStatus? alarm;
  final List<Sensor> sensors;
  final CameraSensorState camera;
  final SirenConfigState sirenConfig;
  final bool? autoUpdateEnabled;
  final bool? pushEnabled;
  final bool? webUiEnabled;
  final bool? homeKitEnabled;
  final bool? cameraUpsideDown;
  final String? cameraBitrate;
  final bool commandInProgress;
  final String? lastMessage;

  const OpenQiaraState({
    this.connection = ConnectionStatus.unconfigured,
    this.resolvedBaseUrl,
    this.status,
    this.alarm,
    this.sensors = const [],
    this.camera = const CameraSensorState(shutterFollows: 'all'),
    this.sirenConfig = const SirenConfigState(),
    this.autoUpdateEnabled,
    this.pushEnabled,
    this.webUiEnabled,
    this.homeKitEnabled,
    this.cameraUpsideDown,
    this.cameraBitrate,
    this.commandInProgress = false,
    this.lastMessage,
  });

  /// Capteur `CAM` représentant la caméra principale (`main == true`), s'il est
  /// remonté par la version d'openqiarad connectée.
  Sensor? get mainCameraSensor =>
      sensors.where((s) => s.isMainCamera).firstOrNull;

  /// Nom affiché de la caméra principale (libellé configuré sur le capteur
  /// `main: true`, sinon « Caméra principale »).
  String get primaryCameraLabel =>
      mainCameraSensor?.label ?? 'Caméra principale';

  /// Liste des caméras secondaires satellites (`type == "CAM"` et `main != true`).
  List<Sensor> get secondaryCameraSensors =>
      sensors.where((s) => s.isSecondaryCamera).toList();

  /// Capteurs hors caméra principale (utilisé pour éviter le doublon lorsque
  /// l'API remonte la caméra principale dans `/api/v1/sensors` avec `main: true`).
  List<Sensor> get nonMainSensors =>
      sensors.where((s) => !s.isMainCamera).toList();

  String? get effectiveStreamUrl => resolvedBaseUrl != null
      ? '$resolvedBaseUrl/stream/720p/HLS_TEST.m3u8'
      : null;

  OpenQiaraState copyWith({
    ConnectionStatus? connection,
    String? resolvedBaseUrl,
    ServerStatus? status,
    AlarmStatus? alarm,
    List<Sensor>? sensors,
    CameraSensorState? camera,
    SirenConfigState? sirenConfig,
    bool? autoUpdateEnabled,
    bool? pushEnabled,
    bool? webUiEnabled,
    bool? homeKitEnabled,
    bool? cameraUpsideDown,
    String? cameraBitrate,
    bool? commandInProgress,
    String? lastMessage,
  }) {
    return OpenQiaraState(
      connection: connection ?? this.connection,
      resolvedBaseUrl: resolvedBaseUrl ?? this.resolvedBaseUrl,
      status: status ?? this.status,
      alarm: alarm ?? this.alarm,
      sensors: sensors ?? this.sensors,
      camera: camera ?? this.camera,
      sirenConfig: sirenConfig ?? this.sirenConfig,
      autoUpdateEnabled: autoUpdateEnabled ?? this.autoUpdateEnabled,
      pushEnabled: pushEnabled ?? this.pushEnabled,
      webUiEnabled: webUiEnabled ?? this.webUiEnabled,
      homeKitEnabled: homeKitEnabled ?? this.homeKitEnabled,
      cameraUpsideDown: cameraUpsideDown ?? this.cameraUpsideDown,
      cameraBitrate: cameraBitrate ?? this.cameraBitrate,
      commandInProgress: commandInProgress ?? this.commandInProgress,
      lastMessage: lastMessage ?? this.lastMessage,
    );
  }
}

/// Gère le cycle de vie SSE (résolution IP + reconnexion exponentielle 1s -> 30s) et les commandes
class OpenQiaraNotifier extends Notifier<OpenQiaraState> {
  AppSettings? _settings;
  OpenQiaraClient? _client;
  CancelToken? _sseCancelToken;
  StreamSubscription<SseMessage>? _sseSub;
  Timer? _reconnectTimer;
  int _retryAttempt = 0;
  int _sessionGen = 0;
  bool _isBackgrounded = false;
  AlarmStatus? _lastAlarmBaseline;
  Map<String, dynamic>? _homeKitConfig;
  NotificationService? _notifications;
  FcmService? _fcm;
  StreamSubscription<String>? _fcmPublicIpSub;

  @override
  OpenQiaraState build() {
    final notifications = ref.read(notificationServiceProvider);
    final fcm = ref.read(fcmServiceProvider);
    final storage = ref.read(settingsStorageProvider);
    _notifications = notifications;
    _fcm = fcm;

    _fcmPublicIpSub?.cancel();
    _fcmPublicIpSub = fcm.onPublicIpChanged.listen((ip) {
      unawaited(ref.read(settingsProvider.notifier).applyDynamicPublicIp(ip));
    });

    ref.onDispose(() {
      _teardown();
      _fcmPublicIpSub?.cancel();
      _fcmPublicIpSub = null;
    });

    final primarySnapshot = ref.watch(
      settingsProvider.select((async) {
        final s = async.valueOrNull;
        if (s == null) return null;
        return (
          adminPassword: s.adminPassword,
          localCameraIp: s.localCameraIp,
          internetAccessEnabled: s.internetAccessEnabled,
          internetAccessMode: s.internetAccessMode,
          fixedPublicIp: s.fixedPublicIp,
          domainName: s.domainName,
          dynamicPublicIp: s.usesDynamicPublicIp ? s.dynamicPublicIp : '',
          primaryExternalPort: s.primaryExternalPort,
        );
      }),
    );
    final settings = primarySnapshot == null
        ? null
        : AppSettings(
            adminPassword: primarySnapshot.adminPassword,
            localCameraIp: primarySnapshot.localCameraIp,
            internetAccessEnabled: primarySnapshot.internetAccessEnabled,
            internetAccessMode: primarySnapshot.internetAccessMode,
            fixedPublicIp: primarySnapshot.fixedPublicIp,
            domainName: primarySnapshot.domainName,
            dynamicPublicIp: primarySnapshot.dynamicPublicIp,
            cameraExternalPorts: {
              AppSettings.primaryCameraPortKey:
                  primarySnapshot.primaryExternalPort,
            },
          );

    _teardown();
    _lastAlarmBaseline = null;
    _client = null;

    if (settings == null || !settings.isConfigured) {
      _settings = null;
      if (settings != null && !settings.isConfigured) {
        Future.microtask(() => fcm.unsubscribeAll(storage: storage));
      }
      return const OpenQiaraState(
        connection: ConnectionStatus.unconfigured,
        lastMessage: 'Associez la caméra OpenQiara dans les réglages.',
      );
    }

    _settings = settings;
    _isBackgrounded = false;
    final gen = ++_sessionGen;

    Future.microtask(() async {
      await notifications.requestPermissions();
      await fcm.requestPermissions();
      if (gen != _sessionGen) return;
      await _startSession(gen);
    });

    return const OpenQiaraState(
      connection: ConnectionStatus.connecting,
      lastMessage: 'Résolution de l\'adresse du serveur OpenQiara...',
    );
  }

  Future<void> _startSession(int gen) async {
    final settings = _settings;
    if (gen != _sessionGen || settings == null || _isBackgrounded) {
      return;
    }

    final resolvedUrl = settings.effectivePrimaryBaseUrl.trim();
    if (resolvedUrl.isEmpty) {
      state = state.copyWith(
        connection: ConnectionStatus.unconfigured,
        lastMessage: 'URL de la caméra non configurée.',
      );
      return;
    }

    _client = OpenQiaraClient(
      baseUrl: resolvedUrl,
      adminPassword: settings.adminPassword,
    );
    state = state.copyWith(
      connection: ConnectionStatus.connecting,
      resolvedBaseUrl: resolvedUrl,
      lastMessage: 'Connexion à $resolvedUrl...',
    );

    // Première requête séquentielle : openqiarad vérifie un mot de passe non encore
    // mis en cache une seule fois (~1 s) ; les appels suivants en parallèle sont instantanés.
    await refreshStatus();
    if (gen != _sessionGen || _isBackgrounded) return;

    await Future.wait([
      refreshAlarm(silent: _lastAlarmBaseline == null),
      refreshSensors(),
      refreshAlarmConfig(),
      refreshUpdateConfig(),
      refreshPushConfig(),
      refreshWebConfig(),
      refreshHomeKitConfig(),
      refreshCameraConfig(),
    ]);
    if (gen != _sessionGen || _isBackgrounded) return;
    await _connectSse(gen);
  }

  Future<void> _connectSse(int gen) async {
    if (gen != _sessionGen || _client == null || _isBackgrounded) return;

    _closeSseConnection();
    final cancelToken = CancelToken();
    _sseCancelToken = cancelToken;

    try {
      final stream = await _client!.openEventsStream(cancelToken);
      if (gen != _sessionGen || _isBackgrounded || cancelToken.isCancelled) {
        return;
      }

      _retryAttempt = 0;
      state = state.copyWith(
        connection: ConnectionStatus.connected,
        lastMessage: 'Flux SSE actif (/api/v1/events).',
      );

      _sseSub = stream.listen(
        (msg) => _onSseMessage(gen, msg),
        onError: (err) {
          if (gen != _sessionGen ||
              cancelToken.isCancelled ||
              (err is DioException && err.type == DioExceptionType.cancel)) {
            return;
          }
          _scheduleReconnect(gen, 'Erreur SSE : $err');
        },
        onDone: () {
          if (gen != _sessionGen || cancelToken.isCancelled) return;
          _scheduleReconnect(gen, 'Connexion SSE fermée.');
        },
        cancelOnError: true,
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel || gen != _sessionGen) return;
      _scheduleReconnect(gen, OpenQiaraClient.formatDioError(e));
    } catch (e) {
      if (gen != _sessionGen) return;
      _scheduleReconnect(gen, e.toString());
    }
  }

  void _onSseMessage(int gen, SseMessage msg) {
    if (gen != _sessionGen) return;
    try {
      final decoded = jsonDecode(msg.data);
      switch (msg.event) {
        case 'status':
          if (decoded is Map<String, dynamic>) {
            state = state.copyWith(
              status: ServerStatus.fromJson(decoded),
              camera: _mergeCameraJson(state.camera, decoded),
            );
          }
          break;
        case 'camera':
        case 'shutter':
          if (decoded is Map<String, dynamic>) {
            state = state.copyWith(
              camera: _mergeCameraJson(state.camera, decoded),
            );
          }
          break;
        case 'alarm':
          if (decoded is Map<String, dynamic>) {
            _handleAlarmUpdate(AlarmStatus.fromJson(decoded));
          }
          break;
        case 'sensor':
          if (decoded is Map<String, dynamic>) {
            _upsertSensor(decoded);
          }
          break;
        case 'sensors':
          refreshSensors();
          break;
      }
    } catch (_) {
      // Ignore les messages malformés
    }
  }

  CameraSensorState _syncMainCameraState(
    CameraSensorState current,
    List<Sensor> sensors,
  ) {
    final mainCam = sensors.where((s) => s.isMainCamera).firstOrNull;
    if (mainCam == null) return current;
    final hasDetection = mainCam.human != null || mainCam.pet != null;
    return current.copyWith(
      motion: hasDetection ? mainCam.isCameraAlertState : current.motion,
      shutterOpen: mainCam.shutterOpen ?? current.shutterOpen,
    );
  }

  void _upsertSensor(Map<String, dynamic> patch) {
    final id = patch['id'];
    final nextList = [...state.sensors];
    final idx = nextList.indexWhere((s) => s.id == id);
    if (idx >= 0) {
      nextList[idx] = nextList[idx].mergeJson(patch);
    } else {
      nextList.add(Sensor.fromJson(patch));
    }
    state = state.copyWith(
      sensors: nextList,
      camera: _syncMainCameraState(state.camera, nextList),
    );
  }

  void _scheduleReconnect(int gen, String reason) {
    if (gen != _sessionGen || _isBackgrounded) return;
    _closeSseConnection();

    // Backoff exponentiel : 1s, 2s, 4s, 8s, 16s, plafonné à 30s
    final seconds = min(30, pow(2, _retryAttempt).toInt());
    _retryAttempt++;

    state = state.copyWith(
      connection: ConnectionStatus.reconnecting,
      lastMessage: '$reason — Nouvelle tentative dans ${seconds}s...',
    );

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: seconds), () {
      _startSession(gen);
    });
  }

  /// Appelé lorsque l'application passe en arrière-plan
  void pauseForBackground() {
    if (_settings == null || _isBackgrounded) return;
    _isBackgrounded = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _closeSseConnection('Mise en arrière-plan');

    state = state.copyWith(
      connection: ConnectionStatus.paused,
      lastMessage: 'Connexion en pause (arrière-plan).',
    );
  }

  /// Appelé au retour au premier plan : re-résout l'IP, resynchronise et rouvre le SSE
  void resumeFromBackground() {
    if (_settings == null || !_isBackgrounded) return;
    _isBackgrounded = false;
    _retryAttempt = 0;
    _reconnectTimer?.cancel();

    state = state.copyWith(
      connection: ConnectionStatus.connecting,
      lastMessage: 'Reconnexion au retour au premier plan...',
    );

    final gen = ++_sessionGen;
    _startSession(gen);
  }

  void forceReconnect() {
    if (_settings == null) return;
    _isBackgrounded = false;
    _retryAttempt = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final gen = ++_sessionGen;
    _closeSseConnection('Reconnexion manuelle');
    _startSession(gen);
  }

  void _handleAlarmUpdate(AlarmStatus nextAlarm, {bool silent = false}) {
    // Lorsque Firebase FCM est actif sur ce terminal pour cette centrale,
    // les notifications d'alarme sont délivrées par FCM (évite les doublons).
    final fcmHandlesAlerts =
        state.pushEnabled == true && (_fcm?.isReady ?? false);
    final payload = (silent || fcmHandlesAlerts)
        ? null
        : buildAlarmNotification(
            previous: _lastAlarmBaseline,
            next: nextAlarm,
            sensors: state.sensors,
          );
    _lastAlarmBaseline = nextAlarm;
    state = state.copyWith(alarm: nextAlarm);
    if (payload != null) {
      _notifications?.showAlarmNotification(payload);
    }
  }

  Future<void> refreshAlarm({bool silent = false}) async {
    if (_client == null) return;
    try {
      final alarm = await _client!.fetchAlarm();
      if (alarm != null) {
        _handleAlarmUpdate(alarm, silent: silent);
      }
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  Future<void> refreshSensors() async {
    if (_client == null) return;
    try {
      final list = await _client!.fetchSensors();
      state = state.copyWith(
        sensors: list,
        camera: _syncMainCameraState(state.camera, list),
      );
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  static bool _sameDetectList(List<String> a, List<String> b) =>
      a.length == b.length && a.toSet().containsAll(b);

  Future<void> updateSensor(
    dynamic sensorId, {
    String? label,
    bool? nightAllowed,
    bool? instant,
    List<String>? detect,
    Duration? receiveTimeout,
  }) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    try {
      await _client!.updateSensor(
        sensorId,
        label: label,
        nightAllowed: nightAllowed,
        instant: instant,
        detect: detect,
        receiveTimeout: receiveTimeout ?? const Duration(seconds: 30),
      );
    } on DioException catch (e) {
      if (e.type != DioExceptionType.receiveTimeout) rethrow;
      // En cas de dépassement du délai de réponse (ex. renommage d'une caméra
      // dont la centrale applique le nom avant de répondre), on vérifie l'état
      // réel sur GET /api/v1/sensors avant de signaler une erreur.
      try {
        final fresh = await _client!.fetchSensors();
        state = state.copyWith(
          sensors: fresh,
          camera: _syncMainCameraState(state.camera, fresh),
        );
        final updated = fresh.where((s) => s.id == sensorId).firstOrNull;
        final applied = updated != null &&
            (label == null || updated.label == label) &&
            (nightAllowed == null || updated.nightAllowed == nightAllowed) &&
            (instant == null || updated.instant == instant) &&
            (detect == null || _sameDetectList(updated.detect, detect));
        if (applied) return;
      } catch (_) {
        // Si la vérification échoue, on remonte le timeout initial.
      }
      rethrow;
    }
    final patch = <String, dynamic>{
      if (label != null) 'label': label,
      if (nightAllowed != null) 'night_allowed': nightAllowed,
      if (instant != null) 'instant': instant,
      if (detect != null) 'detect': detect,
    };
    if (patch.isNotEmpty) {
      final nextList = state.sensors
          .map((s) => s.id == sensorId ? s.mergeJson(patch) : s)
          .toList();
      state = state.copyWith(
        sensors: nextList,
        camera: _syncMainCameraState(state.camera, nextList),
      );
    }
  }

  Future<void> deleteSensor(dynamic sensorId) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    await _client!.deleteSensor(sensorId);
    final nextList = state.sensors.where((s) => s.id != sensorId).toList();
    state = state.copyWith(sensors: nextList);
  }

  Future<void> testSiren() async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    await _client!.testSiren();
  }

  Future<void> refreshStatus() async {
    if (_client == null) return;
    try {
      final status = await _client!.fetchStatus();
      state = state.copyWith(status: status);
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  Future<void> refreshUpdateConfig() async {
    final client = _client;
    if (client == null) return;
    final gen = _sessionGen;
    try {
      final auto = await client.fetchAutoUpdate();
      if (gen != _sessionGen) return;
      state = state.copyWith(autoUpdateEnabled: auto);
    } on DioException catch (e) {
      if (gen != _sessionGen) return;
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  /// Modifie le paramètre mises à jour automatiques de la caméra principale.
  /// Les caméras secondaires suivent automatiquement la version du hub côté openqiarad.
  Future<void> setAutoUpdate(bool enabled) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    final actual = await _client!.setAutoUpdate(enabled);
    state = state.copyWith(autoUpdateEnabled: actual);
  }

  Future<void> refreshPushConfig() async {
    final client = _client;
    if (client == null) return;
    final gen = _sessionGen;
    try {
      final cfg = await client.fetchPushConfig();
      if (gen != _sessionGen) return;
      state = state.copyWith(pushEnabled: cfg.enabled);
      await _syncFcmSubscription(cfg);
    } on DioException catch (e) {
      if (gen != _sessionGen) return;
      // 404 = firmware openqiarad standard sans endpoint /api/v1/config/push.
      if (e.response?.statusCode == 404) return;
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    } catch (_) {
      // Ne bloque pas la session SSE si le relais FCM est momentanément joignable
    }
  }

  Future<void> setPushEnabled(bool enabled) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    final cfg = await _client!.setPushEnabled(enabled);
    state = state.copyWith(pushEnabled: cfg.enabled);
    await _syncFcmSubscription(cfg);
  }

  Future<void> _syncFcmSubscription(PushServerConfig cfg) async {
    final fcm = _fcm;
    if (fcm == null) return;
    final storage = ref.read(settingsStorageProvider);
    try {
      if (cfg.enabled && cfg.pushSecret.isNotEmpty) {
        await fcm.syncSubscription(cfg.pushSecret, storage: storage);
      } else {
        await fcm.unsubscribeAll(storage: storage);
      }
    } catch (_) {
      // L'abonnement sera retenté à la prochaine connexion
    }
  }

  Future<void> refreshWebConfig() async {
    if (_client == null) return;
    try {
      final enabled = await _client!.fetchWebEnabled();
      state = state.copyWith(webUiEnabled: enabled);
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  Future<bool> setWebUiEnabled(bool enabled) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    final restartRequired = await _client!.setWebEnabled(enabled);
    state = state.copyWith(webUiEnabled: enabled);
    return restartRequired;
  }

  Future<void> refreshHomeKitConfig() async {
    if (_client == null) return;
    try {
      final cfg = await _client!.fetchHomeKitConfig();
      _homeKitConfig = cfg;
      state = state.copyWith(homeKitEnabled: cfg['enabled'] == true);
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  Future<void> setHomeKitEnabled(bool enabled) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    Map<String, dynamic>? cfg = _homeKitConfig;
    if (cfg == null) {
      try {
        cfg = await _client!.fetchHomeKitConfig();
      } catch (_) {
        cfg = null;
      }
    }
    await _client!.setHomeKitEnabled(enabled, currentConfig: cfg);
    _homeKitConfig = {
      if (cfg != null) ...cfg,
      'enabled': enabled,
    };
    state = state.copyWith(homeKitEnabled: enabled);
  }

  Future<void> refreshCameraConfig() async {
    if (_client == null) return;
    try {
      final cfg = await _client!.fetchCameraConfig();
      final bitrate = cfg['bitrate']?.toString().trim();
      var effectiveBitrate = (bitrate != null && bitrate.isNotEmpty)
          ? bitrate
          : state.cameraBitrate;
      // L'application force toujours le débit vidéo à 'normal' (1 Mbit/s).
      if (bitrate != null && bitrate.isNotEmpty && bitrate != 'normal') {
        try {
          final res = await _client!.setCameraBitrate('normal');
          effectiveBitrate = res.bitrate;
        } catch (_) {}
      }
      state = state.copyWith(
        cameraUpsideDown: cfg['upside_down'] == true,
        cameraBitrate: effectiveBitrate,
      );
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  Future<void> setCameraUpsideDown(bool upsideDown) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    final actual = await _client!.setCameraUpsideDown(upsideDown);
    state = state.copyWith(cameraUpsideDown: actual);
  }

  /// Change le mot de passe admin sur la caméra principale (hub) uniquement.
  /// Les caméras secondaires (satellites) n'exposent pas `PUT /api/v1/config/admin`
  /// et reçoivent automatiquement le nouveau `admin_password_hash` du hub à leur
  /// prochaine annonce (`POST /api/v1/satellites/announce`, chaque minute).
  Future<void> changeAdminPassword(String newPassword) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    await _client!.setAdminPassword(newPassword);

    final current = ref.read(settingsProvider).valueOrNull ??
        await ref.read(settingsStorageProvider).load();
    await ref.read(settingsProvider.notifier).updateSettings(
          current.copyWith(adminPassword: newPassword),
        );
  }

  Future<void> rebootCamera() async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    await _client!.rebootCamera();
  }

  Future<void> sendAlarmCommand(AlarmCommand command) async {
    if (_client == null || state.commandInProgress) return;
    state = state.copyWith(
      commandInProgress: true,
      lastMessage: 'Envoi de "${command.apiValue}"...',
    );
    try {
      await _client!.sendAlarmCommand(command);
      state = state.copyWith(
        commandInProgress: false,
        lastMessage: 'Commande acceptée — en attente de confirmation SSE.',
      );
    } on DioException catch (e) {
      state = state.copyWith(
        commandInProgress: false,
        lastMessage: OpenQiaraClient.formatDioError(e),
      );
    }
  }

  CameraSensorState _mergeCameraJson(
    CameraSensorState current,
    Map<String, dynamic> data,
  ) {
    bool? motion = current.motion;
    if (data['camera_motion'] is bool) {
      motion = data['camera_motion'] as bool;
    } else if (data['motion'] is bool) {
      motion = data['motion'] as bool;
    } else if (data['person'] is bool) {
      motion = data['person'] as bool;
    }

    bool? shutterOpen = current.shutterOpen;
    if (data['shutter_open'] is bool) {
      shutterOpen = data['shutter_open'] as bool;
    } else if (data['shutter_closed'] is bool) {
      shutterOpen = !(data['shutter_closed'] as bool);
    } else if (data['open'] is bool) {
      shutterOpen = data['open'] as bool;
    }

    final shutterFollows = data['shutter_follows'] is String
        ? data['shutter_follows'] as String
        : current.shutterFollows;

    bool? rememberedNightAllowed = current.rememberedNightAllowed;
    if (shutterFollows == 'away') {
      rememberedNightAllowed = true;
    } else if (shutterFollows == 'all') {
      rememberedNightAllowed = false;
    }

    return CameraSensorState(
      motion: motion,
      shutterOpen: shutterOpen,
      shutterFollows: shutterFollows,
      rememberedNightAllowed: rememberedNightAllowed,
    );
  }

  SirenConfigState _mergeSirenConfigJson(
    SirenConfigState current,
    Map<String, dynamic> data,
  ) {
    final sirenSounds = data['siren_sounds'] is String
        ? data['siren_sounds'] as String
        : current.sirenSounds;

    bool? rememberedDelayBeeps = current.rememberedDelayBeeps;
    if (sirenSounds == 'all') {
      rememberedDelayBeeps = true;
    } else if (sirenSounds == 'alarm_only') {
      rememberedDelayBeeps = false;
    }

    return SirenConfigState(
      armingDelaySeconds:
          (data['arming_delay_seconds'] as num?)?.toInt() ??
              current.armingDelaySeconds,
      pendingDelaySeconds:
          (data['pending_delay_seconds'] as num?)?.toInt() ??
              current.pendingDelaySeconds,
      wailDurationSeconds:
          (data['wail_duration_seconds'] as num?)?.toInt() ??
              current.wailDurationSeconds,
      sirenSounds: sirenSounds,
      rememberedDelayBeeps: rememberedDelayBeeps,
    );
  }

  Future<void> refreshAlarmConfig() async {
    if (_client == null) return;
    try {
      final cfg = await _client!.fetchAlarmConfig();
      final mergedCfg = Map<String, dynamic>.from(cfg);
      // L'alarme est toujours forcée en mode shutter_follows = 'all'.
      if (cfg['shutter_follows'] != 'all') {
        try {
          await _client!.setShutterFollows('all');
          mergedCfg['shutter_follows'] = 'all';
        } catch (_) {}
      }
      state = state.copyWith(
        camera: _mergeCameraJson(state.camera, mergedCfg),
        sirenConfig: _mergeSirenConfigJson(state.sirenConfig, mergedCfg),
      );
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
    }
  }

  Future<void> updateSirenTimings({
    required int armingDelaySeconds,
    required int pendingDelaySeconds,
    required int wailDurationSeconds,
  }) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    await _client!.updateAlarmConfig({
      'arming_delay_seconds': armingDelaySeconds,
      'pending_delay_seconds': pendingDelaySeconds,
      'wail_duration_seconds': wailDurationSeconds,
    });
    state = state.copyWith(
      sirenConfig: state.sirenConfig.copyWith(
        armingDelaySeconds: armingDelaySeconds,
        pendingDelaySeconds: pendingDelaySeconds,
        wailDurationSeconds: wailDurationSeconds,
      ),
    );
  }

  Future<void> setSirenDelayBeeps(bool enabled) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    final mode = enabled ? 'all' : 'alarm_only';
    await _client!.updateAlarmConfig({'siren_sounds': mode});
    state = state.copyWith(
      sirenConfig: state.sirenConfig.copyWith(
        sirenSounds: mode,
        rememberedDelayBeeps: enabled,
      ),
    );
  }

  Future<void> setSirenDisabled(bool disabled) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    if (disabled) {
      final remembered = state.sirenConfig.sirenSounds == 'all' ||
              state.sirenConfig.sirenSounds == 'alarm_only'
          ? state.sirenConfig.delayBeeps
          : (state.sirenConfig.rememberedDelayBeeps ?? true);
      await _client!.updateAlarmConfig({'siren_sounds': 'none'});
      state = state.copyWith(
        sirenConfig: state.sirenConfig.copyWith(
          sirenSounds: 'none',
          rememberedDelayBeeps: remembered,
        ),
      );
    } else {
      final beeps = state.sirenConfig.delayBeeps;
      final mode = beeps ? 'all' : 'alarm_only';
      await _client!.updateAlarmConfig({'siren_sounds': mode});
      state = state.copyWith(
        sirenConfig: state.sirenConfig.copyWith(
          sirenSounds: mode,
          rememberedDelayBeeps: beeps,
        ),
      );
    }
  }

  /// Met à jour `night_allowed` du capteur caméra principale sans modifier
  /// `shutter_follows` (toujours conservé à `all`).
  Future<void> setCameraNightAllowed(bool allowed) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    final mainCam = state.mainCameraSensor;
    if (mainCam == null) {
      throw StateError('Caméra principale introuvable dans les capteurs.');
    }
    await updateSensor(mainCam.id, nightAllowed: allowed);
  }

  Future<String?> startCameraStream() async {
    if (_client == null) return null;
    try {
      final path = await _client!.startCameraStream();
      state = state.copyWith(
        camera: state.camera.copyWith(shutterOpen: true),
      );
      final base = state.resolvedBaseUrl;
      if (base == null) return null;
      final normalizedPath = path.startsWith('/') ? path : '/$path';
      return '$base$normalizedPath';
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
      return null;
    }
  }

  Future<bool> setShutter({required bool open, dynamic sensorId}) async {
    if (_client == null) return false;
    try {
      final actualOpen =
          await _client!.setShutter(open: open, sensorId: sensorId);
      if (sensorId == null) {
        state = state.copyWith(
          camera: state.camera.copyWith(shutterOpen: actualOpen),
          lastMessage: actualOpen
              ? 'Commande d\'ouverture du cache objectif envoyée.'
              : 'Commande de fermeture du cache objectif envoyée.',
        );
      } else {
        final nextSensors = state.sensors
            .map(
              (s) => s.id == sensorId
                  ? s.mergeJson({'shutter_open': actualOpen})
                  : s,
            )
            .toList();
        state = state.copyWith(
          sensors: nextSensors,
          lastMessage: actualOpen
              ? 'Commande d\'ouverture du cache objectif envoyée.'
              : 'Commande de fermeture du cache objectif envoyée.',
        );
      }
      return true;
    } on DioException catch (e) {
      state = state.copyWith(lastMessage: OpenQiaraClient.formatDioError(e));
      return false;
    }
  }

  Future<KpdCodesResponse> fetchKpdCodes({int? sensorId}) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    return _client!.fetchKpdCodes(sensorId: sensorId);
  }

  Future<void> saveKpdCodes(List<KpdCode> codes, {int? sensorId}) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    await _client!.saveKpdCodes(codes, sensorId: sensorId);
  }

  Future<String> startSensorPairing(String type) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    return _client!.startSensorPairing(type);
  }

  Future<Map<String, dynamic>> pollSensorPairing(String session) async {
    if (_client == null) {
      throw StateError('Serveur OpenQiara non configuré.');
    }
    return _client!.pollSensorPairing(session);
  }

  Future<void> cancelSensorPairing(String session) async {
    if (_client == null) return;
    await _client!.cancelSensorPairing(session);
  }

  void _closeSseConnection([String? reason]) {
    final token = _sseCancelToken;
    _sseCancelToken = null;
    if (token != null && !token.isCancelled) {
      token.cancel(reason);
    }

    final sub = _sseSub;
    _sseSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((_) {}));
    }
  }

  void _teardown() {
    _sessionGen++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _closeSseConnection('Arrêt session');
  }
}

final openQiaraProvider =
    NotifierProvider<OpenQiaraNotifier, OpenQiaraState>(OpenQiaraNotifier.new);