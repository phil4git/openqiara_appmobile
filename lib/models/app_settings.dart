import '../services/ip_resolver_client.dart';
import 'openqiara_models.dart';

/// Mode d'adressage utilisé lorsque l'accès depuis Internet est activé.
enum InternetAccessMode {
  /// Accès extérieur par IP publique fixe : `http://<IP FIXE>:<port>`.
  fixedPublicIp('fixed_public_ip'),

  /// Accès extérieur par nom de domaine : `http://<NOM DE DOMAINE>:<port>`.
  domainName('domain_name'),

  /// Accès extérieur par IP publique dynamique mise à jour automatiquement au domicile.
  dynamicPublicIp('dynamic_public_ip');

  final String storageValue;
  const InternetAccessMode(this.storageValue);

  static InternetAccessMode fromStorage(String? value) {
    if (value == 'dynamic_id_ip_oq') {
      return InternetAccessMode.dynamicPublicIp;
    }
    return InternetAccessMode.values.firstWhere(
      (e) => e.storageValue == value,
      orElse: () => InternetAccessMode.fixedPublicIp,
    );
  }
}

/// Pièce de la maison regroupant des capteurs dans l'onglet Accueil.
/// Un capteur (identifié par [sensorKey], ou [primaryCameraSensorKey] pour la
/// caméra principale) ne peut être associé qu'à une seule pièce.
class RoomGroup {
  static const String primaryCameraSensorKey = '__primary_camera__';

  final String id;
  final String name;
  final List<String> sensorKeys;

  const RoomGroup({
    required this.id,
    required this.name,
    this.sensorKeys = const [],
  });

  factory RoomGroup.fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final name = json['name']?.toString().trim() ?? '';
    final rawKeys = json['sensor_keys'];
    final keys = <String>[];
    if (rawKeys is List) {
      for (final item in rawKeys) {
        final k = item?.toString().trim() ?? '';
        if (k.isNotEmpty && !keys.contains(k)) {
          keys.add(k);
        }
      }
    }
    return RoomGroup(
      id: id,
      name: name,
      sensorKeys: List<String>.unmodifiable(keys),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'sensor_keys': sensorKeys,
      };

  RoomGroup copyWith({
    String? id,
    String? name,
    List<String>? sensorKeys,
  }) {
    return RoomGroup(
      id: id ?? this.id,
      name: name ?? this.name,
      sensorKeys: sensorKeys != null
          ? List<String>.unmodifiable(sensorKeys)
          : this.sensorKeys,
    );
  }
}

class AppSettings {
  static const String primaryCameraPortKey = '__primary__';

  final String adminPassword;
  final bool backgroundMonitoring;
  final String localCameraIp;
  final bool internetAccessEnabled;
  final InternetAccessMode internetAccessMode;
  final String fixedPublicIp;
  final String domainName;
  final String dynamicPublicIp;
  final Map<String, int> cameraExternalPorts;
  final List<RoomGroup> rooms;

  const AppSettings({
    required this.adminPassword,
    this.backgroundMonitoring = true,
    this.localCameraIp = '',
    this.internetAccessEnabled = false,
    this.internetAccessMode = InternetAccessMode.fixedPublicIp,
    this.fixedPublicIp = '',
    this.domainName = '',
    this.dynamicPublicIp = '',
    this.cameraExternalPorts = const {},
    this.rooms = const [],
  });

  const AppSettings.empty()
      : adminPassword = '',
        backgroundMonitoring = true,
        localCameraIp = '',
        internetAccessEnabled = false,
        internetAccessMode = InternetAccessMode.fixedPublicIp,
        fixedPublicIp = '',
        domainName = '',
        dynamicPublicIp = '',
        cameraExternalPorts = const {},
        rooms = const [];

  /// Indique si le mécanisme de mise à jour automatique de l'IP publique est actif.
  bool get usesDynamicPublicIp =>
      internetAccessEnabled &&
      internetAccessMode == InternetAccessMode.dynamicPublicIp;

  /// IP locale nettoyée de la caméra principale (sans schéma ni port).
  String get knownLocalCameraIp =>
      IpResolverClient.extractCleanHost(localCameraIp);

  /// URL locale obligatoire de la caméra principale (`http://<IP LOCALE>`).
  String get primaryLocalBaseUrl {
    final ip = knownLocalCameraIp;
    if (ip.isEmpty) return '';
    return IpResolverClient.buildLocalCameraBaseUrl(ip);
  }

  /// Indique si la caméra principale est associée (IP locale configurée).
  bool get isConfigured => knownLocalCameraIp.isNotEmpty;

  /// Hôte public actif (IP fixe, nom de domaine ou IP dynamique) si l'accès
  /// depuis Internet est activé et la valeur valide ; chaîne vide sinon.
  String get activePublicHost {
    if (!internetAccessEnabled) return '';
    return switch (internetAccessMode) {
      InternetAccessMode.fixedPublicIp =>
        IpResolverClient.isValidIpAddress(fixedPublicIp)
            ? IpResolverClient.extractCleanHost(fixedPublicIp)
            : '',
      InternetAccessMode.domainName =>
        IpResolverClient.isValidDomainName(domainName)
            ? IpResolverClient.extractCleanHost(domainName)
            : '',
      InternetAccessMode.dynamicPublicIp =>
        IpResolverClient.isValidIpv4Address(dynamicPublicIp)
            ? IpResolverClient.extractCleanHost(dynamicPublicIp)
            : '',
    };
  }

  /// Indique si une URL publique exploitable est configurée.
  bool get hasValidPublicUrl => activePublicHost.isNotEmpty;

  /// Port externe attribué à la caméra principale (8353 par défaut).
  int get primaryExternalPort {
    final custom = cameraExternalPorts[primaryCameraPortKey];
    if (custom != null && custom >= 1 && custom <= 65535) {
      return custom;
    }
    return IpResolverClient.openQiaraPort;
  }

  /// Calcule les ports externes attribués à chaque caméra secondaire :
  /// par défaut incrémenté à partir du port principal (8354, 8355, ...),
  /// tout en respectant les ports personnalisés valides et sans doublon.
  Map<String, int> resolveSecondaryExternalPorts(
    List<Sensor> secondaryCameras,
  ) {
    final assigned = <String, int>{};
    final usedPorts = <int>{primaryExternalPort};

    for (final cam in secondaryCameras) {
      final key = cam.sensorKey;
      final custom = cameraExternalPorts[key];
      if (custom != null &&
          custom >= 1 &&
          custom <= 65535 &&
          !usedPorts.contains(custom)) {
        assigned[key] = custom;
        usedPorts.add(custom);
      }
    }

    var nextPort = primaryExternalPort + 1;
    if (nextPort > 65535) nextPort = IpResolverClient.openQiaraPort + 1;

    for (final cam in secondaryCameras) {
      final key = cam.sensorKey;
      if (assigned.containsKey(key)) continue;
      while (usedPorts.contains(nextPort) && nextPort < 65535) {
        nextPort++;
      }
      assigned[key] = nextPort;
      usedPorts.add(nextPort);
      nextPort++;
    }

    return assigned;
  }

  /// Port externe attribué à une caméra secondaire donnée.
  int externalPortForSecondary(
    Sensor camera,
    List<Sensor> secondaryCameras,
  ) {
    final map = resolveSecondaryExternalPorts(secondaryCameras);
    return map[camera.sensorKey] ?? (primaryExternalPort + 1);
  }

  /// URL publique de la caméra principale (`http://<hôte>:<port>`), ou null si
  /// l'accès depuis Internet est désactivé ou non défini.
  String? get primaryPublicBaseUrl {
    final host = activePublicHost;
    if (host.isEmpty) return null;
    return IpResolverClient.buildExternalCameraBaseUrl(
      host,
      port: primaryExternalPort,
    );
  }

  /// URL effective de la caméra principale utilisée par l'application :
  /// URL publique si définie, sinon URL locale.
  String get effectivePrimaryBaseUrl {
    final pub = primaryPublicBaseUrl;
    if (pub != null && pub.isNotEmpty) return pub;
    return primaryLocalBaseUrl;
  }

  /// URL publique d'une caméra secondaire (`http://<hôte>:<port>`), ou null si
  /// l'accès depuis Internet est désactivé ou non défini.
  String? secondaryPublicBaseUrl(
    Sensor camera,
    List<Sensor> secondaryCameras,
  ) {
    final host = activePublicHost;
    if (host.isEmpty) return null;
    final port = externalPortForSecondary(camera, secondaryCameras);
    return IpResolverClient.buildExternalCameraBaseUrl(host, port: port);
  }

  /// URL effective d'une caméra secondaire utilisée par l'application :
  /// URL publique si définie, sinon URL locale.
  String? effectiveSecondaryBaseUrl(
    Sensor camera,
    List<Sensor> secondaryCameras,
  ) {
    final pub = secondaryPublicBaseUrl(camera, secondaryCameras);
    if (pub != null && pub.isNotEmpty) return pub;
    return camera.localBaseUrl;
  }

  /// Clé de comparaison stable pour détecter tout changement d'URL ou de port.
  String get externalPortsSignature {
    if (cameraExternalPorts.isEmpty) return '';
    final entries = cameraExternalPorts.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return entries.map((e) => '${e.key}:${e.value}').join(',');
  }

  AppSettings copyWith({
    String? adminPassword,
    bool? backgroundMonitoring,
    String? localCameraIp,
    bool? internetAccessEnabled,
    InternetAccessMode? internetAccessMode,
    String? fixedPublicIp,
    String? domainName,
    String? dynamicPublicIp,
    Map<String, int>? cameraExternalPorts,
    List<RoomGroup>? rooms,
  }) {
    return AppSettings(
      adminPassword: adminPassword ?? this.adminPassword,
      backgroundMonitoring: backgroundMonitoring ?? this.backgroundMonitoring,
      localCameraIp: localCameraIp ?? this.localCameraIp,
      internetAccessEnabled:
          internetAccessEnabled ?? this.internetAccessEnabled,
      internetAccessMode: internetAccessMode ?? this.internetAccessMode,
      fixedPublicIp: fixedPublicIp ?? this.fixedPublicIp,
      domainName: domainName ?? this.domainName,
      dynamicPublicIp: dynamicPublicIp ?? this.dynamicPublicIp,
      cameraExternalPorts: cameraExternalPorts != null
          ? Map<String, int>.unmodifiable(cameraExternalPorts)
          : this.cameraExternalPorts,
      rooms: rooms != null ? List<RoomGroup>.unmodifiable(rooms) : this.rooms,
    );
  }
}
