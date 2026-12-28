enum AlarmStateValue {
  disarmed('disarmed', 'Désarmée'),
  armedAway('armed_away', 'Armée · total'),
  armedNight('armed_night', 'Armée · nuit'),
  arming('arming', 'Armement...'),
  pending('pending', 'Délai d\'entrée'),
  triggered('triggered', 'Déclenchée'),
  unknown('unknown', 'Inconnu');

  final String apiValue;
  final String label;
  const AlarmStateValue(this.apiValue, this.label);

  static AlarmStateValue fromApi(String? value) {
    return AlarmStateValue.values.firstWhere(
      (e) => e.apiValue == value,
      orElse: () => AlarmStateValue.unknown,
    );
  }
}

enum AlarmCommand {
  armAway('arm_away'),
  armNight('arm_night'),
  disarm('disarm');

  final String apiValue;
  const AlarmCommand(this.apiValue);
}

class ServerStatus {
  final int uptime;
  final bool mqttConnected;
  final int sensorCount;
  final String version;
  final String? role;

  const ServerStatus({
    required this.uptime,
    required this.mqttConnected,
    required this.sensorCount,
    required this.version,
    this.role,
  });

  bool get isSatellite => role == 'satellite';

  factory ServerStatus.fromJson(Map<String, dynamic> json) {
    return ServerStatus(
      uptime: (json['uptime'] as num?)?.toInt() ?? 0,
      mqttConnected: json['mqtt_connected'] == true,
      sensorCount: (json['sensor_count'] as num?)?.toInt() ?? 0,
      version: json['version']?.toString() ?? '?',
      role: json['role']?.toString(),
    );
  }
}

class AlarmStatus {
  final AlarmStateValue state;
  final int? armedAt;
  final String? triggeredBy;
  final AlarmStateValue? previousState;
  final int? timerRemaining;

  const AlarmStatus({
    required this.state,
    this.armedAt,
    this.triggeredBy,
    this.previousState,
    this.timerRemaining,
  });

  factory AlarmStatus.fromJson(Map<String, dynamic> json) {
    return AlarmStatus(
      state: AlarmStateValue.fromApi(json['state']?.toString()),
      armedAt: (json['armed_at'] as num?)?.toInt(),
      triggeredBy: json['triggered_by']?.toString(),
      previousState: json['previous_state'] != null
          ? AlarmStateValue.fromApi(json['previous_state']?.toString())
          : null,
      timerRemaining: (json['timer_remaining'] as num?)?.toInt(),
    );
  }
}

/// Dernier relevé du capteur d'air d'une caméra OpenQiara (`air`, toutes les 5 min).
class CameraAirQuality {
  final String quality;
  final int eco2;
  final int tvoc;

  const CameraAirQuality({
    required this.quality,
    required this.eco2,
    required this.tvoc,
  });

  static CameraAirQuality? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final quality = map['quality']?.toString().trim() ?? '';
    final eco2 = (map['eco2'] as num?)?.toInt();
    final tvoc = (map['tvoc'] as num?)?.toInt();
    if (quality.isEmpty || eco2 == null || tvoc == null) return null;
    return CameraAirQuality(quality: quality, eco2: eco2, tvoc: tvoc);
  }

  String get qualityLabel {
    switch (quality.toLowerCase()) {
      case 'excellent':
        return 'Excellente';
      case 'good':
        return 'Bonne';
      case 'moderate':
        return 'Modérée';
      case 'poor':
        return 'Médiocre';
      case 'unhealthy':
        return 'Mauvaise';
      default:
        return quality;
    }
  }
}

/// État de santé matériel d'une caméra OpenQiara (`health`, lu toutes les 5 min).
class CameraHealth {
  final int? cpuTemp;
  final int? memoryMb;
  final int? dataUsed;
  final int? mediaUsed;
  final String? bootedAt;

  const CameraHealth({
    this.cpuTemp,
    this.memoryMb,
    this.dataUsed,
    this.mediaUsed,
    this.bootedAt,
  });

  static CameraHealth? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final cpuTemp = (map['cpu_temp'] as num?)?.toInt();
    final memoryMb = (map['memory_mb'] as num?)?.toInt();
    final dataUsed = (map['data_used'] as num?)?.toInt();
    final mediaUsed = (map['media_used'] as num?)?.toInt();
    final bootedAt = map['booted_at']?.toString().trim();
    if (cpuTemp == null &&
        memoryMb == null &&
        dataUsed == null &&
        mediaUsed == null &&
        (bootedAt == null || bootedAt.isEmpty)) {
      return null;
    }
    return CameraHealth(
      cpuTemp: cpuTemp,
      memoryMb: memoryMb,
      dataUsed: dataUsed,
      mediaUsed: mediaUsed,
      bootedAt: (bootedAt != null && bootedAt.isNotEmpty) ? bootedAt : null,
    );
  }

  String get summaryLabel {
    final parts = <String>[
      if (cpuTemp != null) 'CPU $cpuTemp °C',
      if (memoryMb != null) 'RAM $memoryMb Mo',
      if (dataUsed != null) '/data $dataUsed %',
      if (mediaUsed != null) '/media $mediaUsed %',
    ];
    return parts.join(' · ');
  }
}

class Sensor {
  final dynamic id;
  final String type;
  final String label;
  final bool nightAllowed;
  final bool instant;
  final bool isMain;
  final List<String> detect;
  final int? battery;
  final bool? batteryLow;
  final bool? reachable;
  final bool? open;
  final bool? motion;
  final String? kpdState;
  final String? sirenState;
  final bool? shutterOpen;
  final bool? human;
  final bool? pet;
  final CameraAirQuality? air;
  final CameraHealth? health;
  final String? host;
  final String? version;
  final int? temperature;
  final int? lastSeen;
  final Map<String, dynamic> raw;

  const Sensor({
    required this.id,
    required this.type,
    required this.label,
    required this.nightAllowed,
    required this.instant,
    this.isMain = false,
    this.detect = const [],
    this.battery,
    this.batteryLow,
    this.reachable,
    this.open,
    this.motion,
    this.kpdState,
    this.sirenState,
    this.shutterOpen,
    this.human,
    this.pet,
    this.air,
    this.health,
    this.host,
    this.version,
    this.temperature,
    this.lastSeen,
    required this.raw,
  });

  factory Sensor.fromJson(Map<String, dynamic> json) {
    final type = json['type']?.toString() ?? '';
    final isMain = json['main'] == true;
    final defaultLabel = type.toUpperCase() == 'CAM'
        ? (isMain ? 'Caméra principale' : 'Caméra ${json['id'] ?? '?'}')
        : 'Capteur ${json['id'] ?? '?'}';
    final rawDetect = json['detect'];
    final detect = <String>[];
    if (rawDetect is List) {
      for (final item in rawDetect) {
        final v = item?.toString().trim().toLowerCase() ?? '';
        if ((v == 'human' || v == 'pet') && !detect.contains(v)) {
          detect.add(v);
        }
      }
    }
    return Sensor(
      id: json['id'],
      type: type,
      label: (json['label']?.toString().isNotEmpty == true)
          ? json['label'].toString()
          : defaultLabel,
      nightAllowed: json['night_allowed'] == true,
      instant: json['instant'] == true,
      isMain: isMain,
      detect: List<String>.unmodifiable(detect),
      battery: (json['battery'] as num?)?.toInt(),
      batteryLow:
          json['battery_low'] is bool ? json['battery_low'] as bool : null,
      reachable: json['reachable'] is bool ? json['reachable'] as bool : null,
      open: json['open'] is bool ? json['open'] as bool : null,
      motion: json['motion'] is bool ? json['motion'] as bool : null,
      kpdState: json['kpd_state']?.toString(),
      sirenState: json['siren_state']?.toString(),
      shutterOpen:
          json['shutter_open'] is bool ? json['shutter_open'] as bool : null,
      human: json['human'] is bool ? json['human'] as bool : null,
      pet: json['pet'] is bool ? json['pet'] as bool : null,
      air: CameraAirQuality.fromJson(json['air']),
      health: CameraHealth.fromJson(json['health']),
      host: json['host']?.toString().trim().isNotEmpty == true
          ? json['host'].toString().trim()
          : null,
      version: json['version']?.toString().trim().isNotEmpty == true
          ? json['version'].toString().trim()
          : null,
      temperature: (json['temperature'] as num?)?.toInt(),
      lastSeen: (json['last_seen'] as num?)?.toInt(),
      raw: Map<String, dynamic>.from(json),
    );
  }

  /// Indique s'il s'agit d'une caméra (`type == "CAM"`, principale ou secondaire).
  bool get isCamera => type.toUpperCase() == 'CAM';

  /// Indique s'il s'agit de la caméra principale (`type == "CAM"` et `main == true`).
  bool get isMainCamera => isCamera && isMain;

  /// Indique s'il s'agit d'une caméra secondaire satellite (`type == "CAM"` et `!main`).
  bool get isSecondaryCamera => isCamera && !isMain;

  /// Indique si la détection de personne déclenche l'alarme autonome.
  bool get detectHuman => detect.contains('human');

  /// Indique si la détection d'animal déclenche l'alarme autonome.
  bool get detectPet => detect.contains('pet');

  /// Clé stable pour indexer un capteur dans les maps d'état local.
  String get sensorKey => id.toString();

  /// Indique si la caméra secondaire s'est déjà annoncée avec son IP/hôte local.
  bool get hasHost => host != null && host!.trim().isNotEmpty;

  /// URL HTTP locale directe de la caméra secondaire (`http://<host>`).
  String? get localBaseUrl {
    final h = host?.trim();
    if (h == null || h.isEmpty) return null;
    if (h.startsWith('http://') || h.startsWith('https://')) {
      return h.replaceAll(RegExp(r'/+$'), '');
    }
    return 'http://$h';
  }

  /// État de détection lisible pour un capteur caméra secondaire (`human` / `pet`).
  String get cameraDetectionLabel {
    if (human == true && pet == true) return 'Personne & animal';
    if (human == true) return 'Personne détectée';
    if (pet == true) return 'Animal détecté';
    if (human == false || pet == false) return 'Au repos';
    return 'Inconnu';
  }

  /// État du cache objectif lisible pour un capteur caméra secondaire (`shutter_open`).
  String get cameraShutterLabel {
    if (shutterOpen == true) return 'Cache ouvert';
    if (shutterOpen == false) return 'Cache fermé';
    return 'Cache inconnu';
  }

  bool get isCameraAlertState => human == true || pet == true;

  /// Indique si le capteur a déjà rapporté un niveau de batterie exploitable.
  /// D'après l'API OpenQiara, `battery` vaut 0 tant que le capteur ne l'a pas envoyé.
  bool get hasKnownBattery =>
      battery != null && (battery! > 0 || batteryLow == true);

  bool get isBatteryLow =>
      batteryLow == true || (battery != null && battery! > 0 && battery! <= 20);

  String get batteryLabel {
    if (hasKnownBattery) return '$battery%';
    if (batteryLow == true) return 'Faible';
    return '—';
  }

  /// Type de capteur lisible en français (affiché sous le nom dans Mes capteurs).
  String get typeLabel {
    switch (type.toUpperCase()) {
      case 'DWS':
        return 'Détecteur d\'ouverture';
      case 'PIR':
        return 'Détecteur de mouvement';
      case 'SRN':
        return 'Sirène';
      case 'KPD':
        return 'Clavier';
      case 'CAM':
        return isMain ? 'Caméra principale' : 'Caméra secondaire';
      default:
        return type.isNotEmpty ? type : 'Capteur';
    }
  }

  /// Libellé lisible de l'état courant du capteur selon son type (DWS, PIR, SRN, KPD).
  String get stateLabel {
    switch (type.toUpperCase()) {
      case 'DWS':
        if (open == true) return 'Ouvert';
        if (open == false) return 'Fermé';
        return 'Inconnu';
      case 'PIR':
        if (motion == true) return 'Mouvement détecté';
        if (motion == false) return 'Au repos';
        return 'Inconnu';
      case 'SRN':
        return _formatSirenState(sirenState);
      case 'KPD':
        if (kpdState != null && kpdState!.isNotEmpty) {
          return AlarmStateValue.fromApi(kpdState).label;
        }
        return 'Inconnu';
      case 'CAM':
        return cameraDetectionLabel;
      default:
        if (open != null) return open! ? 'Ouvert' : 'Fermé';
        if (motion != null) {
          return motion! ? 'Mouvement détecté' : 'Au repos';
        }
        if (sirenState != null && sirenState!.isNotEmpty) {
          return _formatSirenState(sirenState);
        }
        if (kpdState != null && kpdState!.isNotEmpty) {
          return AlarmStateValue.fromApi(kpdState).label;
        }
        if (reachable != null) {
          return reachable! ? 'En ligne' : 'Hors ligne';
        }
        return 'Inconnu';
    }
  }

  bool get isAlertState =>
      open == true ||
      motion == true ||
      human == true ||
      pet == true ||
      sirenState == 'alert' ||
      sirenState == 'entry_delay';

  static String _formatSirenState(String? value) {
    switch (value) {
      case 'off':
        return 'Au repos';
      case 'test':
        return 'Test';
      case 'exit_delay':
        return 'Délai de sortie';
      case 'armed':
        return 'Armée';
      case 'entry_delay':
        return 'Délai d\'entrée';
      case 'alert':
        return 'Alarme';
      case 'alert_over':
        return 'Fin d\'alerte';
      case null:
      case '':
        return 'Inconnu';
      default:
        return value;
    }
  }

  /// Fusionne un événement SSE partiel avec le capteur existant
  Sensor mergeJson(Map<String, dynamic> patch) {
    return Sensor.fromJson({...raw, ...patch});
  }
}

class CameraSensorState {
  final bool? motion;
  final bool? shutterOpen;
  final String? shutterFollows;
  final bool? rememberedNightAllowed;

  const CameraSensorState({
    this.motion,
    this.shutterOpen,
    this.shutterFollows,
    this.rememberedNightAllowed,
  });

  bool get isManualShutter => shutterFollows == 'none';

  /// "Autoriser en mode nuit" :
  /// - "away" -> coché
  /// - "all" -> décoché
  /// - "none" -> conserve la valeur précédente (ou coché par défaut)
  bool get nightAllowed {
    if (shutterFollows == 'away') return true;
    if (shutterFollows == 'all') return false;
    if (shutterFollows == 'none') return rememberedNightAllowed ?? true;
    return false;
  }

  String get motionLabel {
    if (motion == true) return 'Mouvement détecté';
    if (motion == false) return 'Au repos';
    return 'Inconnu';
  }

  String get shutterLabel {
    if (shutterOpen == true) return 'Cache ouvert';
    if (shutterOpen == false) return 'Cache fermé';
    return 'Cache inconnu';
  }

  /// Règle de fermeture du cache objectif sur l'action Stop :
  /// fermé si l'alarme est `disarmed`, ou si elle est `armed_night` avec `shutter_follows == "away"`.
  bool shouldCloseShutterOnStop(AlarmStateValue? alarmState) {
    if (alarmState == AlarmStateValue.disarmed) return true;
    if (alarmState == AlarmStateValue.armedNight && shutterFollows == 'away') {
      return true;
    }
    return false;
  }

  CameraSensorState copyWith({
    bool? motion,
    bool? shutterOpen,
    String? shutterFollows,
    bool? rememberedNightAllowed,
  }) {
    return CameraSensorState(
      motion: motion ?? this.motion,
      shutterOpen: shutterOpen ?? this.shutterOpen,
      shutterFollows: shutterFollows ?? this.shutterFollows,
      rememberedNightAllowed:
          rememberedNightAllowed ?? this.rememberedNightAllowed,
    );
  }
}

class SirenConfigState {
  final int? armingDelaySeconds;
  final int? pendingDelaySeconds;
  final int? wailDurationSeconds;
  final String? sirenSounds;
  final bool? rememberedDelayBeeps;

  const SirenConfigState({
    this.armingDelaySeconds,
    this.pendingDelaySeconds,
    this.wailDurationSeconds,
    this.sirenSounds,
    this.rememberedDelayBeeps,
  });

  bool get sirenDisabled => sirenSounds == 'none';

  bool get delayBeeps {
    if (sirenSounds == 'all') return true;
    if (sirenSounds == 'alarm_only') return false;
    if (sirenSounds == 'none') return rememberedDelayBeeps ?? true;
    return true;
  }

  /// Les cases "Bip délais", "Désactiver la sirène" et le bouton "Tester la sirène"
  /// sont grisés lorsque l'alarme est armée (total) ou armée nuit.
  static bool isLockedForAlarmState(AlarmStateValue? state) =>
      state == AlarmStateValue.armedAway ||
      state == AlarmStateValue.armedNight;

  SirenConfigState copyWith({
    int? armingDelaySeconds,
    int? pendingDelaySeconds,
    int? wailDurationSeconds,
    String? sirenSounds,
    bool? rememberedDelayBeeps,
  }) {
    return SirenConfigState(
      armingDelaySeconds: armingDelaySeconds ?? this.armingDelaySeconds,
      pendingDelaySeconds: pendingDelaySeconds ?? this.pendingDelaySeconds,
      wailDurationSeconds: wailDurationSeconds ?? this.wailDurationSeconds,
      sirenSounds: sirenSounds ?? this.sirenSounds,
      rememberedDelayBeeps: rememberedDelayBeeps ?? this.rememberedDelayBeeps,
    );
  }
}

class KpdCode {
  final String password;
  final String? label;

  const KpdCode({
    required this.password,
    this.label,
  });

  factory KpdCode.fromJson(Map<String, dynamic> json) {
    return KpdCode(
      password: json['password']?.toString() ?? '',
      label: json['label']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    final trimmedLabel = label?.trim();
    return {
      'password': password,
      if (trimmedLabel != null && trimmedLabel.isNotEmpty) 'label': trimmedLabel,
    };
  }
}

class KpdCodesResponse {
  final int? sensorId;
  final List<KpdCode> codes;

  const KpdCodesResponse({
    required this.sensorId,
    required this.codes,
  });

  factory KpdCodesResponse.fromJson(Map<String, dynamic> json) {
    final rawList = (json['codes'] as List?) ?? const [];
    return KpdCodesResponse(
      sensorId: (json['sensor_id'] as num?)?.toInt(),
      codes: rawList
          .map((e) => KpdCode.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
    );
  }
}