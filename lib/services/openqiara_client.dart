import 'dart:convert';
import 'package:dio/dio.dart';
import '../models/openqiara_models.dart';

class SseMessage {
  final String event;
  final String data;
  const SseMessage(this.event, this.data);
}

class PushServerConfig {
  final bool enabled;
  final String pushSecret;
  final int publicIpIntervalMinutes;

  const PushServerConfig({
    required this.enabled,
    required this.pushSecret,
    this.publicIpIntervalMinutes = 10,
  });

  factory PushServerConfig.fromJson(Map<String, dynamic> json) {
    return PushServerConfig(
      enabled: json['enabled'] == true,
      pushSecret: json['push_secret']?.toString().trim() ?? '',
      publicIpIntervalMinutes:
          (json['public_ip_interval_minutes'] as num?)?.toInt() ?? 10,
    );
  }
}

class OpenQiaraClient {
  final String baseUrl;
  final String adminPassword;
  final Dio _dio;

  OpenQiaraClient({
    required String baseUrl,
    required this.adminPassword,
  })  : baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _dio = Dio(
          BaseOptions(
            baseUrl: baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
            connectTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 10),
            headers: {
              'Accept': 'application/json',
              ...buildAuthHeaders(adminPassword),
            },
          ),
        );

  static Map<String, String> buildAuthHeaders(String password) {
    if (password.isEmpty) return {};
    final encoded = base64Encode(utf8.encode('admin:$password'));
    return {'Authorization': 'Basic $encoded'};
  }

  /// Normalise une adresse locale saisie par l'utilisateur (ex. `192.168.1.50` → `http://192.168.1.50`).
  static String normalizeLocalCameraUrl(String hostOrIp) {
    final trimmed = hostOrIp.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    return 'http://$trimmed';
  }

  /// GET /api/v1/status : vérifie la connectivité et lit l'état du serveur openqiarad.
  /// Lorsque un mot de passe est fourni, utilise un receiveTimeout de 35 s pour
  /// absorber l'éventuel ralentissement anti-bruteforce (1 s → 30 s) côté serveur.
  Future<ServerStatus> fetchStatus({Duration? receiveTimeout}) async {
    final effectiveTimeout = receiveTimeout ??
        (adminPassword.isNotEmpty
            ? const Duration(seconds: 35)
            : const Duration(seconds: 10));
    final res = await _dio.get(
      '/api/v1/status',
      options: Options(receiveTimeout: effectiveTimeout),
    );
    if (res.data is! Map) {
      throw const FormatException('Réponse /api/v1/status invalide.');
    }
    return ServerStatus.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  /// GET /api/v1/alarm : lit l'état courant de l'alarme
  Future<AlarmStatus?> fetchAlarm() async {
    final res = await _dio.get('/api/v1/alarm');
    if (res.data is! Map) return null;
    return AlarmStatus.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<List<Sensor>> fetchSensors() async {
    final res = await _dio.get('/api/v1/sensors');
    if (res.data is! List) return [];
    return (res.data as List)
        .map((e) => Sensor.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// PUT /api/v1/sensors/{id} : met à jour label, night_allowed, instant et/ou detect (CAM).
  /// Utilise un délai de réception étendu (30 s par défaut) car la synchronisation
  /// côté centrale/caméra satellite (radio, HomeKit, flash) peut dépasser 10 s.
  Future<void> updateSensor(
    dynamic sensorId, {
    String? label,
    bool? nightAllowed,
    bool? instant,
    List<String>? detect,
    Duration receiveTimeout = const Duration(seconds: 30),
  }) async {
    final body = <String, dynamic>{
      if (label != null) 'label': label,
      if (nightAllowed != null) 'night_allowed': nightAllowed,
      if (instant != null) 'instant': instant,
      if (detect != null) 'detect': detect,
    };
    if (body.isEmpty) return;
    await _dio.put(
      '/api/v1/sensors/$sensorId',
      data: body,
      options: Options(receiveTimeout: receiveTimeout),
    );
  }

  /// DELETE /api/v1/sensors/{id} : retire le capteur de la centrale
  Future<void> deleteSensor(dynamic sensorId) async {
    await _dio.delete('/api/v1/sensors/$sensorId');
  }

  Future<void> sendAlarmCommand(AlarmCommand command) async {
    await _dio.post(
      '/api/v1/commands/alarm',
      data: {'action': command.apiValue},
    );
  }

  /// POST /api/v1/commands/stream/start : ouvre le cache et relance HLS.
  /// Retourne le chemin relatif de la playlist HLS (variante 720p en priorité).
  Future<String> startCameraStream() async {
    final res = await _dio.post('/api/v1/commands/stream/start');
    if (res.data is Map) {
      final map = res.data as Map;
      final hls720 = map['720']?.toString().trim();
      if (hls720 != null && hls720.isNotEmpty) return hls720;
      final hls = map['hls']?.toString().trim();
      if (hls != null && hls.isNotEmpty) return hls;
    }
    return '/stream/720p/HLS_TEST.m3u8';
  }

  /// POST /api/v1/commands/shutter : ouvre ou ferme le cache objectif.
  /// Lorsque [sensorId] est précisé, l'ordre est relayé par radio à la caméra satellite.
  Future<bool> setShutter({required bool open, dynamic sensorId}) async {
    final res = await _dio.post(
      '/api/v1/commands/shutter',
      data: {
        'open': open,
        if (sensorId != null) 'sensor_id': sensorId,
      },
    );
    if (res.data is Map && (res.data as Map)['open'] is bool) {
      return (res.data as Map)['open'] as bool;
    }
    return open;
  }

  /// POST /api/v1/commands/siren/test : lance le son de test discret de la sirène (10 s)
  Future<void> testSiren() async {
    await _dio.post('/api/v1/commands/siren/test');
  }

  /// GET /api/v1/config/alarm : lit la configuration alarme (dont shutter_follows)
  Future<Map<String, dynamic>> fetchAlarmConfig() async {
    final res = await _dio.get('/api/v1/config/alarm');
    if (res.data is Map) {
      return Map<String, dynamic>.from(res.data as Map);
    }
    return {};
  }

  /// PUT /api/v1/config/alarm : modification partielle de la configuration d'alarme / sirène
  Future<void> updateAlarmConfig(Map<String, dynamic> body) async {
    if (body.isEmpty) return;
    await _dio.put('/api/v1/config/alarm', data: body);
  }

  /// PUT /api/v1/config/alarm : met à jour le paramètre shutter_follows ("away", "all", "none")
  Future<void> setShutterFollows(String mode) =>
      updateAlarmConfig({'shutter_follows': mode});

  /// GET /api/v1/config/update : lit l'état des mises à jour automatiques
  Future<bool> fetchAutoUpdate() async {
    final res = await _dio.get('/api/v1/config/update');
    if (res.data is Map) {
      return (res.data as Map)['auto'] == true;
    }
    return false;
  }

  /// PUT /api/v1/config/update : active ou désactive les mises à jour automatiques
  Future<bool> setAutoUpdate(bool auto) async {
    final res = await _dio.put(
      '/api/v1/config/update',
      data: {'auto': auto},
    );
    if (res.data is Map && (res.data as Map)['auto'] is bool) {
      return (res.data as Map)['auto'] as bool;
    }
    return auto;
  }

  /// GET /api/v1/config/push : lit la configuration push Firebase (dont push_secret)
  Future<PushServerConfig> fetchPushConfig() async {
    final res = await _dio.get('/api/v1/config/push');
    if (res.data is Map) {
      return PushServerConfig.fromJson(
        Map<String, dynamic>.from(res.data as Map),
      );
    }
    return const PushServerConfig(enabled: false, pushSecret: '');
  }

  /// PUT /api/v1/config/push : active ou désactive les notifications push Firebase
  Future<PushServerConfig> setPushEnabled(bool enabled) async {
    final res = await _dio.put(
      '/api/v1/config/push',
      data: {'enabled': enabled},
    );
    if (res.data is Map) {
      return PushServerConfig.fromJson(
        Map<String, dynamic>.from(res.data as Map),
      );
    }
    return PushServerConfig(enabled: enabled, pushSecret: '');
  }

  /// GET /api/v1/config/web : lit l'état de l'interface web embarquée
  Future<bool> fetchWebEnabled() async {
    final res = await _dio.get('/api/v1/config/web');
    if (res.data is Map) {
      return (res.data as Map)['enabled'] == true;
    }
    return false;
  }

  /// PUT /api/v1/config/web : active ou désactive l'interface web embarquée.
  /// Retourne `true` si le serveur indique `restart_required: true`.
  Future<bool> setWebEnabled(bool enabled) async {
    final res = await _dio.put(
      '/api/v1/config/web',
      data: {'enabled': enabled},
    );
    if (res.data is Map) {
      return (res.data as Map)['restart_required'] == true;
    }
    return false;
  }

  /// GET /api/v1/config/homekit : lit la configuration HomeKit (`pin` masqué)
  Future<Map<String, dynamic>> fetchHomeKitConfig() async {
    final res = await _dio.get('/api/v1/config/homekit');
    if (res.data is Map) {
      return Map<String, dynamic>.from(res.data as Map);
    }
    return {};
  }

  /// PUT /api/v1/config/homekit : active ou désactive HomeKit tout en préservant
  /// les champs existants (`pin` masqué, `name`, `camera`).
  Future<void> setHomeKitEnabled(
    bool enabled, {
    Map<String, dynamic>? currentConfig,
  }) async {
    final payload = <String, dynamic>{
      if (currentConfig != null) ...currentConfig,
      'enabled': enabled,
    };
    await _dio.put('/api/v1/config/homekit', data: payload);
  }

  /// GET /api/v1/config/camera : lit tous les réglages image (`upside_down`, `bitrate`, ...)
  Future<Map<String, dynamic>> fetchCameraConfig() async {
    final res = await _dio.get('/api/v1/config/camera');
    if (res.data is Map) {
      return Map<String, dynamic>.from(res.data as Map);
    }
    return {};
  }

  /// GET /api/v1/config/camera : lit l'orientation de la caméra (`upside_down`)
  Future<bool> fetchCameraUpsideDown() async {
    final cfg = await fetchCameraConfig();
    return cfg['upside_down'] == true;
  }

  /// PUT /api/v1/config/camera : retourne l'image de 180° sur tous les flux
  Future<bool> setCameraUpsideDown(bool upsideDown) async {
    final res = await _dio.put(
      '/api/v1/config/camera',
      data: {'upside_down': upsideDown},
    );
    if (res.data is Map && (res.data as Map)['upside_down'] is bool) {
      return (res.data as Map)['upside_down'] as bool;
    }
    return upsideDown;
  }

  /// PUT /api/v1/config/camera : règle le débit vidéo (`normal` = 1 Mbit/s, `high` = 4 Mbit/s).
  /// Retourne le débit appliqué et `rebootRequired` (pris en compte au prochain démarrage).
  Future<({String bitrate, bool rebootRequired})> setCameraBitrate(
    String bitrate,
  ) async {
    final res = await _dio.put(
      '/api/v1/config/camera',
      data: {'bitrate': bitrate},
    );
    if (res.data is Map) {
      final map = res.data as Map;
      final actual = map['bitrate']?.toString().trim();
      return (
        bitrate: (actual != null && actual.isNotEmpty) ? actual : bitrate,
        rebootRequired: map['reboot_required'] == true,
      );
    }
    return (bitrate: bitrate, rebootRequired: true);
  }

  /// GET /api/v1/config/admin : indique si un mot de passe admin est défini sur la caméra
  Future<bool?> fetchAdminPasswordSet() async {
    final res = await _dio.get('/api/v1/config/admin');
    if (res.data is Map && (res.data as Map)['password_set'] is bool) {
      return (res.data as Map)['password_set'] as bool;
    }
    return null;
  }

  /// PUT /api/v1/config/admin : modifie le mot de passe admin de la caméra (8 car. min.)
  Future<void> setAdminPassword(String password) async {
    await _dio.put(
      '/api/v1/config/admin',
      data: {'password': password},
    );
  }

  /// POST /api/v1/commands/reboot : redémarre la caméra
  Future<void> rebootCamera() async {
    await _dio.post('/api/v1/commands/reboot');
  }

  /// GET /api/v1/kpd/codes[?sensor_id=N]
  Future<KpdCodesResponse> fetchKpdCodes({int? sensorId}) async {
    final res = await _dio.get(
      '/api/v1/kpd/codes',
      queryParameters: sensorId != null ? {'sensor_id': sensorId} : null,
    );
    return KpdCodesResponse.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  /// PUT /api/v1/kpd/codes[?sensor_id=N] (remplace la liste complète)
  Future<void> saveKpdCodes(List<KpdCode> codes, {int? sensorId}) async {
    await _dio.put(
      '/api/v1/kpd/codes',
      queryParameters: sensorId != null ? {'sensor_id': sensorId} : null,
      data: {'codes': codes.map((c) => c.toJson()).toList()},
    );
  }

  /// POST /api/v1/sensors/pair : démarre une session d'appairage pour un type (DWS, PIR, SRN, KPD)
  Future<String> startSensorPairing(String type) async {
    final res = await _dio.post(
      '/api/v1/sensors/pair',
      data: {'type': type},
    );
    final data = Map<String, dynamic>.from(res.data as Map);
    return data['session']?.toString() ?? '';
  }

  /// GET /api/v1/sensors/pair/{session} : vérifie l'avancement de l'appairage
  Future<Map<String, dynamic>> pollSensorPairing(String session) async {
    final res = await _dio.get('/api/v1/sensors/pair/$session');
    return Map<String, dynamic>.from(res.data as Map);
  }

  /// DELETE /api/v1/sensors/pair/{session} : annule une session d'appairage
  Future<void> cancelSensorPairing(String session) async {
    await _dio.delete('/api/v1/sensors/pair/$session');
  }

  /// Ouvre le flux SSE GET /api/v1/events et émet des SseMessage décodés
  Future<Stream<SseMessage>> openEventsStream(CancelToken cancelToken) async {
    final response = await _dio.get<ResponseBody>(
      '/api/v1/events',
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        receiveTimeout: Duration.zero,
        headers: {
          'Accept': 'text/event-stream',
          'Cache-Control': 'no-cache',
        },
      ),
    );

    final byteStream = response.data!.stream
        .handleError(
          (_) {},
          test: (error) =>
              cancelToken.isCancelled ||
              (error is DioException && error.type == DioExceptionType.cancel),
        )
        .cast<List<int>>();

    return _parseSseLines(
      byteStream.transform(utf8.decoder).transform(const LineSplitter()),
      cancelToken: cancelToken,
    );
  }

  Stream<SseMessage> _parseSseLines(
    Stream<String> lines, {
    CancelToken? cancelToken,
  }) async* {
    String event = '';
    final dataBuffer = StringBuffer();

    try {
      await for (final line in lines) {
        if (line.startsWith(':')) {
          // Commentaire serveur (: connected ou ping 30s)
          continue;
        } else if (line.startsWith('event:')) {
          event = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          if (dataBuffer.isNotEmpty) dataBuffer.write('\n');
          dataBuffer.write(line.substring(5).trim());
        } else if (line.isEmpty) {
          if (dataBuffer.isNotEmpty) {
            yield SseMessage(event, dataBuffer.toString());
            event = '';
            dataBuffer.clear();
          }
        }
      }
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        return;
      }
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        return;
      }
      rethrow;
    }
  }

  static String formatDioError(DioException e) {
    final body = e.response?.data;
    if (body is Map && body['error'] != null) {
      return 'HTTP ${e.response?.statusCode ?? "?"} : ${body['error']}';
    }
    return 'HTTP ${e.response?.statusCode ?? "ERR"} : ${e.message ?? e.type.name}';
  }
}