import 'dart:io';
import 'package:dio/dio.dart';

/// Utilitaire de construction d'URLs OpenQiara et de détection autonome
/// de l'adresse IPv4 publique (AWS -> Cloudflare -> ipify).
class IpResolverClient {
  static const List<String> publicIpEndpoints = [
    'https://checkip.amazonaws.com',
    'https://ipv4.icanhazip.com',
    'https://api.ipify.org',
  ];
  static const String openQiaraScheme = 'http';
  static const int openQiaraPort = 8353;

  Dio? _dio;

  IpResolverClient({Dio? dio}) : _dio = dio;

  Dio _getDio() {
    return _dio ??= Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
        responseType: ResponseType.plain,
      ),
    );
  }

  /// Construit l'URL de base du serveur OpenQiara à partir de l'IP ou du domaine
  /// (`http://<ip>:8353` par défaut, ou `http://[<ipv6>]:8353` pour IPv6).
  static String buildOpenQiaraBaseUrl(
    String ip, {
    String scheme = openQiaraScheme,
    int port = openQiaraPort,
  }) {
    final trimmed = ip.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed.replaceAll(RegExp(r'/+$'), '');
    }
    final isIpv6 = trimmed.contains(':') && !trimmed.startsWith('[');
    final host = isIpv6 ? '[$trimmed]' : trimmed;
    final isDefaultPort =
        (scheme == 'http' && port == 80) || (scheme == 'https' && port == 443);
    return isDefaultPort ? '$scheme://$host' : '$scheme://$host:$port';
  }

  /// Nettoie une IP ou un nom d'hôte saisi manuellement (retire schéma, chemin et port éventuel).
  static String extractCleanHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.host.isNotEmpty) {
        return uri.host;
      }
    }
    final withoutSlash = trimmed.split('/').first.trim();
    // Si IPv6 sans crochets (plusieurs ':'), retourne tel quel
    if (InternetAddress.tryParse(withoutSlash) != null) {
      return withoutSlash;
    }
    final uri = Uri.tryParse('http://$withoutSlash');
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host;
    }
    return withoutSlash;
  }

  /// Vérifie qu'une chaîne correspond à une adresse IPv4 ou IPv6 valide.
  static bool isValidIpAddress(String raw) {
    final host = extractCleanHost(raw);
    return host.isNotEmpty && InternetAddress.tryParse(host) != null;
  }

  /// Vérifie qu'une chaîne correspond à une adresse IPv4 valide.
  static bool isValidIpv4Address(String raw) {
    final host = extractCleanHost(raw);
    if (host.isEmpty) return false;
    final addr = InternetAddress.tryParse(host);
    return addr != null && addr.type == InternetAddressType.IPv4;
  }

  /// Vérifie qu'une chaîne correspond à un nom de domaine valide (ex. `maison.exemple.fr`).
  static bool isValidDomainName(String raw) {
    final host = extractCleanHost(raw);
    if (host.isEmpty || host.contains(RegExp(r'\s'))) return false;
    if (InternetAddress.tryParse(host) != null) return false;
    return RegExp(
      r'^(?=.{1,253}$)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$',
    ).hasMatch(host);
  }

  /// Construit l'URL locale de la caméra sur le port 80 : `http://<IP LOCALE>`.
  static String buildLocalCameraBaseUrl(String localIpOrHost) {
    final host = extractCleanHost(localIpOrHost);
    return buildOpenQiaraBaseUrl(host, port: 80);
  }

  /// Construit l'URL extérieure de la caméra sur le port attribué (8353 par défaut) :
  /// `http://<IP ou DOMAINE>:<port>`.
  static String buildExternalCameraBaseUrl(
    String ipOrDomain, {
    int port = openQiaraPort,
  }) {
    final host = extractCleanHost(ipOrDomain);
    return buildOpenQiaraBaseUrl(host, port: port);
  }

  /// Détecte l'adresse IPv4 publique du réseau courant en interrogeant en cascade
  /// AWS (`checkip.amazonaws.com`), Cloudflare (`ipv4.icanhazip.com`) et ipify (`api.ipify.org`).
  Future<String> fetchPublicIpv4({
    List<String> endpoints = publicIpEndpoints,
  }) async {
    final dio = _getDio();
    Object? lastError;

    for (final endpoint in endpoints) {
      try {
        final res = await dio.get<String>(
          endpoint,
          options: Options(
            responseType: ResponseType.plain,
            sendTimeout: const Duration(seconds: 3),
            receiveTimeout: const Duration(seconds: 3),
          ),
        );
        final candidate = (res.data ?? '').trim();
        if (isValidIpv4Address(candidate)) {
          return candidate;
        }
      } catch (e) {
        lastError = e;
      }
    }

    if (lastError != null) {
      throw FormatException(
        'Impossible de déterminer l\'IP publique (${formatError(lastError)}).',
      );
    }
    throw const FormatException(
      'Impossible de déterminer l\'IP publique (aucune IPv4 valide retournée).',
    );
  }

  static String formatError(Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      return 'HTTP ${code ?? "ERR"} : ${error.message ?? error.type.name}';
    }
    if (error is FormatException) {
      return error.message;
    }
    return error.toString();
  }
}
