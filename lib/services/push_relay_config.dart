import 'dart:convert';
import 'package:flutter/services.dart';

/// Charge l'URL du relais Cloudflare `openqiara-fcm-relay` depuis le fichier
/// de configuration embarqué (`assets/config/push_config.json`), non modifiable
/// par l'utilisateur dans l'interface.
class PushRelayConfig {
  static const String assetPath = 'assets/config/push_config.json';
  static const String defaultRelayUrl =
      'https://openqiara-fcm-relay.test-openqiara.workers.dev';

  static String? _cachedRelayUrl;

  /// Retourne l'URL normalisée du relais (sans `/` final).
  static Future<String> loadRelayUrl({AssetBundle? bundle}) async {
    if (bundle == null && _cachedRelayUrl != null) {
      return _cachedRelayUrl!;
    }
    try {
      final raw = await (bundle ?? rootBundle).loadString(assetPath);
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final candidate = normalizeUrl(decoded['relay_url']?.toString() ?? '');
        if (candidate.isNotEmpty) {
          if (bundle == null) _cachedRelayUrl = candidate;
          return candidate;
        }
      }
    } catch (_) {
      // Repli sur la valeur par défaut embarquée (ex. tests unitaires sans asset)
    }
    return defaultRelayUrl;
  }

  static String normalizeUrl(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('https://') || trimmed.startsWith('http://')) {
      return trimmed;
    }
    return 'https://$trimmed';
  }
}
