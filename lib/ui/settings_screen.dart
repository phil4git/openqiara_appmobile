import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/app_settings.dart';
import '../models/openqiara_models.dart';
import '../providers/app_providers.dart';
import '../services/ip_resolver_client.dart';
import '../services/openqiara_client.dart';

/// Formulaire de réglages réutilisable (intégré dans l'onglet Réglages ou un écran dédié).
class SettingsForm extends ConsumerStatefulWidget {
  final VoidCallback? onSaved;

  const SettingsForm({super.key, this.onSaved});

  @override
  ConsumerState<SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends ConsumerState<SettingsForm> {
  static const String _sectionLocalCameras = 'local_cameras';
  static const String _sectionInternetAccess = 'internet_access';
  static const String _sectionSiren = 'siren';
  static const String _sectionSystem = 'system';

  final _sirenFormKey = GlobalKey<FormState>();
  String? _expandedSectionId = _sectionLocalCameras;
  late final TextEditingController _armingDelayCtrl;
  late final TextEditingController _pendingDelayCtrl;
  late final TextEditingController _wailDurationCtrl;
  late final TextEditingController _fixedPublicIpCtrl;
  late final TextEditingController _domainNameCtrl;
  final Map<String, TextEditingController> _portCtrls = {};

  String _adminPassword = '';
  bool _backgroundMonitoring = true;
  String _localCameraIp = '';
  bool _internetAccessEnabled = false;
  InternetAccessMode _internetAccessMode = InternetAccessMode.fixedPublicIp;
  String _dynamicPublicIp = '';
  Map<String, int> _cameraExternalPorts = const {};

  bool _hydrated = false;
  bool _sirenHydrated = false;
  bool _systemBusy = false;
  bool _associationDialogOpen = false;
  bool _internetDirty = false;
  String? _internetValidationError;
  bool _publicIpLoading = false;
  String? _publicIpLookupError;

  // Test de connectivité locale (carte "Connexion aux caméras")
  bool _localProbeRunning = false;
  bool _isOnLocalNetwork = false;
  final Map<String, bool> _localReachable = {};
  int _localProbeGen = 0;

  // Test de connectivité externe (carte "Connexion depuis Internet")
  bool _externalProbeRunning = false;
  final Map<String, bool> _externalReachable = {};
  int _externalProbeGen = 0;

  String _lastSecondarySignature = '';

  @override
  void initState() {
    super.initState();
    final current = ref.read(settingsProvider).valueOrNull;
    _hydrated = current != null;
    final initial = current ?? const AppSettings.empty();
    _adminPassword = initial.adminPassword;
    _backgroundMonitoring = initial.backgroundMonitoring;
    _localCameraIp = initial.knownLocalCameraIp;
    _internetAccessEnabled = initial.internetAccessEnabled;
    _internetAccessMode = initial.internetAccessMode;
    _dynamicPublicIp = initial.dynamicPublicIp;
    _cameraExternalPorts = Map<String, int>.from(initial.cameraExternalPorts);

    _fixedPublicIpCtrl = TextEditingController(text: initial.fixedPublicIp);
    _domainNameCtrl = TextEditingController(text: initial.domainName);

    final sirenCfg = ref.read(openQiaraProvider).sirenConfig;
    _sirenHydrated = sirenCfg.armingDelaySeconds != null ||
        sirenCfg.pendingDelaySeconds != null ||
        sirenCfg.wailDurationSeconds != null;
    _armingDelayCtrl = TextEditingController(
      text: sirenCfg.armingDelaySeconds?.toString() ?? '',
    );
    _pendingDelayCtrl = TextEditingController(
      text: sirenCfg.pendingDelaySeconds?.toString() ?? '',
    );
    _wailDurationCtrl = TextEditingController(
      text: sirenCfg.wailDurationSeconds?.toString() ?? '',
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cams = _secondaryCameras(ref.read(openQiaraProvider).sensors);
      _syncPortControllers(_buildDraftSettings(), cams, force: true);
      if (_localCameraIp.isNotEmpty) {
        unawaited(_probeLocalCameras());
      }
      if (_internetAccessEnabled && _buildDraftSettings().hasValidPublicUrl) {
        unawaited(_probeExternalCameras());
      }
    });
  }

  @override
  void dispose() {
    _localProbeGen++;
    _externalProbeGen++;
    _armingDelayCtrl.dispose();
    _pendingDelayCtrl.dispose();
    _wailDurationCtrl.dispose();
    _fixedPublicIpCtrl.dispose();
    _domainNameCtrl.dispose();
    for (final ctrl in _portCtrls.values) {
      ctrl.dispose();
    }
    _portCtrls.clear();
    super.dispose();
  }

  List<Sensor> _secondaryCameras(List<Sensor> sensors) =>
      sensors.where((s) => s.isSecondaryCamera).toList();

  AppSettings _buildDraftSettings({
    String? adminPassword,
    bool? backgroundMonitoring,
    String? localCameraIp,
    bool? internetAccessEnabled,
    InternetAccessMode? internetAccessMode,
    String? fixedPublicIp,
    String? domainName,
    String? dynamicPublicIp,
    Map<String, int>? cameraExternalPorts,
  }) {
    final existingRooms =
        ref.read(settingsProvider).valueOrNull?.rooms ?? const [];
    return AppSettings(
      adminPassword: adminPassword ?? _adminPassword,
      backgroundMonitoring: backgroundMonitoring ?? _backgroundMonitoring,
      localCameraIp: localCameraIp ?? _localCameraIp,
      internetAccessEnabled: internetAccessEnabled ?? _internetAccessEnabled,
      internetAccessMode: internetAccessMode ?? _internetAccessMode,
      fixedPublicIp: fixedPublicIp ?? _fixedPublicIpCtrl.text.trim(),
      domainName: domainName ?? _domainNameCtrl.text.trim(),
      dynamicPublicIp: dynamicPublicIp ?? _dynamicPublicIp,
      cameraExternalPorts: cameraExternalPorts ?? _cameraExternalPorts,
      rooms: existingRooms,
    );
  }

  void _syncPortControllers(
    AppSettings settings,
    List<Sensor> secondaryCameras, {
    bool force = false,
  }) {
    final desiredPorts = <String, int>{
      AppSettings.primaryCameraPortKey: settings.primaryExternalPort,
      ...settings.resolveSecondaryExternalPorts(secondaryCameras),
    };

    for (final entry in desiredPorts.entries) {
      final existing = _portCtrls[entry.key];
      final expectedText = entry.value.toString();
      if (existing == null) {
        _portCtrls[entry.key] = TextEditingController(text: expectedText);
      } else if (force && !_internetDirty && existing.text != expectedText) {
        existing.text = expectedText;
      }
    }

    final obsoleteKeys =
        _portCtrls.keys.where((k) => !desiredPorts.containsKey(k)).toList();
    for (final key in obsoleteKeys) {
      _portCtrls.remove(key)?.dispose();
    }
  }

  Future<void> _persistSettings(
    AppSettings next, {
    String? feedbackMessage,
    bool invokeOnSaved = false,
  }) async {
    setState(() {
      _adminPassword = next.adminPassword;
      _backgroundMonitoring = next.backgroundMonitoring;
      _localCameraIp = next.knownLocalCameraIp;
      _internetAccessEnabled = next.internetAccessEnabled;
      _internetAccessMode = next.internetAccessMode;
      _dynamicPublicIp = next.dynamicPublicIp;
      _cameraExternalPorts = Map<String, int>.from(next.cameraExternalPorts);
      _internetDirty = false;
      _internetValidationError = null;
    });

    await ref.read(settingsProvider.notifier).updateSettings(next);
    if (!mounted) return;
    if (invokeOnSaved && widget.onSaved != null) {
      widget.onSaved!();
    } else if (feedbackMessage != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(feedbackMessage)));
    }
  }

  Future<void> _startPrimaryCameraAssociation() async {
    _associationDialogOpen = true;
    final CameraAssociationResult? result;
    try {
      result = await showCameraAssociationDialog(
        context,
        adminPassword: _adminPassword,
        initialLocalIp: _localCameraIp,
      );
    } finally {
      _associationDialogOpen = false;
    }
    if (result == null || !mounted) return;

    final current =
        ref.read(settingsProvider).valueOrNull ?? _buildDraftSettings();
    final next = current.copyWith(
      adminPassword: result.adminPassword,
      localCameraIp: result.localCameraIp,
    );
    await _persistSettings(
      next,
      feedbackMessage: 'Association à la caméra principale terminée.',
      invokeOnSaved: true,
    );
    if (!mounted) return;
    unawaited(_probeLocalCameras());
    if (next.internetAccessEnabled && next.hasValidPublicUrl) {
      unawaited(_probeExternalCameras(overrideSettings: next));
    }
  }

  Future<void> _toggleBackgroundMonitoring(bool enabled) async {
    final current =
        ref.read(settingsProvider).valueOrNull ?? _buildDraftSettings();
    await _persistSettings(
      current.copyWith(backgroundMonitoring: enabled),
      feedbackMessage: enabled
          ? 'Exécution en arrière-plan activée.'
          : 'Exécution en arrière-plan désactivée.',
    );
  }

  /// Sonde la caméra principale sur son URL locale : si elle répond, le téléphone
  /// est sur le même réseau local et l'on teste également chaque caméra secondaire.
  Future<void> _probeLocalCameras() async {
    final localIp = IpResolverClient.extractCleanHost(_localCameraIp);
    if (localIp.isEmpty) {
      if (mounted) {
        setState(() {
          _localProbeRunning = false;
          _isOnLocalNetwork = false;
          _localReachable.clear();
        });
      }
      return;
    }

    final gen = ++_localProbeGen;
    final secondaryCameras = _secondaryCameras(
      ref.read(openQiaraProvider).sensors,
    );
    final probe = ref.read(localCameraProbeProvider);
    final pwd = _adminPassword;

    if (mounted) {
      setState(() => _localProbeRunning = true);
    }

    bool primaryOnNetwork = false;
    bool primaryAccessible = false;
    try {
      final res = await probe(
        IpResolverClient.buildLocalCameraBaseUrl(localIp),
        adminPassword: pwd,
      );
      primaryOnNetwork = true;
      primaryAccessible =
          res.authState != CameraAuthProbeState.passwordRequired;
    } catch (_) {
      primaryOnNetwork = false;
    }

    if (!mounted || gen != _localProbeGen) return;

    if (!primaryOnNetwork) {
      setState(() {
        _localProbeRunning = false;
        _isOnLocalNetwork = false;
        _localReachable.clear();
      });
      return;
    }

    setState(() {
      _isOnLocalNetwork = true;
      _localReachable[AppSettings.primaryCameraPortKey] = primaryAccessible;
    });

    if (secondaryCameras.isEmpty) {
      if (mounted && gen == _localProbeGen) {
        setState(() => _localProbeRunning = false);
      }
      return;
    }

    final results = <String, bool>{};
    await Future.wait(
      secondaryCameras.map((cam) async {
        final url = cam.localBaseUrl;
        if (url == null || url.isEmpty) {
          results[cam.sensorKey] = false;
          return;
        }
        try {
          final res = await probe(url, adminPassword: pwd);
          results[cam.sensorKey] =
              res.authState != CameraAuthProbeState.passwordRequired;
        } catch (_) {
          results[cam.sensorKey] = false;
        }
      }),
    );

    if (!mounted || gen != _localProbeGen) return;
    setState(() {
      _localReachable.addAll(results);
      _localProbeRunning = false;
    });
  }

  /// Teste la joignabilité externe (via l'URL publique) de la caméra principale
  /// puis de chaque caméra secondaire.
  Future<void> _probeExternalCameras({AppSettings? overrideSettings}) async {
    final settings = overrideSettings ?? _buildDraftSettings();
    if (!settings.internetAccessEnabled || !settings.hasValidPublicUrl) {
      if (mounted) {
        setState(() {
          _externalProbeRunning = false;
          _externalReachable.clear();
        });
      }
      return;
    }

    final gen = ++_externalProbeGen;
    final secondaryCameras = _secondaryCameras(
      ref.read(openQiaraProvider).sensors,
    );
    final probe = ref.read(localCameraProbeProvider);
    final pwd = settings.adminPassword;

    if (mounted) {
      setState(() {
        _externalReachable.clear();
        _externalProbeRunning = true;
      });
    }

    final targets = <MapEntry<String, String>>[];
    final primaryUrl = settings.primaryPublicBaseUrl;
    if (primaryUrl != null && primaryUrl.isNotEmpty) {
      targets.add(MapEntry(AppSettings.primaryCameraPortKey, primaryUrl));
    }
    for (final cam in secondaryCameras) {
      final url = settings.secondaryPublicBaseUrl(cam, secondaryCameras);
      if (url != null && url.isNotEmpty) {
        targets.add(MapEntry(cam.sensorKey, url));
      }
    }

    final results = <String, bool>{};
    await Future.wait(
      targets.map((entry) async {
        try {
          final res = await probe(entry.value, adminPassword: pwd);
          results[entry.key] =
              res.authState != CameraAuthProbeState.passwordRequired;
        } catch (_) {
          results[entry.key] = false;
        }
      }),
    );

    if (!mounted || gen != _externalProbeGen) return;
    setState(() {
      _externalReachable
        ..clear()
        ..addAll(results);
      _externalProbeRunning = false;
    });
  }

  Map<String, int>? _parseExternalPorts(List<Sensor> secondaryCameras) {
    final parsed = <String, int>{};
    final used = <int>{};

    final keys = [
      (
        AppSettings.primaryCameraPortKey,
        ref.read(openQiaraProvider).primaryCameraLabel,
      ),
      ...secondaryCameras.map((c) => (c.sensorKey, c.label)),
    ];

    for (final (key, label) in keys) {
      final raw = _portCtrls[key]?.text.trim() ?? '';
      final port = int.tryParse(raw);
      if (port == null || port < 1 || port > 65535) {
        setState(() {
          _internetValidationError =
              'Port externe invalide pour « $label » (1 à 65535).';
        });
        return null;
      }
      if (!used.add(port)) {
        setState(() {
          _internetValidationError =
              'Le port externe $port est attribué à plusieurs caméras.';
        });
        return null;
      }
      parsed[key] = port;
    }
    return parsed;
  }

  Future<bool> _verifyOnLocalNetwork() async {
    final localIp = IpResolverClient.extractCleanHost(_localCameraIp);
    if (localIp.isEmpty) {
      if (mounted) setState(() => _isOnLocalNetwork = false);
      return false;
    }
    try {
      final res = await ref.read(localCameraProbeProvider)(
        IpResolverClient.buildLocalCameraBaseUrl(localIp),
        adminPassword: _adminPassword,
      );
      final onLocal = res.authState != CameraAuthProbeState.passwordRequired;
      if (mounted) {
        setState(() => _isOnLocalNetwork = onLocal);
      }
      return onLocal;
    } catch (_) {
      if (mounted) {
        setState(() => _isOnLocalNetwork = false);
      }
      return false;
    }
  }

  Future<void> _fetchPublicIpForCurrentMode({
    required bool autoSaveWhenValid,
  }) async {
    if (_publicIpLoading) return;
    setState(() {
      _publicIpLoading = true;
      _publicIpLookupError = null;
    });

    try {
      if (_internetAccessMode == InternetAccessMode.dynamicPublicIp) {
        final onLocal = await _verifyOnLocalNetwork();
        if (!mounted) return;
        if (!onLocal) {
          setState(() {
            _publicIpLoading = false;
            _publicIpLookupError =
                'Actualisation impossible : le téléphone doit être sur le réseau local du domicile.';
          });
          if (autoSaveWhenValid && _internetAccessEnabled) {
            final draft = _buildDraftSettings();
            if (draft.hasValidPublicUrl) {
              await _persistSettings(draft);
              if (mounted) {
                unawaited(_probeExternalCameras(overrideSettings: draft));
              }
            }
          }
          return;
        }
      }

      final ip = await ref.read(ipResolverProvider).fetchPublicIpv4();
      if (!mounted) return;
      if (_internetAccessMode == InternetAccessMode.fixedPublicIp) {
        if (_fixedPublicIpCtrl.text.trim().isEmpty) {
          _fixedPublicIpCtrl.text = ip;
          _fixedPublicIpCtrl.selection =
              TextSelection.collapsed(offset: ip.length);
        }
      } else if (_internetAccessMode == InternetAccessMode.dynamicPublicIp) {
        _dynamicPublicIp = ip;
      }
      setState(() => _publicIpLoading = false);

      if (autoSaveWhenValid && _internetAccessEnabled) {
        final draft = _buildDraftSettings();
        if (draft.hasValidPublicUrl) {
          await _persistSettings(draft);
          if (mounted) {
            unawaited(_probeExternalCameras(overrideSettings: draft));
          }
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _publicIpLoading = false;
        _publicIpLookupError = IpResolverClient.formatError(e);
      });
    }
  }

  Future<void> _toggleInternetAccess(bool enabled) async {
    final secondaryCameras = _secondaryCameras(
      ref.read(openQiaraProvider).sensors,
    );
    if (!enabled) {
      final current =
          ref.read(settingsProvider).valueOrNull ?? _buildDraftSettings();
      await _persistSettings(
        current.copyWith(internetAccessEnabled: false),
        feedbackMessage:
            'Accès depuis Internet désactivé. Utilisation des URL locales.',
      );
      if (mounted) {
        setState(() {
          _externalProbeRunning = false;
          _externalReachable.clear();
          _publicIpLookupError = null;
        });
      }
      return;
    }

    setState(() {
      _internetAccessEnabled = true;
      _internetValidationError = null;
      _publicIpLookupError = null;
    });
    _syncPortControllers(_buildDraftSettings(), secondaryCameras);

    final needsFixedLookup =
        _internetAccessMode == InternetAccessMode.fixedPublicIp &&
            _fixedPublicIpCtrl.text.trim().isEmpty;
    final needsDynamicLookup =
        _internetAccessMode == InternetAccessMode.dynamicPublicIp &&
            !IpResolverClient.isValidIpv4Address(_dynamicPublicIp);

    if (needsFixedLookup || needsDynamicLookup) {
      await _fetchPublicIpForCurrentMode(autoSaveWhenValid: true);
      return;
    }

    final draft = _buildDraftSettings(internetAccessEnabled: true);
    await _persistSettings(draft);
    if (mounted && draft.hasValidPublicUrl) {
      unawaited(_probeExternalCameras(overrideSettings: draft));
    }
  }

  Future<void> _selectInternetAccessMode(InternetAccessMode mode) async {
    setState(() {
      _internetAccessMode = mode;
      _internetValidationError = null;
      _publicIpLookupError = null;
    });

    if (mode == InternetAccessMode.fixedPublicIp &&
        _fixedPublicIpCtrl.text.trim().isEmpty) {
      await _fetchPublicIpForCurrentMode(autoSaveWhenValid: true);
      return;
    }

    if (mode == InternetAccessMode.dynamicPublicIp) {
      await _fetchPublicIpForCurrentMode(autoSaveWhenValid: true);
      return;
    }

    final draft = _buildDraftSettings(internetAccessMode: mode);
    if (draft.hasValidPublicUrl) {
      await _persistSettings(draft);
      if (mounted) {
        unawaited(_probeExternalCameras(overrideSettings: draft));
      }
    } else {
      setState(() {
        _internetDirty = true;
        _externalReachable.clear();
      });
    }
  }

  Future<void> _applyInternetConfigIfValid() async {
    if (!_internetAccessEnabled) return;
    final secondaryCameras = _secondaryCameras(
      ref.read(openQiaraProvider).sensors,
    );
    final ports = _parseExternalPorts(secondaryCameras);
    if (ports == null) return;

    final fixedIp = _fixedPublicIpCtrl.text.trim();
    final domain = _domainNameCtrl.text.trim();

    if (_internetAccessMode == InternetAccessMode.fixedPublicIp &&
        !IpResolverClient.isValidIpAddress(fixedIp)) {
      setState(() => _internetValidationError = null);
      return;
    }
    if (_internetAccessMode == InternetAccessMode.domainName &&
        !IpResolverClient.isValidDomainName(domain)) {
      setState(() => _internetValidationError = null);
      return;
    }
    if (_internetAccessMode == InternetAccessMode.dynamicPublicIp &&
        !IpResolverClient.isValidIpv4Address(_dynamicPublicIp)) {
      setState(() => _internetValidationError = null);
      return;
    }

    final current =
        ref.read(settingsProvider).valueOrNull ?? _buildDraftSettings();
    final next = current.copyWith(
      internetAccessEnabled: true,
      internetAccessMode: _internetAccessMode,
      fixedPublicIp: IpResolverClient.extractCleanHost(fixedIp),
      domainName: IpResolverClient.extractCleanHost(domain),
      dynamicPublicIp: IpResolverClient.extractCleanHost(_dynamicPublicIp),
      cameraExternalPorts: ports,
    );

    final unchanged =
        current.internetAccessEnabled == next.internetAccessEnabled &&
            current.internetAccessMode == next.internetAccessMode &&
            current.fixedPublicIp == next.fixedPublicIp &&
            current.domainName == next.domainName &&
            current.dynamicPublicIp == next.dynamicPublicIp &&
            current.externalPortsSignature == next.externalPortsSignature;
    if (unchanged) {
      setState(() {
        _internetDirty = false;
        _internetValidationError = null;
      });
      return;
    }

    await _persistSettings(next);
    if (mounted) {
      unawaited(_probeExternalCameras(overrideSettings: next));
    }
  }

  Future<void> _runSystemAction(
    Future<void> Function() action, {
    String? successMessage,
  }) async {
    if (_systemBusy) return;
    setState(() => _systemBusy = true);
    try {
      await action();
      if (mounted && successMessage != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(successMessage)),
          );
      }
    } on DioException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(OpenQiaraClient.formatDioError(e))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _systemBusy = false);
    }
  }

  Future<void> _toggleAutoUpdate(bool enabled) async {
    final hasSecondaryCameras =
        ref.read(openQiaraProvider).sensors.any((s) => s.isSecondaryCamera);
    final successMessage = enabled
        ? (hasSecondaryCameras
            ? 'Mises à jour de la caméra principale activées. Les caméras secondaires suivront automatiquement sa version.'
            : 'Mises à jour de la caméra activées.')
        : (hasSecondaryCameras
            ? 'Mises à jour automatiques de la caméra principale désactivées.'
            : 'Mises à jour de la caméra désactivées.');
    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).setAutoUpdate(enabled),
      successMessage: successMessage,
    );
  }

  Future<void> _toggleHomeKit(bool currentlyEnabled) async {
    final nextEnabled = !currentlyEnabled;
    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).setHomeKitEnabled(nextEnabled),
      successMessage: nextEnabled ? 'HomeKit activé.' : 'HomeKit désactivé.',
    );
  }

  Future<void> _saveSirenTimings() async {
    if (!_sirenFormKey.currentState!.validate()) return;
    final arming = int.parse(_armingDelayCtrl.text.trim());
    final pending = int.parse(_pendingDelayCtrl.text.trim());
    final wail = int.parse(_wailDurationCtrl.text.trim());

    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).updateSirenTimings(
            armingDelaySeconds: arming,
            pendingDelaySeconds: pending,
            wailDurationSeconds: wail,
          ),
      successMessage: 'Délais et durée de la sirène enregistrés.',
    );
  }

  Future<void> _toggleSirenDelayBeeps(bool enabled) async {
    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).setSirenDelayBeeps(enabled),
      successMessage: enabled
          ? 'Bips pendant les délais activés.'
          : 'Bips pendant les délais désactivés.',
    );
  }

  Future<void> _toggleSirenDisabled(bool disabled) async {
    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).setSirenDisabled(disabled),
      successMessage: disabled ? 'Sirène désactivée.' : 'Sirène réactivée.',
    );
  }

  Future<void> _testSiren() async {
    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).testSiren(),
      successMessage: 'Test de la sirène lancé (son discret).',
    );
  }

  Future<void> _showChangeAdminPasswordDialog() async {
    final newPassword = await showDialog<String>(
      context: context,
      builder: (_) => const _ChangeAdminPasswordDialog(),
    );
    if (newPassword == null || !mounted) return;

    await _runSystemAction(() async {
      await ref
          .read(openQiaraProvider.notifier)
          .changeAdminPassword(newPassword);
      if (mounted) {
        _adminPassword = newPassword;
        final hasSecondaryCameras = ref
            .read(openQiaraProvider)
            .sensors
            .any((s) => s.isSecondaryCamera);
        final msg = hasSecondaryCameras
            ? 'Mot de passe admin mis à jour. Les caméras secondaires '
                'se synchroniseront automatiquement dans la minute.'
            : 'Mot de passe admin mis à jour. Reconnexion en cours...';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg)),
        );
      }
    });
  }

  Future<void> _confirmRebootCamera() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Redémarrer la caméra ?'),
        content: const Text(
          'La caméra et la surveillance SSE seront brièvement interrompues '
          'pendant le redémarrage.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Redémarrer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await _runSystemAction(
      () => ref.read(openQiaraProvider.notifier).rebootCamera(),
      successMessage: 'Commande de redémarrage envoyée à la caméra.',
    );
  }

  Widget _buildConnectionIcon({
    required bool? reachable,
    required bool loading,
    String? tooltip,
  }) {
    if (loading && reachable == null) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final isConnected = reachable == true;
    final icon = Icon(
      isConnected ? Icons.wifi : Icons.wifi_off,
      color: isConnected ? Colors.green : Colors.orange,
      size: 20,
    );
    return tooltip != null ? Tooltip(message: tooltip, child: icon) : icon;
  }

  void _toggleSection(String sectionId) {
    setState(() {
      _expandedSectionId = _expandedSectionId == sectionId ? null : sectionId;
    });
  }

  Widget _buildAccordionCard({
    required String sectionId,
    required String title,
    required ThemeData theme,
    required ColorScheme scheme,
    required Color borderColor,
    bool showBusyIndicator = false,
    Widget? expandedHeaderAction,
    required Widget child,
  }) {
    final expanded = _expandedSectionId == sectionId;
    return Card(
      key: ValueKey('settings_section_$sectionId'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('settings_header_$sectionId'),
            onTap: () => _toggleSection(sectionId),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (expanded && expandedHeaderAction != null) ...[
                    expandedHeaderAction,
                    const SizedBox(width: 4),
                  ],
                  Icon(
                    expanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            if (showBusyIndicator) const LinearProgressIndicator(minHeight: 2),
            Divider(height: 1, color: borderColor),
            Padding(
              padding: const EdgeInsets.all(16),
              child: child,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLocalCamerasCard({
    required ThemeData theme,
    required ColorScheme scheme,
    required Color inputFill,
    required Color borderColor,
    required String primaryCameraLabel,
    required List<Sensor> secondaryCameras,
    required ButtonStyle Function({
      required bool enabled,
      bool danger,
      EdgeInsetsGeometry? padding,
    }) settingsButtonStyle,
  }) {
    final hasPrimaryIp = _localCameraIp.isNotEmpty;

    Widget buildCameraRow({
      required String name,
      required String ipLabel,
      required bool hasIp,
      required String reachabilityKey,
    }) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: inputFill,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ipLabel,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: hasIp ? 'monospace' : null,
                      color: hasIp ? scheme.onSurface : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (_isOnLocalNetwork) ...[
              const SizedBox(width: 10),
              _buildConnectionIcon(
                reachable: _localReachable[reachabilityKey],
                loading: _localProbeRunning,
                tooltip: _localReachable[reachabilityKey] == true
                    ? 'Joignable sur le réseau local'
                    : 'Injoignable sur le réseau local',
              ),
            ],
          ],
        ),
      );
    }

    return _buildAccordionCard(
      sectionId: _sectionLocalCameras,
      title: 'Connexion depuis le domicile',
      theme: theme,
      scheme: scheme,
      borderColor: borderColor,
      expandedHeaderAction: hasPrimaryIp
          ? IconButton(
              tooltip: 'Tester la connexion locale',
              onPressed: _localProbeRunning ? null : _probeLocalCameras,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              icon: _localProbeRunning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 20),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          buildCameraRow(
            name: primaryCameraLabel,
            ipLabel: hasPrimaryIp ? _localCameraIp : 'Non configurée',
            hasIp: hasPrimaryIp,
            reachabilityKey: AppSettings.primaryCameraPortKey,
          ),
          ...secondaryCameras.map((cam) {
            final host = IpResolverClient.extractCleanHost(cam.host ?? '');
            final hasHost = host.isNotEmpty;
            return Padding(
              padding: const EdgeInsets.only(top: 8),
              child: buildCameraRow(
                name: cam.label,
                ipLabel: hasHost ? host : 'En attente d\'annonce',
                hasIp: hasHost,
                reachabilityKey: cam.sensorKey,
              ),
            );
          }),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: _startPrimaryCameraAssociation,
            style: settingsButtonStyle(
              enabled: true,
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            icon: const Icon(Icons.link, size: 18),
            label: const FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'Associer la caméra principale',
                maxLines: 1,
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInternetAccessCard({
    required ThemeData theme,
    required ColorScheme scheme,
    required Color inputFill,
    required Color borderColor,
    required OutlineInputBorder inputBorder,
    required String primaryCameraLabel,
    required List<Sensor> secondaryCameras,
  }) {
    final hintColor = scheme.onSurfaceVariant.withValues(alpha: 0.45);
    final draftSettings = _buildDraftSettings();
    final fixedIpTrimmed = _fixedPublicIpCtrl.text.trim();
    final domainTrimmed = _domainNameCtrl.text.trim();
    final hasValidPublicUrl = draftSettings.hasValidPublicUrl;

    final camerasForNat = <({
      String key,
      String name,
      String localIp,
      int defaultPort,
    })>[
      (
        key: AppSettings.primaryCameraPortKey,
        name: primaryCameraLabel,
        localIp: _localCameraIp.isNotEmpty ? _localCameraIp : 'Non configurée',
        defaultPort: draftSettings.primaryExternalPort,
      ),
      ...secondaryCameras.map((cam) {
        final localIp = IpResolverClient.extractCleanHost(cam.host ?? '');
        return (
          key: cam.sensorKey,
          name: cam.label,
          localIp: localIp.isNotEmpty ? localIp : 'En attente d\'annonce',
          defaultPort: draftSettings.externalPortForSecondary(
            cam,
            secondaryCameras,
          ),
        );
      }),
    ];

    int portForKey(String key, int fallback) {
      final parsed = int.tryParse(_portCtrls[key]?.text.trim() ?? '');
      if (parsed != null && parsed >= 1 && parsed <= 65535) return parsed;
      return fallback;
    }

    return _buildAccordionCard(
      sectionId: _sectionInternetAccess,
      title: 'Connexion depuis Internet',
      theme: theme,
      scheme: scheme,
      borderColor: borderColor,
      expandedHeaderAction: (_internetAccessEnabled && hasValidPublicUrl)
          ? IconButton(
              tooltip: 'Tester la connexion externe',
              onPressed:
                  _externalProbeRunning ? null : () => _probeExternalCameras(),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              icon: _externalProbeRunning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 20),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _internetAccessEnabled,
            onChanged: _toggleInternetAccess,
            title: const Text('Accès depuis internet'),
            subtitle: Text(
              _internetAccessEnabled
                  ? 'Les URL publiques sont utilisées pour joindre les caméras.'
                  : 'Désactivé : utilisation des URL locales uniquement.',
            ),
          ),
          if (_internetAccessEnabled) ...[
            const SizedBox(height: 8),
            ...camerasForNat.asMap().entries.map((entry) {
              final index = entry.key;
              final cam = entry.value;
              final port = portForKey(cam.key, cam.defaultPort);
              final publicHost = draftSettings.activePublicHost;
              final publicUrl = publicHost.isNotEmpty
                  ? IpResolverClient.buildExternalCameraBaseUrl(
                      publicHost,
                      port: port,
                    )
                  : null;
              return Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : 8),
                child: Container(
                  key: ValueKey('external_cam_test_${cam.key}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: inputFill,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: borderColor),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              cam.name,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              publicUrl ?? 'URL publique non définie',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFamily:
                                    publicUrl != null ? 'monospace' : null,
                                color: publicUrl != null
                                    ? scheme.onSurface
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      _buildConnectionIcon(
                        reachable: publicUrl != null
                            ? _externalReachable[cam.key]
                            : false,
                        loading: _externalProbeRunning && publicUrl != null,
                        tooltip: _externalReachable[cam.key] == true
                            ? 'Joignable depuis Internet'
                            : 'Injoignable depuis Internet',
                      ),
                    ],
                  ),
                ),
              );
            }),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Divider(height: 1, color: borderColor),
            ),
            Text(
              'URL de connexion du domicile',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            RadioGroup<InternetAccessMode>(
              groupValue: _internetAccessMode,
              onChanged: (value) {
                if (value != null) {
                  unawaited(_selectInternetAccessMode(value));
                }
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const RadioListTile<InternetAccessMode>(
                    value: InternetAccessMode.fixedPublicIp,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text('IP fixe'),
                  ),
                  if (_internetAccessMode ==
                      InternetAccessMode.fixedPublicIp) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TextFormField(
                        controller: _fixedPublicIpCtrl,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.done,
                        decoration: InputDecoration(
                          labelText: 'IP publique fixe',
                          hintText: '203.0.113.42',
                          hintStyle: TextStyle(color: hintColor),
                          filled: true,
                          fillColor: inputFill,
                          border: inputBorder,
                          enabledBorder: inputBorder,
                          suffixIcon: _publicIpLoading && fixedIpTrimmed.isEmpty
                              ? const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                )
                              : IconButton(
                                  tooltip: 'Détecter mon IP publique',
                                  icon: const Icon(
                                    Icons.my_location,
                                    size: 18,
                                  ),
                                  onPressed: _publicIpLoading
                                      ? null
                                      : () {
                                          _fixedPublicIpCtrl.clear();
                                          unawaited(
                                            _fetchPublicIpForCurrentMode(
                                              autoSaveWhenValid: true,
                                            ),
                                          );
                                        },
                                ),
                          errorText: fixedIpTrimmed.isNotEmpty &&
                                  !IpResolverClient.isValidIpAddress(
                                    fixedIpTrimmed,
                                  )
                              ? 'Adresse IP invalide'
                              : null,
                        ),
                        onChanged: (_) {
                          setState(() {
                            _internetDirty = true;
                            _internetValidationError = null;
                          });
                          unawaited(_applyInternetConfigIfValid());
                        },
                        onFieldSubmitted: (_) =>
                            unawaited(_applyInternetConfigIfValid()),
                      ),
                    ),
                  ],
                  const RadioListTile<InternetAccessMode>(
                    value: InternetAccessMode.domainName,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text('Nom de domaine'),
                  ),
                  if (_internetAccessMode == InternetAccessMode.domainName) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TextFormField(
                        controller: _domainNameCtrl,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.done,
                        decoration: InputDecoration(
                          labelText: 'Nom de domaine',
                          hintText: 'maison.exemple.fr',
                          hintStyle: TextStyle(color: hintColor),
                          filled: true,
                          fillColor: inputFill,
                          border: inputBorder,
                          enabledBorder: inputBorder,
                          errorText: domainTrimmed.isNotEmpty &&
                                  !IpResolverClient.isValidDomainName(
                                    domainTrimmed,
                                  )
                              ? 'Nom de domaine invalide'
                              : null,
                        ),
                        onChanged: (_) {
                          setState(() {
                            _internetDirty = true;
                            _internetValidationError = null;
                          });
                          unawaited(_applyInternetConfigIfValid());
                        },
                        onFieldSubmitted: (_) =>
                            unawaited(_applyInternetConfigIfValid()),
                      ),
                    ),
                  ],
                  const RadioListTile<InternetAccessMode>(
                    value: InternetAccessMode.dynamicPublicIp,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      'IP dynamique : (mise à jour auto depuis le domicile)',
                    ),
                  ),
                  if (_internetAccessMode ==
                      InternetAccessMode.dynamicPublicIp) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: inputFill,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: borderColor),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _dynamicPublicIp.isNotEmpty
                                      ? 'Dernière IP : $_dynamicPublicIp'
                                      : _publicIpLoading
                                          ? 'Détection de l\'IP publique...'
                                          : 'IP publique non détectée',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontFamily: _dynamicPublicIp.isNotEmpty
                                        ? 'monospace'
                                        : null,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Mise à jour automatiquement dès que le téléphone est sur le réseau du domicile.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('refresh_dynamic_ip_button'),
                            tooltip: _isOnLocalNetwork
                                ? 'Actualiser l\'IP publique'
                                : 'Disponible uniquement sur le réseau local du domicile',
                            onPressed: (_publicIpLoading || !_isOnLocalNetwork)
                                ? null
                                : () => _fetchPublicIpForCurrentMode(
                                      autoSaveWhenValid: true,
                                    ),
                            icon: _publicIpLoading
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.refresh, size: 18),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_publicIpLookupError != null) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _publicIpLookupError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Divider(height: 1, color: borderColor),
            ),
            Text(
              'Configuration de la box ou du routeur',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Veuillez paramétrer les redirections de port suivantes dans votre routeur',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),
            ...camerasForNat.map((cam) {
              final ctrl = _portCtrls.putIfAbsent(
                cam.key,
                () => TextEditingController(text: cam.defaultPort.toString()),
              );
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: inputFill,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: borderColor),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      cam.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Port externe',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 96,
                          child: TextFormField(
                            key: ValueKey('nat_port_${cam.key}'),
                            controller: ctrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.end,
                            maxLength: 5,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: InputDecoration(
                              counterText: '',
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              border: inputBorder,
                              enabledBorder: inputBorder,
                            ),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600,
                            ),
                            onChanged: (_) {
                              setState(() {
                                _internetDirty = true;
                                _internetValidationError = null;
                              });
                              unawaited(_applyInternetConfigIfValid());
                            },
                            onFieldSubmitted: (_) =>
                                unawaited(_applyInternetConfigIfValid()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Port interne',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Text(
                          '80',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Text(
                          'Équipement',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            cam.localIp,
                            textAlign: TextAlign.end,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Protocole',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Text(
                          'TCP',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
            if (_internetValidationError != null) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  _internetValidationError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final appState = ref.watch(openQiaraProvider);
    final isConfigured = appState.connection != ConnectionStatus.unconfigured;
    final secondaryCameras = _secondaryCameras(appState.sensors);

    final secondarySig =
        secondaryCameras.map((c) => '${c.sensorKey}:${c.host ?? ""}').join('|');
    if (secondarySig != _lastSecondarySignature) {
      _lastSecondarySignature = secondarySig;
      _syncPortControllers(_buildDraftSettings(), secondaryCameras);
      if (_localCameraIp.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(_probeLocalCameras());
          if (_internetAccessEnabled &&
              _buildDraftSettings().hasValidPublicUrl) {
            unawaited(_probeExternalCameras());
          }
        });
      }
    }

    ref.listen<AsyncValue<AppSettings>>(settingsProvider, (_, next) {
      final loaded = next.valueOrNull;
      if (loaded == null) return;
      final loadedLocalIp = loaded.knownLocalCameraIp;
      final changed = !_hydrated ||
          _adminPassword != loaded.adminPassword ||
          _backgroundMonitoring != loaded.backgroundMonitoring ||
          _localCameraIp != loadedLocalIp ||
          _internetAccessEnabled != loaded.internetAccessEnabled ||
          _internetAccessMode != loaded.internetAccessMode ||
          _dynamicPublicIp != loaded.dynamicPublicIp ||
          (!_internetDirty &&
              (_fixedPublicIpCtrl.text.trim() != loaded.fixedPublicIp ||
                  _domainNameCtrl.text.trim() != loaded.domainName ||
                  _cameraExternalPorts.length !=
                      loaded.cameraExternalPorts.length ||
                  _cameraExternalPorts.entries.any(
                    (e) => loaded.cameraExternalPorts[e.key] != e.value,
                  )));
      if (changed) {
        final localIpChanged = _localCameraIp != loadedLocalIp;
        final internetChanged =
            _internetAccessEnabled != loaded.internetAccessEnabled ||
                _internetAccessMode != loaded.internetAccessMode ||
                _dynamicPublicIp != loaded.dynamicPublicIp;
        _hydrated = true;
        setState(() {
          _adminPassword = loaded.adminPassword;
          _backgroundMonitoring = loaded.backgroundMonitoring;
          _localCameraIp = loadedLocalIp;
          _internetAccessEnabled = loaded.internetAccessEnabled;
          _internetAccessMode = loaded.internetAccessMode;
          _dynamicPublicIp = loaded.dynamicPublicIp;
          if (!_internetDirty) {
            _fixedPublicIpCtrl.text = loaded.fixedPublicIp;
            _domainNameCtrl.text = loaded.domainName;
            _cameraExternalPorts = Map<String, int>.from(
              loaded.cameraExternalPorts,
            );
          }
        });
        _syncPortControllers(loaded, secondaryCameras, force: true);
        if (localIpChanged &&
            loadedLocalIp.isNotEmpty &&
            !_associationDialogOpen) {
          unawaited(_probeLocalCameras());
        }
        if (internetChanged &&
            loaded.internetAccessEnabled &&
            loaded.hasValidPublicUrl) {
          unawaited(_probeExternalCameras(overrideSettings: loaded));
        }
      }
    });

    ref.listen<SirenConfigState>(
      openQiaraProvider.select((s) => s.sirenConfig),
      (_, next) {
        final hasValues = next.armingDelaySeconds != null ||
            next.pendingDelaySeconds != null ||
            next.wailDurationSeconds != null;
        if (!_sirenHydrated && hasValues) {
          _sirenHydrated = true;
          _armingDelayCtrl.text = next.armingDelaySeconds?.toString() ?? '';
          _pendingDelayCtrl.text = next.pendingDelaySeconds?.toString() ?? '';
          _wailDurationCtrl.text = next.wailDurationSeconds?.toString() ?? '';
        }
      },
    );

    final sirenCfg = appState.sirenConfig;
    final isSirenLocked =
        SirenConfigState.isLockedForAlarmState(appState.alarm?.state);

    final inputFill =
        isDark ? const Color(0xFF12151E) : scheme.surfaceContainerLowest;
    final borderColor =
        isDark ? const Color(0xFF282D3D) : scheme.outlineVariant;
    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: borderColor),
    );
    final buttonBg =
        isDark ? const Color(0xFF151822) : scheme.surfaceContainerLow;
    final buttonBorderColor =
        isDark ? const Color(0xFF2B3143) : scheme.outlineVariant;
    const dangerRed = Color(0xFFE53935);

    ButtonStyle settingsButtonStyle({
      required bool enabled,
      bool danger = false,
      EdgeInsetsGeometry? padding,
    }) {
      return OutlinedButton.styleFrom(
        minimumSize: const Size(0, 46),
        padding: padding,
        backgroundColor: buttonBg,
        foregroundColor: danger ? dangerRed : scheme.onSurface,
        side: BorderSide(
          color: enabled
              ? buttonBorderColor
              : buttonBorderColor.withValues(alpha: 0.4),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      );
    }

    final canUseSystemActions = isConfigured && !_systemBusy;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Réglages',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 16),
        _buildLocalCamerasCard(
          theme: theme,
          scheme: scheme,
          inputFill: inputFill,
          borderColor: borderColor,
          primaryCameraLabel: appState.primaryCameraLabel,
          secondaryCameras: secondaryCameras,
          settingsButtonStyle: settingsButtonStyle,
        ),
        const SizedBox(height: 12),
        _buildInternetAccessCard(
          theme: theme,
          scheme: scheme,
          inputFill: inputFill,
          borderColor: borderColor,
          inputBorder: inputBorder,
          primaryCameraLabel: appState.primaryCameraLabel,
          secondaryCameras: secondaryCameras,
        ),
        const SizedBox(height: 12),
        _buildAccordionCard(
          sectionId: _sectionSiren,
          title: 'Sirène',
          theme: theme,
          scheme: scheme,
          borderColor: borderColor,
          showBusyIndicator: _systemBusy,
          child: Form(
            key: _sirenFormKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _armingDelayCtrl,
                        enabled: canUseSystemActions,
                        keyboardType: TextInputType.number,
                        maxLength: 3,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: InputDecoration(
                          counterText: '',
                          labelText: 'Délai de sortie',
                          helperText: '0 à 255 s',
                          suffixText: 's',
                          filled: true,
                          fillColor: inputFill,
                          border: inputBorder,
                          enabledBorder: inputBorder,
                        ),
                        validator: (v) {
                          final n = int.tryParse(v?.trim() ?? '');
                          if (n == null || n < 0 || n > 255) {
                            return '0 à 255 s';
                          }
                          return null;
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        controller: _pendingDelayCtrl,
                        enabled: canUseSystemActions,
                        keyboardType: TextInputType.number,
                        maxLength: 3,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: InputDecoration(
                          counterText: '',
                          labelText: 'Délai d\'entrée',
                          helperText: '0 à 255 s',
                          suffixText: 's',
                          filled: true,
                          fillColor: inputFill,
                          border: inputBorder,
                          enabledBorder: inputBorder,
                        ),
                        validator: (v) {
                          final n = int.tryParse(v?.trim() ?? '');
                          if (n == null || n < 0 || n > 255) {
                            return '0 à 255 s';
                          }
                          return null;
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _wailDurationCtrl,
                  enabled: canUseSystemActions,
                  keyboardType: TextInputType.number,
                  maxLength: 3,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: InputDecoration(
                    counterText: '',
                    labelText: 'Durée de l\'alarme',
                    helperText: '1 à 510 s (comptée par pas de 2 s)',
                    suffixText: 's',
                    filled: true,
                    fillColor: inputFill,
                    border: inputBorder,
                    enabledBorder: inputBorder,
                  ),
                  validator: (v) {
                    final n = int.tryParse(v?.trim() ?? '');
                    if (n == null || n < 1 || n > 510) {
                      return '1 à 510 s';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: canUseSystemActions ? _saveSirenTimings : null,
                  style: settingsButtonStyle(
                    enabled: canUseSystemActions,
                  ),
                  icon: const Icon(Icons.timer_outlined, size: 18),
                  label: const Text(
                    'Enregistrer les délais',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Divider(height: 1, color: borderColor),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: sirenCfg.delayBeeps,
                  onChanged: (canUseSystemActions &&
                          !isSirenLocked &&
                          !sirenCfg.sirenDisabled)
                      ? _toggleSirenDelayBeeps
                      : null,
                  title: const Text('Bip délais'),
                  subtitle: const Text(
                    'Active les bips pendant les délais d\'entrée et de sortie',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: sirenCfg.sirenDisabled,
                  onChanged: (canUseSystemActions && !isSirenLocked)
                      ? _toggleSirenDisabled
                      : null,
                  title: const Text('Désactiver la sirène'),
                  subtitle: const Text(
                    'Désactive complètement la sirène (bips et alarme)',
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: (canUseSystemActions && !isSirenLocked)
                      ? _testSiren
                      : null,
                  style: settingsButtonStyle(
                    enabled: canUseSystemActions && !isSirenLocked,
                  ),
                  icon: const Icon(Icons.volume_up_outlined),
                  label: const Text(
                    'Tester la sirène',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (isSirenLocked) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Désarmez l\'alarme pour modifier ces options ou tester la sirène.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _buildAccordionCard(
          sectionId: _sectionSystem,
          title: 'Système',
          theme: theme,
          scheme: scheme,
          borderColor: borderColor,
          showBusyIndicator: _systemBusy,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Version d\'openqiarad',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      appState.status?.version ?? '—',
                      textAlign: TextAlign.end,
                      softWrap: true,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _backgroundMonitoring,
                onChanged: _toggleBackgroundMonitoring,
                title: const Text('Exécution en arrière-plan (Android)'),
                subtitle: const Text(
                  'Réception des alarmes même écran verrouillé',
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: appState.autoUpdateEnabled ?? false,
                onChanged: canUseSystemActions ? _toggleAutoUpdate : null,
                title: const Text(
                  'Activer les mises à jour de la caméra',
                ),
                subtitle: Text(
                  appState.sensors.any((s) => s.isSecondaryCamera)
                      ? 'Vérifie toutes les 6 h et installe alarme désarmée. '
                          'Les caméras secondaires suivent automatiquement la version de la caméra principale.'
                      : 'Vérifie toutes les 6 h et installe uniquement alarme désarmée',
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Divider(height: 1, color: borderColor),
              ),
              OutlinedButton.icon(
                onPressed: canUseSystemActions
                    ? () => _toggleHomeKit(appState.homeKitEnabled == true)
                    : null,
                style: settingsButtonStyle(
                  enabled: canUseSystemActions,
                  danger: true,
                ),
                icon: const Icon(Icons.home_outlined),
                label: Text(
                  appState.homeKitEnabled == true
                      ? 'Désactiver HomeKit'
                      : 'Activer HomeKit',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed:
                    canUseSystemActions ? _showChangeAdminPasswordDialog : null,
                style: settingsButtonStyle(
                  enabled: canUseSystemActions,
                  danger: true,
                ),
                icon: const Icon(Icons.lock_reset),
                label: const Text(
                  'Changer le mot de passe admin',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: canUseSystemActions ? _confirmRebootCamera : null,
                style: settingsButtonStyle(
                  enabled: canUseSystemActions,
                  danger: true,
                ),
                icon: const Icon(Icons.restart_alt),
                label: const Text(
                  'Redémarrer la caméra',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class CameraAssociationResult {
  final String adminPassword;
  final String localCameraIp;

  const CameraAssociationResult({
    required this.adminPassword,
    required this.localCameraIp,
  });
}

/// Indique si l'association de la caméra principale doit être lancée
/// automatiquement au démarrage (aucune IP locale configurée).
bool shouldLaunchAssociationOnStartup(AppSettings settings) =>
    !settings.isConfigured;

/// Ouvre la popup simplifiée d'association de la caméra principale
/// (IP locale avec recherche automatique + mot de passe admin).
Future<CameraAssociationResult?> showCameraAssociationDialog(
  BuildContext context, {
  String adminPassword = '',
  String initialLocalIp = '',
}) {
  return showDialog<CameraAssociationResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _AssociatePrimaryCameraDialog(
      adminPassword: adminPassword,
      initialLocalIp: initialLocalIp,
    ),
  );
}

/// Ouvre la boîte de dialogue réutilisable de changement du mot de passe admin.
Future<String?> showChangeAdminPasswordDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (_) => const _ChangeAdminPasswordDialog(),
  );
}

enum _PrimaryAssociationStep {
  localConnection,
  adminPassword,
}

class _AssociatePrimaryCameraDialog extends ConsumerStatefulWidget {
  final String adminPassword;
  final String initialLocalIp;

  const _AssociatePrimaryCameraDialog({
    required this.adminPassword,
    this.initialLocalIp = '',
  });

  @override
  ConsumerState<_AssociatePrimaryCameraDialog> createState() =>
      _AssociatePrimaryCameraDialogState();
}

class _AssociatePrimaryCameraDialogState
    extends ConsumerState<_AssociatePrimaryCameraDialog> {
  static const String _defaultLocalUrl = 'http://openqiara.local';

  late final TextEditingController _localIpCtrl = TextEditingController(
    text: IpResolverClient.extractCleanHost(widget.initialLocalIp),
  );
  final _passwordFormKey = GlobalKey<FormState>();
  final _newAdminPasswordCtrl = TextEditingController();
  final _confirmAdminPasswordCtrl = TextEditingController();
  final _existingAdminPasswordCtrl = TextEditingController();

  _PrimaryAssociationStep _step = _PrimaryAssociationStep.localConnection;
  bool _cancelled = false;

  bool _connectBusy = false;
  String? _connectError;
  String? _localIpValidationError;
  String _validatedLocalCameraIp = '';
  String _validatedLocalCameraUrl = '';

  bool _createPasswordMode = false;
  bool _passwordBusy = false;
  String? _passwordError;
  bool _obscureNewAdminPassword = true;
  bool _obscureConfirmAdminPassword = true;
  bool _obscureExistingAdminPassword = true;

  @override
  void dispose() {
    _cancelled = true;
    _localIpCtrl.dispose();
    _newAdminPasswordCtrl.dispose();
    _confirmAdminPasswordCtrl.dispose();
    _existingAdminPasswordCtrl.dispose();
    super.dispose();
  }

  void _cancelFlow() {
    _cancelled = true;
    Navigator.of(context).pop();
  }

  void _completeAssociation(String password) {
    if (!mounted || _cancelled) return;
    Navigator.of(context).pop(
      CameraAssociationResult(
        adminPassword: password,
        localCameraIp: _validatedLocalCameraIp,
      ),
    );
  }

  Future<void> _checkCameraConnection() async {
    if (_connectBusy) return;

    final rawManualIp = _localIpCtrl.text.trim();
    String targetUrl;
    if (rawManualIp.isEmpty) {
      targetUrl = _defaultLocalUrl;
    } else {
      targetUrl = OpenQiaraClient.normalizeLocalCameraUrl(rawManualIp);
      final uri = Uri.tryParse(targetUrl);
      if (uri == null || uri.host.isEmpty) {
        setState(() {
          _localIpValidationError = 'Adresse IP invalide (ex. 192.168.1.50).';
        });
        return;
      }
    }

    setState(() {
      _connectBusy = true;
      _connectError = null;
      _localIpValidationError = null;
    });

    final knownPassword = widget.adminPassword;

    try {
      final probe = ref.read(localCameraProbeProvider);
      final result = await probe(
        targetUrl,
        adminPassword: knownPassword,
      );
      if (!mounted || _cancelled) return;
      final resolvedLocalIp =
          IpResolverClient.extractCleanHost(result.cameraIp);
      final effectiveIp = resolvedLocalIp.isNotEmpty
          ? resolvedLocalIp
          : IpResolverClient.extractCleanHost(targetUrl);
      if (effectiveIp.isNotEmpty) {
        await ref
            .read(settingsProvider.notifier)
            .saveLocalCameraIp(effectiveIp);
      }
      if (!mounted || _cancelled) return;

      final localUrl = effectiveIp.isNotEmpty
          ? IpResolverClient.buildLocalCameraBaseUrl(effectiveIp)
          : targetUrl;

      _validatedLocalCameraIp = effectiveIp;
      _validatedLocalCameraUrl = localUrl;

      switch (result.authState) {
        case CameraAuthProbeState.authenticated:
          setState(() => _connectBusy = false);
          _completeAssociation(knownPassword);
          return;
        case CameraAuthProbeState.noPasswordRequired:
          setState(() {
            _connectBusy = false;
            _createPasswordMode = true;
            _newAdminPasswordCtrl.clear();
            _confirmAdminPasswordCtrl.clear();
            _passwordError = null;
            _step = _PrimaryAssociationStep.adminPassword;
          });
          return;
        case CameraAuthProbeState.passwordRequired:
          setState(() {
            _connectBusy = false;
            _createPasswordMode = false;
            _existingAdminPasswordCtrl.clear();
            _passwordError = knownPassword.isNotEmpty
                ? 'Le mot de passe enregistré a été refusé par la caméra.'
                : null;
            _step = _PrimaryAssociationStep.adminPassword;
          });
          return;
      }
    } catch (e) {
      if (!mounted || _cancelled) return;
      final details =
          e is DioException ? OpenQiaraClient.formatDioError(e) : e.toString();
      setState(() {
        _connectBusy = false;
        _connectError = targetUrl == _defaultLocalUrl
            ? 'L\'application n\'a pas pu trouver la caméra sur le réseau. '
                'Saisir l\'IP locale de la caméra'
            : 'Impossible de joindre $targetUrl/api/v1/status ($details). '
                'Vérifiez le réseau Wi-Fi et l\'IP locale de la caméra.';
      });
    }
  }

  Future<void> _validateAdminPassword() async {
    if (_passwordBusy) return;
    if (!(_passwordFormKey.currentState?.validate() ?? false)) return;

    setState(() {
      _passwordBusy = true;
      _passwordError = null;
    });

    if (_createPasswordMode) {
      final newPassword = _newAdminPasswordCtrl.text;
      try {
        await ref.read(localCameraSetAdminPasswordProvider)(
          _validatedLocalCameraUrl,
          newPassword,
          currentPassword: '',
        );
        if (!mounted || _cancelled) return;
        setState(() => _passwordBusy = false);
        _completeAssociation(newPassword);
      } catch (e) {
        if (!mounted || _cancelled) return;
        final details = e is DioException
            ? OpenQiaraClient.formatDioError(e)
            : e.toString();
        setState(() {
          _passwordBusy = false;
          _passwordError =
              'Impossible de configurer le mot de passe admin ($details).';
        });
      }
      return;
    }

    final candidatePassword = _existingAdminPasswordCtrl.text;
    try {
      final result = await ref.read(localCameraProbeProvider)(
        _validatedLocalCameraUrl,
        adminPassword: candidatePassword,
      );
      if (!mounted || _cancelled) return;

      if (result.authState == CameraAuthProbeState.passwordRequired) {
        setState(() {
          _passwordBusy = false;
          _passwordError =
              'Mot de passe admin refusé par la caméra. Veuillez réessayer.';
        });
        return;
      }

      setState(() => _passwordBusy = false);
      _completeAssociation(candidatePassword);
    } catch (e) {
      if (!mounted || _cancelled) return;
      final details =
          e is DioException ? OpenQiaraClient.formatDioError(e) : e.toString();
      setState(() {
        _passwordBusy = false;
        _passwordError =
            'Erreur lors de la vérification du mot de passe ($details).';
      });
    }
  }

  Widget _buildLocalConnectionStep(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hintColor = scheme.onSurfaceVariant.withValues(alpha: 0.45);
    const introText =
        'Vérifiez que vous êtes bien connecté au même réseau Wi-Fi que la caméra OpenQiara.\n'
        'Si l\'adresse IP locale de la caméra (192.xxx.xxx.xxx) n\'est pas renseignée, '
        'l\'application essaiera de la rechercher automatiquement';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.wifi, color: scheme.primary, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                introText,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextFormField(
          controller: _localIpCtrl,
          enabled: !_connectBusy,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: 'IP locale de la caméra (optionnel)',
            floatingLabelBehavior: FloatingLabelBehavior.always,
            prefixText: 'http://',
            hintText: '192.168.1.50',
            hintStyle: TextStyle(color: hintColor),
            helperText: 'Exemple : 192.168.1.50',
            errorText: _localIpValidationError,
            errorMaxLines: 4,
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) {
            if (_localIpValidationError != null) {
              setState(() => _localIpValidationError = null);
            }
          },
          onFieldSubmitted: (_) => _checkCameraConnection(),
        ),
        if (_connectError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _connectError!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
              ),
            ),
          ),
        ],
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: _connectBusy ? null : _checkCameraConnection,
          icon: _connectBusy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.wifi_find, size: 18),
          label: Text(
            _connectBusy ? 'Vérification en cours...' : 'Connexion Caméra',
          ),
        ),
      ],
    );
  }

  Widget _buildAdminPasswordStep(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_createPasswordMode) {
      return Form(
        key: _passwordFormKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Nouveau mot de passe de la caméra',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _newAdminPasswordCtrl,
              enabled: !_passwordBusy,
              obscureText: _obscureNewAdminPassword,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: 'Mot de passe admin',
                helperText: '8 caractères minimum',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureNewAdminPassword
                        ? Icons.visibility
                        : Icons.visibility_off,
                  ),
                  onPressed: () => setState(
                    () => _obscureNewAdminPassword = !_obscureNewAdminPassword,
                  ),
                ),
              ),
              validator: (v) {
                if (v == null || v.length < 8) {
                  return 'Minimum 8 caractères requis.';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _confirmAdminPasswordCtrl,
              enabled: !_passwordBusy,
              obscureText: _obscureConfirmAdminPassword,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Confirmation du mot de passe',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureConfirmAdminPassword
                        ? Icons.visibility
                        : Icons.visibility_off,
                  ),
                  onPressed: () => setState(
                    () => _obscureConfirmAdminPassword =
                        !_obscureConfirmAdminPassword,
                  ),
                ),
              ),
              validator: (v) {
                if (v != _newAdminPasswordCtrl.text) {
                  return 'Les mots de passe ne correspondent pas.';
                }
                return null;
              },
              onFieldSubmitted: (_) => _validateAdminPassword(),
            ),
            if (_passwordError != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _passwordError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Form(
      key: _passwordFormKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Saisir le mot de passe admin',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _existingAdminPasswordCtrl,
            enabled: !_passwordBusy,
            obscureText: _obscureExistingAdminPassword,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'Mot de passe admin',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureExistingAdminPassword
                      ? Icons.visibility
                      : Icons.visibility_off,
                ),
                onPressed: () => setState(
                  () => _obscureExistingAdminPassword =
                      !_obscureExistingAdminPassword,
                ),
              ),
            ),
            validator: (v) {
              if (v == null || v.isEmpty) {
                return 'Veuillez saisir le mot de passe admin.';
              }
              return null;
            },
            onFieldSubmitted: (_) => _validateAdminPassword(),
          ),
          if (_passwordError != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _passwordError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return AlertDialog(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Associer la caméra principale'),
          const SizedBox(height: 4),
          Text(
            _step == _PrimaryAssociationStep.localConnection
                ? 'Connexion locale'
                : 'Mot de passe admin',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: switch (_step) {
          _PrimaryAssociationStep.localConnection =>
            _buildLocalConnectionStep(context),
          _PrimaryAssociationStep.adminPassword =>
            _buildAdminPasswordStep(context),
        },
      ),
      actions: switch (_step) {
        _PrimaryAssociationStep.localConnection => [
            TextButton(
              onPressed: _cancelFlow,
              child: const Text('Annuler'),
            ),
          ],
        _PrimaryAssociationStep.adminPassword => [
            TextButton(
              onPressed: _cancelFlow,
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: _passwordBusy ? null : _validateAdminPassword,
              child: _passwordBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Valider'),
            ),
          ],
      },
    );
  }
}

class _ChangeAdminPasswordDialog extends StatefulWidget {
  const _ChangeAdminPasswordDialog();

  @override
  State<_ChangeAdminPasswordDialog> createState() =>
      _ChangeAdminPasswordDialogState();
}

class _ChangeAdminPasswordDialogState
    extends State<_ChangeAdminPasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final _newPassCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _obscureNew = true;
  bool _obscureConfirm = true;

  @override
  void dispose() {
    _newPassCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop(_newPassCtrl.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Changer le mot de passe admin'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _newPassCtrl,
              obscureText: _obscureNew,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Nouveau mot de passe admin',
                helperText: '8 caractères minimum',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureNew ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _obscureNew = !_obscureNew),
                ),
              ),
              validator: (v) {
                if (v == null || v.length < 8) {
                  return 'Minimum 8 caractères requis.';
                }
                return null;
              },
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _confirmCtrl,
              obscureText: _obscureConfirm,
              decoration: InputDecoration(
                labelText: 'Confirmation',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureConfirm ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () =>
                      setState(() => _obscureConfirm = !_obscureConfirm),
                ),
              ),
              validator: (v) {
                if (v != _newPassCtrl.text) {
                  return 'Les mots de passe ne correspondent pas.';
                }
                return null;
              },
              onFieldSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Confirmer'),
        ),
      ],
    );
  }
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Paramètres OpenQiara')),
      body: SettingsForm(onSaved: () => Navigator.of(context).pop()),
    );
  }
}
