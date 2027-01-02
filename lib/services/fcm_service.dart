import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'ip_resolver_client.dart';
import 'notification_service.dart';
import 'push_relay_config.dart';
import 'settings_storage.dart';

/// Handler top-level obligatoire pour traiter les messages FCM en arrière-plan
/// ou lorsque l'application est fermée (Android data-only + iOS background).
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  await FcmService.handleRemoteMessage(message, isBackground: true);
}

/// Service Firebase Cloud Messaging couplé au relais `openqiara-fcm-relay`.
///
/// - Actif sur Android et iOS (sans effet sur Linux Desktop / Web / tests).
/// - Dérive le topic FCM du foyer via `POST <relay_url>/topic` (`Bearer <push_secret>`).
/// - Affiche les notifications locales sur Android (MP3 + `FLAG_INSISTENT` sur alarme).
/// - Met à jour silencieusement `dynamicPublicIp` à réception de `public_ip_changed`.
class FcmService {
  static final FcmService instance = FcmService();

  static const int minPushSecretLength = 32;

  final StreamController<String> _publicIpController =
      StreamController<String>.broadcast();
  StreamSubscription<RemoteMessage>? _onMessageSub;

  bool _initialized = false;
  bool _firebaseReady = false;
  bool _permissionsRequested = false;

  /// Vrai sur Android et iOS (plateformes supportant Firebase Messaging).
  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Vrai une fois Firebase initialisé avec succès sur la plateforme courante.
  bool get isReady => _firebaseReady;

  /// Émet les nouvelles adresses IPv4 publiques reçues via FCM au premier plan.
  Stream<String> get onPublicIpChanged => _publicIpController.stream;

  Future<void> initialize() async {
    if (_initialized || !isSupported) return;
    _initialized = true;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      if (Platform.isIOS) {
        await FirebaseMessaging.instance
            .setForegroundNotificationPresentationOptions(
          alert: true,
          badge: true,
          sound: true,
        );
      }
      _onMessageSub?.cancel();
      _onMessageSub = FirebaseMessaging.onMessage.listen((message) {
        unawaited(handleRemoteMessage(message, isBackground: false));
      });
      _firebaseReady = true;
    } catch (e) {
      // Sur iOS tant que GoogleService-Info.plist n'est pas configuré, ou en test,
      // l'application reste fonctionnelle sans crash.
      debugPrint('FCM initialize skipped/failed: $e');
      _firebaseReady = false;
    }
  }

  Future<void> requestPermissions() async {
    if (_permissionsRequested || !_firebaseReady) return;
    _permissionsRequested = true;
    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        criticalAlert: true,
      );
    } catch (_) {
      // Ne bloque pas le démarrage de l'application
    }
  }

  /// Interroge `POST <relay_url>/topic` avec `Authorization: Bearer <pushSecret>`
  /// pour obtenir le topic FCM dérivé (`oq_<hmac>`).
  Future<String?> fetchTopicFromRelay(
    String pushSecret, {
    Dio? dio,
    String? relayUrl,
  }) async {
    final secret = pushSecret.trim();
    if (secret.length < minPushSecretLength) return null;

    final baseUrl = PushRelayConfig.normalizeUrl(
      relayUrl ?? await PushRelayConfig.loadRelayUrl(),
    );
    if (baseUrl.isEmpty) return null;

    final client = dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 8),
          ),
        );

    final res = await client.post(
      '$baseUrl/topic',
      options: Options(
        headers: {
          'Authorization': 'Bearer $secret',
          'Accept': 'application/json',
        },
      ),
    );
    if (res.data is Map) {
      final topic = (res.data as Map)['topic']?.toString().trim() ?? '';
      if (topic.isNotEmpty) return topic;
    }
    return null;
  }

  /// Synchronise l'abonnement au topic FCM correspondant à [pushSecret].
  /// Se désabonne de l'ancien topic si le foyer ou le secret a changé.
  Future<String?> syncSubscription(
    String pushSecret, {
    SettingsStorage? storage,
    Dio? dio,
    String? relayUrl,
  }) async {
    if (!_firebaseReady) return null;
    final store = storage ?? SettingsStorage();

    final topic = await fetchTopicFromRelay(
      pushSecret,
      dio: dio,
      relayUrl: relayUrl,
    );
    if (topic == null || topic.isEmpty) return null;

    final previousTopic = await store.readFcmTopic();
    if (previousTopic != null &&
        previousTopic.isNotEmpty &&
        previousTopic != topic) {
      try {
        await FirebaseMessaging.instance.unsubscribeFromTopic(previousTopic);
      } catch (_) {}
    }

    await FirebaseMessaging.instance.subscribeToTopic(topic);
    await store.saveFcmTopic(topic);
    return topic;
  }

  /// Désabonne le terminal du topic FCM précédemment enregistré.
  Future<void> unsubscribeAll({SettingsStorage? storage}) async {
    final store = storage ?? SettingsStorage();
    final previousTopic = await store.readFcmTopic();
    if (_firebaseReady && previousTopic != null && previousTopic.isNotEmpty) {
      try {
        await FirebaseMessaging.instance.unsubscribeFromTopic(previousTopic);
      } catch (_) {}
    }
    await store.saveFcmTopic(null);
  }

  static Future<void> handleRemoteMessage(
    RemoteMessage message, {
    required bool isBackground,
    SettingsStorage? storage,
    NotificationService? notifications,
  }) async {
    await handlePushData(
      message.data,
      isBackground: isBackground,
      isIos: !kIsWeb && Platform.isIOS,
      storage: storage,
      notifications: notifications,
    );
  }

  /// Traite le dictionnaire `data` d'un message FCM reçu du relais.
  @visibleForTesting
  static Future<void> handlePushData(
    Map<String, dynamic> data, {
    required bool isBackground,
    required bool isIos,
    SettingsStorage? storage,
    NotificationService? notifications,
  }) async {
    final event = data['event']?.toString().trim() ?? '';

    if (event == 'public_ip_changed') {
      final candidate = IpResolverClient.extractCleanHost(
        data['public_ip']?.toString() ?? '',
      );
      if (!IpResolverClient.isValidIpv4Address(candidate)) return;

      final store = storage ?? SettingsStorage();
      final current = await store.load();
      final existing =
          IpResolverClient.extractCleanHost(current.dynamicPublicIp);
      if (existing == candidate) return;

      await store.save(current.copyWith(dynamicPublicIp: candidate));
      if (!isBackground) {
        instance._publicIpController.add(candidate);
      }
      return;
    }

    if (event == 'alarm_triggered' || event == 'alarm_state') {
      // Sur iOS, le relais envoie une alerte APNs native (`aps.alert`) qui
      // s'affiche directement en arrière-plan comme au premier plan.
      if (isIos) return;

      final isUrgent = event == 'alarm_triggered' ||
          data['urgent']?.toString().toLowerCase() == 'true';
      var title = data['title']?.toString().trim() ?? '';
      var body = data['body']?.toString().trim() ?? '';

      if (title.isEmpty) {
        title = isUrgent ? 'Alarme déclenchée !' : 'Changement d\'état alarme';
      }
      if (body.isEmpty) {
        final triggeredBy = data['triggered_by']?.toString().trim() ?? '';
        body = isUrgent
            ? (triggeredBy.isNotEmpty
                ? 'Déclenchée par : $triggeredBy'
                : 'Intrusion détectée par votre centrale OpenQiara.')
            : 'L\'état de votre centrale OpenQiara a changé.';
      }

      final notif = notifications ?? NotificationService.instance;
      await notif.showAlarmNotification(
        AlarmNotificationPayload(
          title: title,
          body: body,
          isUrgent: isUrgent,
        ),
      );
    }
  }
}
