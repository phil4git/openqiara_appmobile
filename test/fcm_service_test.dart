import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:openqiara_app/models/app_settings.dart';
import 'package:openqiara_app/services/fcm_service.dart';
import 'package:openqiara_app/services/notification_service.dart';
import 'package:openqiara_app/services/openqiara_client.dart';
import 'package:openqiara_app/services/push_relay_config.dart';
import 'package:openqiara_app/services/settings_storage.dart';

class _MemorySettingsStorage extends SettingsStorage {
  AppSettings _settings;
  String? _topic;

  _MemorySettingsStorage(this._settings);

  @override
  Future<AppSettings> load() async => _settings;

  @override
  Future<void> save(AppSettings settings) async {
    _settings = settings;
  }

  @override
  Future<String?> readFcmTopic() async => _topic;

  @override
  Future<void> saveFcmTopic(String? topic) async {
    _topic = topic;
  }
}

class _FakeNotificationService extends NotificationService {
  final List<AlarmNotificationPayload> shown = [];

  @override
  Future<void> showAlarmNotification(AlarmNotificationPayload payload) async {
    shown.add(payload);
  }
}

void main() {
  test('PushRelayConfig normalizes host and keeps default URL', () {
    expect(
      PushRelayConfig.defaultRelayUrl,
      'https://openqiara-fcm-relay.test-openqiara.workers.dev',
    );
    expect(
      PushRelayConfig.normalizeUrl(
        'openqiara-fcm-relay.test-openqiara.workers.dev/',
      ),
      'https://openqiara-fcm-relay.test-openqiara.workers.dev',
    );
  });

  test('FcmService.fetchTopicFromRelay posts Bearer secret to /topic', () async {
    const secret =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    String? gotPath;
    String? gotAuth;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      gotPath = req.uri.path;
      gotAuth = req.headers.value(HttpHeaders.authorizationHeader);
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'topic': 'oq_deadbeef'}));
      await req.response.close();
    });

    final topic = await FcmService.instance.fetchTopicFromRelay(
      secret,
      relayUrl: 'http://127.0.0.1:${server.port}',
    );

    expect(gotPath, '/topic');
    expect(gotAuth, 'Bearer $secret');
    expect(topic, 'oq_deadbeef');
  });

  test('handlePushData updates dynamicPublicIp on public_ip_changed', () async {
    final storage = _MemorySettingsStorage(
      const AppSettings(
        adminPassword: 'secret',
        localCameraIp: '192.168.1.50',
        internetAccessEnabled: true,
        internetAccessMode: InternetAccessMode.dynamicPublicIp,
        dynamicPublicIp: '203.0.113.10',
      ),
    );

    await FcmService.handlePushData(
      {'event': 'public_ip_changed', 'public_ip': '198.51.100.77'},
      isBackground: true,
      isIos: false,
      storage: storage,
    );

    final updated = await storage.load();
    expect(updated.dynamicPublicIp, '198.51.100.77');
  });

  test('handlePushData stores dynamicPublicIp even when fixed IP is active without altering activePublicHost', () async {
    final storage = _MemorySettingsStorage(
      const AppSettings(
        adminPassword: 'secret',
        localCameraIp: '192.168.1.50',
        internetAccessEnabled: true,
        internetAccessMode: InternetAccessMode.fixedPublicIp,
        fixedPublicIp: '203.0.113.10',
      ),
    );

    await FcmService.handlePushData(
      {'event': 'public_ip_changed', 'public_ip': '198.51.100.77'},
      isBackground: true,
      isIos: false,
      storage: storage,
    );

    final updated = await storage.load();
    expect(updated.dynamicPublicIp, '198.51.100.77');
    expect(updated.activePublicHost, '203.0.113.10');
  });

  test('handlePushData shows urgent local alert on Android and skips iOS', () async {
    final notif = _FakeNotificationService();

    await FcmService.handlePushData(
      {
        'event': 'alarm_triggered',
        'title': 'Alarme déclenchée !',
        'body': 'Déclenchée par : Salon',
        'urgent': 'true',
      },
      isBackground: true,
      isIos: false,
      notifications: notif,
    );

    expect(notif.shown.length, 1);
    expect(notif.shown.first.isUrgent, isTrue);
    expect(notif.shown.first.title, 'Alarme déclenchée !');
    expect(notif.shown.first.body, 'Déclenchée par : Salon');

    // iOS relies on APNs alert payload directly, no duplicate local notification
    await FcmService.handlePushData(
      {
        'event': 'alarm_triggered',
        'title': 'Alarme déclenchée !',
        'body': 'Déclenchée par : Salon',
        'urgent': 'true',
      },
      isBackground: true,
      isIos: true,
      notifications: notif,
    );
    expect(notif.shown.length, 1);
  });

  test('PushServerConfig.fromJson parses API response', () {
    final cfg = PushServerConfig.fromJson({
      'enabled': true,
      'push_secret': 'abcd' * 16,
      'public_ip_interval_minutes': 15,
    });
    expect(cfg.enabled, isTrue);
    expect(cfg.pushSecret.length, 64);
    expect(cfg.publicIpIntervalMinutes, 15);
  });
}
