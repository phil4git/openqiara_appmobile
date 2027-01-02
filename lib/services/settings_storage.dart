import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/app_settings.dart';
import '../services/ip_resolver_client.dart';

class SettingsStorage {
  static const _keyPassword = 'openqiara_admin_password';
  static const _keyLocalCameraIp = 'openqiara_local_camera_ip';
  static const _keyInternetAccessEnabled = 'openqiara_internet_access_enabled';
  static const _keyInternetAccessMode = 'openqiara_internet_access_mode';
  static const _keyFixedPublicIp = 'openqiara_fixed_public_ip';
  static const _keyDomainName = 'openqiara_domain_name';
  static const _keyDynamicPublicIp = 'openqiara_dynamic_public_ip';
  static const _keyCameraExternalPorts = 'openqiara_camera_external_ports';
  static const _keyRooms = 'openqiara_rooms';
  static const _keyFcmTopic = 'openqiara_fcm_topic';

  // Clés historiques conservées en lecture seule pour migration transparente
  static const _legacyKeyConnectionMode = 'openqiara_connection_mode';
  static const _legacyKeyDirectBaseUrl = 'openqiara_direct_base_url';

  final FlutterSecureStorage _storage;

  SettingsStorage()
      : _storage = const FlutterSecureStorage(
          aOptions: AndroidOptions(encryptedSharedPreferences: true),
          iOptions:
              IOSOptions(accessibility: KeychainAccessibility.first_unlock),
        );

  static Map<String, int> _decodePorts(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <String, int>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString().trim();
        final port = entry.value is num
            ? (entry.value as num).toInt()
            : int.tryParse(entry.value.toString());
        if (key.isNotEmpty && port != null && port >= 1 && port <= 65535) {
          result[key] = port;
        }
      }
      return Map<String, int>.unmodifiable(result);
    } catch (_) {
      return const {};
    }
  }

  static List<RoomGroup> _decodeRooms(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final rooms = <RoomGroup>[];
      final seenRoomIds = <String>{};
      final claimedSensors = <String>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        final room = RoomGroup.fromJson(Map<String, dynamic>.from(item));
        if (room.id.isEmpty ||
            room.name.isEmpty ||
            !seenRoomIds.add(room.id)) {
          continue;
        }
        final uniqueKeys = <String>[];
        for (final key in room.sensorKeys) {
          if (claimedSensors.add(key)) {
            uniqueKeys.add(key);
          }
        }
        rooms.add(room.copyWith(sensorKeys: uniqueKeys));
      }
      return List<RoomGroup>.unmodifiable(rooms);
    } catch (_) {
      return const [];
    }
  }

  Future<AppSettings> load() async {
    final values = await Future.wait([
      _storage.read(key: _keyPassword),
      _storage.read(key: _keyLocalCameraIp),
      _storage.read(key: _keyInternetAccessEnabled),
      _storage.read(key: _keyInternetAccessMode),
      _storage.read(key: _keyFixedPublicIp),
      _storage.read(key: _keyDomainName),
      _storage.read(key: _keyDynamicPublicIp),
      _storage.read(key: _keyCameraExternalPorts),
      _storage.read(key: _legacyKeyConnectionMode),
      _storage.read(key: _legacyKeyDirectBaseUrl),
      _storage.read(key: _keyRooms),
    ]);

    final password = values[0] ?? '';
    var localCameraIp = IpResolverClient.extractCleanHost(values[1] ?? '');
    final rawInternetEnabled = values[2];
    final rawInternetMode = values[3];
    var fixedPublicIp = IpResolverClient.extractCleanHost(values[4] ?? '');
    var domainName = IpResolverClient.extractCleanHost(values[5] ?? '');
    var dynamicPublicIp = IpResolverClient.extractCleanHost(values[6] ?? '');
    final cameraExternalPorts = _decodePorts(values[7]);
    final legacyMode = values[8];
    final legacyDirectUrl = (values[9] ?? '').trim();
    final rooms = _decodeRooms(values[10]);

    bool internetAccessEnabled;
    InternetAccessMode internetAccessMode;

    if (rawInternetEnabled != null) {
      internetAccessEnabled = rawInternetEnabled == 'true';
      internetAccessMode = InternetAccessMode.fromStorage(rawInternetMode);
    } else if (legacyDirectUrl.isNotEmpty) {
      // Migration douce depuis l'ancien format (avant la séparation local/Internet)
      final legacyHost = IpResolverClient.extractCleanHost(legacyDirectUrl);
      if (legacyMode == 'local_only') {
        if (localCameraIp.isEmpty) localCameraIp = legacyHost;
        internetAccessEnabled = false;
        internetAccessMode = InternetAccessMode.fixedPublicIp;
      } else if (legacyMode == 'fixed_public_ip') {
        internetAccessEnabled = true;
        internetAccessMode = InternetAccessMode.fixedPublicIp;
        if (fixedPublicIp.isEmpty) fixedPublicIp = legacyHost;
      } else if (legacyMode == 'domain_name') {
        internetAccessEnabled = true;
        internetAccessMode = InternetAccessMode.domainName;
        if (domainName.isEmpty) domainName = legacyHost;
      } else if (legacyMode == 'dynamic_id_ip_oq') {
        internetAccessEnabled = true;
        internetAccessMode = InternetAccessMode.dynamicPublicIp;
        if (dynamicPublicIp.isEmpty) dynamicPublicIp = legacyHost;
      } else {
        internetAccessEnabled = false;
        internetAccessMode = InternetAccessMode.fixedPublicIp;
      }
    } else {
      internetAccessEnabled = false;
      internetAccessMode = InternetAccessMode.fixedPublicIp;
    }

    return AppSettings(
      adminPassword: password,
      localCameraIp: localCameraIp,
      internetAccessEnabled: internetAccessEnabled,
      internetAccessMode: internetAccessMode,
      fixedPublicIp: fixedPublicIp,
      domainName: domainName,
      dynamicPublicIp: dynamicPublicIp,
      cameraExternalPorts: cameraExternalPorts,
      rooms: rooms,
    );
  }

  Future<void> save(AppSettings settings) async {
    await Future.wait([
      _storage.write(key: _keyPassword, value: settings.adminPassword),
      _storage.write(
        key: _keyLocalCameraIp,
        value: settings.knownLocalCameraIp,
      ),
      _storage.write(
        key: _keyInternetAccessEnabled,
        value: settings.internetAccessEnabled ? 'true' : 'false',
      ),
      _storage.write(
        key: _keyInternetAccessMode,
        value: settings.internetAccessMode.storageValue,
      ),
      _storage.write(
        key: _keyFixedPublicIp,
        value: IpResolverClient.extractCleanHost(settings.fixedPublicIp),
      ),
      _storage.write(
        key: _keyDomainName,
        value: IpResolverClient.extractCleanHost(settings.domainName),
      ),
      _storage.write(
        key: _keyDynamicPublicIp,
        value: IpResolverClient.extractCleanHost(settings.dynamicPublicIp),
      ),
      _storage.write(
        key: _keyCameraExternalPorts,
        value: jsonEncode(settings.cameraExternalPorts),
      ),
      _storage.write(
        key: _keyRooms,
        value: jsonEncode(settings.rooms.map((r) => r.toJson()).toList()),
      ),
    ]);
  }

  Future<String?> readFcmTopic() async {
    final raw = await _storage.read(key: _keyFcmTopic);
    final trimmed = raw?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> saveFcmTopic(String? topic) async {
    final trimmed = topic?.trim() ?? '';
    if (trimmed.isEmpty) {
      await _storage.delete(key: _keyFcmTopic);
    } else {
      await _storage.write(key: _keyFcmTopic, value: trimmed);
    }
  }

  Future<void> clear() => _storage.deleteAll();
}
