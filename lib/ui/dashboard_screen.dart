import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../models/app_settings.dart';
import '../models/openqiara_models.dart';
import '../providers/app_providers.dart';
import '../services/openqiara_client.dart';
import 'fullscreen_camera_screen.dart';
import 'sensor_pairing_screen.dart';
import 'settings_screen.dart';
import 'widgets/alarm_card.dart';
import 'widgets/camera_sensor_card.dart';
import 'widgets/camera_tile_card.dart';
import 'widgets/keypad_codes_card.dart';
import 'widgets/room_group_section.dart';
import 'widgets/sensor_card.dart';

/// Détermine si `media_kit` a décodé et commencé à afficher la première image
/// réelle du flux vidéo (permet d'arrêter immédiatement le compte à rebours
/// dès que la vidéo démarre, sans attendre la fin du décompte).
bool isCameraFirstFrameReady(PlayerState state) {
  if (!state.playing) return false;
  final hasDimensions = (state.width ?? 0) > 0 && (state.height ?? 0) > 0;
  final hasVideoParams =
      (state.videoParams.w ?? 0) > 0 && (state.videoParams.h ?? 0) > 0;
  return hasDimensions || hasVideoParams || state.position > Duration.zero;
}

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen>
    with WidgetsBindingObserver {
  static const String _primaryCameraKey = '__primary__';
  static const String _unassignedRoomId = '__unassigned__';

  late final Player _player;
  late final VideoController _videoController;
  int _selectedTab = 0;
  String? _expandedRoomId;
  bool _allRoomsCollapsed = false;
  String? _expandedCameraId = _primaryCameraKey;
  String _activeVideoCameraId = _primaryCameraKey;
  String? _playingCameraId;
  String? _loadingCameraId;
  bool _playerOpenRequested = false;
  final List<StreamSubscription<dynamic>> _playerSubs = [];
  final Map<String, bool> _secondaryReachable = {};
  final Map<String, bool> _secondaryUpsideDown = {};
  final Set<String> _upsideDownBusyIds = {};
  Timer? _dynamicPublicIpTimer;
  bool _dynamicPublicIpCheckInProgress = false;
  bool _wasPlayingBeforeBackground = false;
  bool _cameraActionInProgress = false;
  bool _primaryCameraUnreachable = false;
  bool _startupAssociationChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _player = Player();
    _videoController = VideoController(_player);
    _playerSubs.addAll([
      _player.stream.error.listen((err) {
        if (!mounted) return;
        if (_playingCameraId != null || _loadingCameraId != null) {
          setState(() {
            _playingCameraId = null;
            _clearCameraLoading();
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur flux : $err')),
        );
      }),
      _player.stream.width.listen((_) => _checkIfFirstFrameReady()),
      _player.stream.height.listen((_) => _checkIfFirstFrameReady()),
      _player.stream.videoParams.listen((_) => _checkIfFirstFrameReady()),
      _player.stream.buffering.listen((_) => _checkIfFirstFrameReady()),
      _player.stream.playing.listen((_) => _checkIfFirstFrameReady()),
      _player.stream.position.listen((_) => _checkIfFirstFrameReady()),
    ]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final loaded = ref.read(settingsProvider).valueOrNull;
      if (loaded != null) {
        _maybeLaunchAssociationOnStartup(loaded);
        _updateDynamicPublicIpSchedule(loaded);
      }
    });
  }

  List<Sensor> _secondaryCameraSensors(List<Sensor> sensors) =>
      sensors.where((s) => s.isSecondaryCamera).toList();

  void _maybeLaunchAssociationOnStartup(AppSettings settings) {
    if (_startupAssociationChecked) return;
    _startupAssociationChecked = true;
    if (!shouldLaunchAssociationOnStartup(settings)) return;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final result = await showCameraAssociationDialog(
        context,
        adminPassword: settings.adminPassword,
        initialLocalIp: settings.knownLocalCameraIp,
      );
      if (result == null || !mounted) return;
      final current = ref.read(settingsProvider).valueOrNull ?? settings;
      await ref.read(settingsProvider.notifier).updateSettings(
            current.copyWith(
              adminPassword: result.adminPassword,
              localCameraIp: result.localCameraIp,
            ),
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Association à la caméra principale terminée.'),
        ),
      );
    });
  }

  @override
  void dispose() {
    for (final sub in _playerSubs) {
      unawaited(sub.cancel());
    }
    _playerSubs.clear();
    _dynamicPublicIpTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _player.dispose();
    super.dispose();
  }

  void _clearCameraLoading() {
    _loadingCameraId = null;
    _playerOpenRequested = false;
  }

  void _checkIfFirstFrameReady() {
    if (!mounted || _loadingCameraId == null || !_playerOpenRequested) {
      return;
    }
    if (isCameraFirstFrameReady(_player.state)) {
      setState(_clearCameraLoading);
    }
  }

  void _updateDynamicPublicIpSchedule(AppSettings settings) {
    if (!settings.usesDynamicPublicIp) {
      _dynamicPublicIpTimer?.cancel();
      _dynamicPublicIpTimer = null;
      return;
    }
    final alreadyScheduled = _dynamicPublicIpTimer != null;
    _dynamicPublicIpTimer ??= Timer.periodic(
      const Duration(minutes: 5),
      (_) => unawaited(_checkDynamicPublicIpIfAtHome()),
    );
    if (!alreadyScheduled) {
      unawaited(_checkDynamicPublicIpIfAtHome());
    }
  }

  Future<void> _checkDynamicPublicIpIfAtHome() async {
    if (_dynamicPublicIpCheckInProgress || !mounted) return;
    final current = ref.read(settingsProvider).valueOrNull;
    if (current == null || !current.usesDynamicPublicIp) {
      _dynamicPublicIpTimer?.cancel();
      _dynamicPublicIpTimer = null;
      return;
    }
    _dynamicPublicIpCheckInProgress = true;
    try {
      await ref.read(settingsProvider.notifier).refreshDynamicPublicIpIfAtHome(
            probe: ref.read(localCameraProbeProvider),
            resolver: ref.read(ipResolverProvider),
          );
    } finally {
      _dynamicPublicIpCheckInProgress = false;
    }
  }

  CameraTileConnectionStatus _primaryConnectionStatus(OpenQiaraState appState) {
    if (appState.connection == ConnectionStatus.unconfigured) {
      return CameraTileConnectionStatus.unconfigured;
    }
    if (appState.connection == ConnectionStatus.reconnecting ||
        (_primaryCameraUnreachable &&
            appState.connection != ConnectionStatus.connected)) {
      return CameraTileConnectionStatus.unreachable;
    }
    return switch (appState.connection) {
      ConnectionStatus.connected => CameraTileConnectionStatus.connected,
      ConnectionStatus.connecting => CameraTileConnectionStatus.connecting,
      ConnectionStatus.paused => CameraTileConnectionStatus.paused,
      ConnectionStatus.reconnecting => CameraTileConnectionStatus.unreachable,
      ConnectionStatus.unconfigured => CameraTileConnectionStatus.unconfigured,
    };
  }

  CameraTileConnectionStatus _secondaryConnectionStatus(
    Sensor cam,
    List<Sensor> secondaryCameras,
    AppSettings? settings,
  ) {
    final effectiveUrl = settings != null
        ? settings.effectiveSecondaryBaseUrl(cam, secondaryCameras)
        : cam.localBaseUrl;
    if (effectiveUrl == null || effectiveUrl.isEmpty) {
      return CameraTileConnectionStatus.unreachable;
    }
    final reachable = _secondaryReachable[cam.sensorKey];
    if (reachable == true) return CameraTileConnectionStatus.connected;
    if (reachable == false) return CameraTileConnectionStatus.unreachable;
    if (cam.reachable == false) return CameraTileConnectionStatus.unreachable;
    return CameraTileConnectionStatus.connecting;
  }

  String get _currentAdminPassword =>
      ref.read(settingsProvider).valueOrNull?.adminPassword ?? '';

  Future<void> _refreshSecondaryReachability() async {
    final cams = _secondaryCameraSensors(ref.read(openQiaraProvider).sensors);
    if (cams.isEmpty) return;
    final settings = ref.read(settingsProvider).valueOrNull;
    final pwd = settings?.adminPassword ?? '';
    final controller = ref.read(secondaryCameraControllerProvider);
    await Future.wait(
      cams.map((cam) async {
        final key = cam.sensorKey;
        final effectiveUrl = settings != null
            ? settings.effectiveSecondaryBaseUrl(cam, cams)
            : cam.localBaseUrl;
        if (effectiveUrl == null || effectiveUrl.isEmpty) {
          if (mounted) setState(() => _secondaryReachable[key] = false);
          return;
        }
        final reachable = await controller.checkReachable(
          cam,
          adminPassword: pwd,
          settings: settings,
          secondaryCameras: cams,
        );
        bool? upsideDown;
        if (reachable) {
          try {
            upsideDown = await controller.fetchUpsideDown(
              cam,
              adminPassword: pwd,
              settings: settings,
              secondaryCameras: cams,
            );
          } catch (_) {}
        }
        if (!mounted) return;
        setState(() {
          _secondaryReachable[key] = reachable;
          if (upsideDown != null) _secondaryUpsideDown[key] = upsideDown;
        });
      }),
    );
  }

  Future<void> _fetchSecondaryUpsideDownIfNeeded(Sensor cam) async {
    final key = cam.sensorKey;
    final settings = ref.read(settingsProvider).valueOrNull;
    final cams = _secondaryCameraSensors(ref.read(openQiaraProvider).sensors);
    final effectiveUrl = settings != null
        ? settings.effectiveSecondaryBaseUrl(cam, cams)
        : cam.localBaseUrl;
    if (effectiveUrl == null ||
        effectiveUrl.isEmpty ||
        _secondaryUpsideDown.containsKey(key)) {
      return;
    }
    try {
      final upsideDown = await ref
          .read(secondaryCameraControllerProvider)
          .fetchUpsideDown(
            cam,
            adminPassword: _currentAdminPassword,
            settings: settings,
            secondaryCameras: cams,
          );
      if (!mounted) return;
      setState(() {
        _secondaryUpsideDown[key] = upsideDown;
        _secondaryReachable[key] = true;
      });
    } catch (_) {}
  }

  Future<void> _togglePrimaryUpsideDown(bool nextValue) async {
    if (_upsideDownBusyIds.contains(_primaryCameraKey)) return;
    setState(() => _upsideDownBusyIds.add(_primaryCameraKey));
    try {
      await ref.read(openQiaraProvider.notifier).setCameraUpsideDown(nextValue);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextValue
                ? 'Image de la caméra principale retournée (180°).'
                : 'Orientation normale de la caméra principale rétablie.',
          ),
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(OpenQiaraClient.formatDioError(e))),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur : $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _upsideDownBusyIds.remove(_primaryCameraKey));
      }
    }
  }

  Future<void> _toggleSecondaryUpsideDown(Sensor cam, bool nextValue) async {
    final key = cam.sensorKey;
    final settings = ref.read(settingsProvider).valueOrNull;
    final cams = _secondaryCameraSensors(ref.read(openQiaraProvider).sensors);
    final effectiveUrl = settings != null
        ? settings.effectiveSecondaryBaseUrl(cam, cams)
        : cam.localBaseUrl;
    if (_upsideDownBusyIds.contains(key) ||
        effectiveUrl == null ||
        effectiveUrl.isEmpty) {
      return;
    }
    setState(() => _upsideDownBusyIds.add(key));
    try {
      final actual = await ref
          .read(secondaryCameraControllerProvider)
          .setUpsideDown(
            cam,
            nextValue,
            adminPassword: _currentAdminPassword,
            settings: settings,
            secondaryCameras: cams,
          );
      if (!mounted) return;
      setState(() {
        _secondaryUpsideDown[key] = actual;
        _secondaryReachable[key] = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            actual
                ? 'Image de « ${cam.label} » retournée (180°).'
                : 'Orientation normale de « ${cam.label} » rétablie.',
          ),
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      if (e.response?.statusCode == 404) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Le retournement d\'image n\'est pas pris en charge sur cette caméra satellite.',
            ),
          ),
        );
      } else {
        setState(() => _secondaryReachable[key] = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(OpenQiaraClient.formatDioError(e))),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _secondaryReachable[key] = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur : $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _upsideDownBusyIds.remove(key));
      }
    }
  }

  Future<void> _toggleSecondaryNightAllowed(Sensor cam, bool allowed) async {
    await ref
        .read(openQiaraProvider.notifier)
        .updateSensor(cam.id, nightAllowed: allowed);
  }

  Future<void> _deleteSecondarySensor(Sensor cam) async {
    final key = cam.sensorKey;
    if (_activeVideoCameraId == key ||
        _playingCameraId == key ||
        _loadingCameraId == key ||
        _expandedCameraId == key) {
      await _player.stop();
      _playingCameraId = null;
      if (_loadingCameraId == key) {
        _clearCameraLoading();
      }
      if (mounted) {
        setState(() {
          if (_expandedCameraId == key) _expandedCameraId = _primaryCameraKey;
          if (_activeVideoCameraId == key) {
            _activeVideoCameraId = _primaryCameraKey;
          }
        });
      }
    }
    _secondaryReachable.remove(key);
    _secondaryUpsideDown.remove(key);
    _upsideDownBusyIds.remove(key);
    await ref.read(openQiaraProvider.notifier).deleteSensor(cam.id);
  }

  Future<void> _toggleCameraExpanded(String cameraKey) async {
    if (_cameraActionInProgress) return;

    if (_expandedCameraId == cameraKey) {
      if (_playingCameraId == cameraKey) {
        if (cameraKey == _primaryCameraKey) {
          await _stopCamera();
        } else {
          final cam = _secondaryCameraSensors(
            ref.read(openQiaraProvider).sensors,
          ).where((c) => c.sensorKey == cameraKey).firstOrNull;
          if (cam != null) {
            await _stopSecondaryCamera(cam);
          } else {
            await _player.stop();
            _playingCameraId = null;
          }
        }
      }
      if (mounted) {
        setState(() => _expandedCameraId = null);
      }
      return;
    }

    if (_playingCameraId != null && _playingCameraId != cameraKey) {
      setState(() => _cameraActionInProgress = true);
      try {
        await _stopOtherCameraIfPlaying(cameraKey);
      } finally {
        if (mounted) setState(() => _cameraActionInProgress = false);
      }
    }
    if (!mounted) return;
    setState(() {
      _expandedCameraId = cameraKey;
      _activeVideoCameraId = cameraKey;
    });
    if (cameraKey != _primaryCameraKey) {
      final cam = _secondaryCameraSensors(
        ref.read(openQiaraProvider).sensors,
      ).where((c) => c.sensorKey == cameraKey).firstOrNull;
      if (cam != null) {
        unawaited(_fetchSecondaryUpsideDownIfNeeded(cam));
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final notifier = ref.read(openQiaraProvider.notifier);
    final keepSseInBackground = Platform.isAndroid &&
        (ref.read(settingsProvider).valueOrNull?.backgroundMonitoring ?? true);

    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        if (_player.state.playing) {
          _wasPlayingBeforeBackground = true;
          _player.pause();
        }
        if (!keepSseInBackground) {
          notifier.pauseForBackground();
        }
        break;

      case AppLifecycleState.resumed:
        if (!keepSseInBackground) {
          notifier.resumeFromBackground();
        } else {
          final conn = ref.read(openQiaraProvider).connection;
          if (conn == ConnectionStatus.paused ||
              conn == ConnectionStatus.reconnecting) {
            notifier.forceReconnect();
          } else if (conn == ConnectionStatus.connected) {
            notifier.refreshSensors();
            notifier.refreshAlarmConfig();
          }
        }
        if (_wasPlayingBeforeBackground) {
          _wasPlayingBeforeBackground = false;
          _player.play();
        }
        unawaited(_checkDynamicPublicIpIfAtHome());
        break;

      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _stopOtherCameraIfPlaying(String nextCameraKey) async {
    final previousId = _playingCameraId;
    if (previousId == null || previousId == nextCameraKey) return;

    _wasPlayingBeforeBackground = false;
    await _player.stop();
    _playingCameraId = null;
    if (_loadingCameraId == previousId) {
      _clearCameraLoading();
    }

    if (previousId == _primaryCameraKey) {
      final appState = ref.read(openQiaraProvider);
      if (appState.camera.shouldCloseShutterOnStop(appState.alarm?.state)) {
        await ref.read(openQiaraProvider.notifier).setShutter(open: false);
      }
      return;
    }

    final prevCam = _secondaryCameraSensors(
      ref.read(openQiaraProvider).sensors,
    ).where((c) => c.sensorKey == previousId).firstOrNull;
    if (prevCam != null) {
      await _closeSecondaryShutterIfAllowed(prevCam);
    }
  }

  Future<void> _closeSecondaryShutterIfAllowed(Sensor cam) async {
    final appState = ref.read(openQiaraProvider);
    if (!appState.camera.shouldCloseShutterOnStop(appState.alarm?.state)) {
      return;
    }
    try {
      await ref
          .read(openQiaraProvider.notifier)
          .setShutter(open: false, sensorId: cam.id);
    } catch (_) {}
  }

  /// Action Lire (caméra principale) : ouvre le cache, relance HLS et lit le flux.
  Future<void> _playCamera() async {
    if (_cameraActionInProgress) return;
    final settings = ref.read(settingsProvider).valueOrNull;
    final fallbackUrl = ref.read(openQiaraProvider).effectiveStreamUrl;
    if (settings == null || !settings.isConfigured) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Configurez la caméra OpenQiara dans Réglages.'),
          ),
        );
      }
      return;
    }
    if (fallbackUrl == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Adresse du serveur non encore résolue.'),
          ),
        );
      }
      return;
    }

    setState(() {
      _cameraActionInProgress = true;
      _loadingCameraId = _primaryCameraKey;
      _playerOpenRequested = false;
    });

    try {
      await _stopOtherCameraIfPlaying(_primaryCameraKey);
      if (!mounted) return;
      if (_activeVideoCameraId != _primaryCameraKey) {
        setState(() => _activeVideoCameraId = _primaryCameraKey);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }

      final hlsUrl =
          await ref.read(openQiaraProvider.notifier).startCameraStream();

      if (!mounted) return;
      if (hlsUrl == null) {
        setState(() {
          _primaryCameraUnreachable = true;
          _clearCameraLoading();
        });
        return;
      }
      setState(() => _primaryCameraUnreachable = false);

      final headers = OpenQiaraClient.buildAuthHeaders(settings.adminPassword);
      await _player.open(
        Media(hlsUrl, httpHeaders: headers.isEmpty ? null : headers),
      );
      if (mounted) {
        setState(() {
          _playingCameraId = _primaryCameraKey;
          _playerOpenRequested = true;
        });
        _checkIfFirstFrameReady();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _primaryCameraUnreachable = true;
          _clearCameraLoading();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Échec lecteur : $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _cameraActionInProgress = false);
    }
  }

  /// Action Stop (caméra principale) : arrête le flux HLS et ferme le cache
  /// si l'alarme est désarmée, ou armée nuit avec shutter_follows == "away".
  Future<void> _stopCamera() async {
    if (_cameraActionInProgress) return;
    setState(() => _cameraActionInProgress = true);

    try {
      _wasPlayingBeforeBackground = false;
      if (_activeVideoCameraId == _primaryCameraKey ||
          _playingCameraId == _primaryCameraKey ||
          _loadingCameraId == _primaryCameraKey) {
        await _player.stop();
        if (_playingCameraId == _primaryCameraKey) {
          _playingCameraId = null;
        }
        if (_loadingCameraId == _primaryCameraKey) {
          _clearCameraLoading();
        }
      }

      final appState = ref.read(openQiaraProvider);
      final shouldCloseShutter =
          appState.camera.shouldCloseShutterOnStop(appState.alarm?.state);

      if (shouldCloseShutter) {
        await ref.read(openQiaraProvider.notifier).setShutter(open: false);
      }
    } finally {
      if (mounted) setState(() => _cameraActionInProgress = false);
    }
  }

  /// Action Lire (caméra secondaire satellite) : vérifie la connectivité sur
  /// son URL effective (publique si accès Internet activé, sinon locale), ouvre
  /// le clapet via le hub (`POST /api/v1/commands/shutter` avec `sensor_id`),
  /// puis lit directement `<baseUrl>/stream/index.m3u8` avec le mot de passe admin.
  Future<void> _playSecondaryCamera(Sensor cam) async {
    final key = cam.sensorKey;
    final settings = ref.read(settingsProvider).valueOrNull;
    final cams = _secondaryCameraSensors(ref.read(openQiaraProvider).sensors);
    final baseUrl = settings != null
        ? settings.effectiveSecondaryBaseUrl(cam, cams)
        : cam.localBaseUrl;
    if (_cameraActionInProgress || baseUrl == null || baseUrl.isEmpty) return;
    setState(() {
      _cameraActionInProgress = true;
      _loadingCameraId = key;
      _playerOpenRequested = false;
    });

    try {
      await _stopOtherCameraIfPlaying(key);
      if (!mounted) return;
      if (_activeVideoCameraId != key) {
        setState(() => _activeVideoCameraId = key);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }

      final pwd = _currentAdminPassword;
      final probeRes = await ref.read(localCameraProbeProvider)(
        baseUrl,
        adminPassword: pwd,
      );
      if (!mounted) return;
      if (probeRes.authState == CameraAuthProbeState.passwordRequired) {
        setState(() {
          _secondaryReachable[key] = false;
          _clearCameraLoading();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Authentification refusée par « ${cam.label} ». '
              'Si vous venez de changer le mot de passe admin, patientez jusqu\'à 1 minute.',
            ),
          ),
        );
        return;
      }

      // Ouvre le clapet de la caméra satellite via le hub (ordre radio DomusRF)
      final shutterOpened = await ref
          .read(openQiaraProvider.notifier)
          .setShutter(open: true, sensorId: cam.id);
      if (!mounted) return;
      if (!shutterOpened) {
        setState(_clearCameraLoading);
        final msg = ref.read(openQiaraProvider).lastMessage;
        if (msg != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(msg)),
          );
        }
        return;
      }

      final hlsUrl = ref.read(secondaryCameraControllerProvider).streamUrlFor(
            cam,
            settings: settings,
            secondaryCameras: cams,
          );
      setState(() => _secondaryReachable[key] = true);

      final headers = OpenQiaraClient.buildAuthHeaders(pwd);
      await _player.open(
        Media(hlsUrl, httpHeaders: headers.isEmpty ? null : headers),
      );
      if (mounted) {
        setState(() {
          _playingCameraId = key;
          _playerOpenRequested = true;
        });
        _checkIfFirstFrameReady();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _secondaryReachable[key] = false;
          _clearCameraLoading();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Échec lecture « ${cam.label} » : $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _cameraActionInProgress = false);
    }
  }

  /// Action Stop (caméra secondaire satellite) : arrête le flux HLS et ferme le
  /// cache objectif via le hub (`POST /api/v1/commands/shutter` avec `sensor_id`).
  Future<void> _stopSecondaryCamera(Sensor cam) async {
    final key = cam.sensorKey;
    if (_cameraActionInProgress) return;
    setState(() => _cameraActionInProgress = true);

    try {
      _wasPlayingBeforeBackground = false;
      if (_activeVideoCameraId == key ||
          _playingCameraId == key ||
          _loadingCameraId == key) {
        await _player.stop();
        if (_playingCameraId == key) {
          _playingCameraId = null;
        }
        if (_loadingCameraId == key) {
          _clearCameraLoading();
        }
      }

      await _closeSecondaryShutterIfAllowed(cam);
    } finally {
      if (mounted) setState(() => _cameraActionInProgress = false);
    }
  }

  void _openFullscreen({String title = 'Caméra principale'}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FullscreenCameraScreen(
          controller: _videoController,
          title: title,
        ),
      ),
    );
  }

  void _openPairing() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SensorPairingScreen()),
    );
  }

  Future<void> _addRoom() async {
    final name = await showAddRoomDialog(context);
    if (name == null || name.isEmpty || !mounted) return;
    final created = await ref.read(settingsProvider.notifier).addRoom(name);
    if (!mounted) return;
    setState(() {
      _expandedRoomId = created.id;
      _allRoomsCollapsed = false;
    });

    final allRooms = ref.read(settingsProvider).valueOrNull?.rooms ?? const [];
    final sensors = ref.read(openQiaraProvider).nonMainSensors;
    await _editRoomSensors(
      created,
      allRooms,
      sensors,
      cancelLabel: 'Plus tard',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Pièce « $name » ajoutée.')));
  }

  Future<void> _editRoomSensors(
    RoomGroup room,
    List<RoomGroup> allRooms,
    List<Sensor> sensors, {
    String cancelLabel = 'Annuler',
  }) async {
    String? otherRoomNameFor(String sensorKey) {
      for (final other in allRooms) {
        if (other.id != room.id && other.sensorKeys.contains(sensorKey)) {
          return other.name;
        }
      }
      return null;
    }

    final primaryLabel = ref.read(openQiaraProvider).primaryCameraLabel;
    final options = <RoomSensorOption>[
      RoomSensorOption(
        key: RoomGroup.primaryCameraSensorKey,
        label: primaryLabel,
        typeLabel: 'Caméra principale',
        otherRoomName: otherRoomNameFor(RoomGroup.primaryCameraSensorKey),
      ),
      ...sensors.map(
        (s) => RoomSensorOption(
          key: s.sensorKey,
          label: s.label,
          typeLabel: s.typeLabel,
          otherRoomName: otherRoomNameFor(s.sensorKey),
        ),
      ),
    ];

    final validKeys = options.map((o) => o.key).toSet();
    final initialSelected = room.sensorKeys.where(validKeys.contains).toList();

    final selected = await showRoomSensorsDialog(
      context,
      roomName: room.name,
      options: options,
      initiallySelected: initialSelected,
      cancelLabel: cancelLabel,
    );
    if (selected == null || !mounted) return;
    await ref
        .read(settingsProvider.notifier)
        .assignSensorsToRoom(room.id, selected);
  }

  Future<void> _deleteRoom(RoomGroup room) async {
    final confirmed = await showDeleteRoomDialog(
      context,
      roomName: room.name,
    );
    if (!confirmed || !mounted) return;
    await ref.read(settingsProvider.notifier).deleteRoom(room.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Pièce « ${room.name} » supprimée.')),
      );
  }

  Future<void> _moveRoom(RoomGroup room, {required int delta}) async {
    await ref.read(settingsProvider.notifier).moveRoom(room.id, delta: delta);
  }

  void _toggleRoomExpanded(String roomId, String? currentExpandedId) {
    setState(() {
      if (currentExpandedId == roomId) {
        _expandedRoomId = null;
        _allRoomsCollapsed = true;
      } else {
        _expandedRoomId = roomId;
        _allRoomsCollapsed = false;
      }
    });
  }

  Widget _buildPrimaryCameraSensorTile(
    OpenQiaraState appState,
    OpenQiaraNotifier notifier,
    bool isConfigured,
  ) {
    final mainCam = appState.mainCameraSensor;
    final localIp = ref.watch(
      settingsProvider.select((async) => async.valueOrNull?.knownLocalCameraIp),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: CameraSensorCard(
        title: appState.primaryCameraLabel,
        subtitle: 'Caméra principale',
        camera: appState.camera,
        detectionLabel: mainCam?.cameraDetectionLabel,
        isAlert: mainCam?.isCameraAlertState,
        reachable: mainCam?.reachable,
        air: mainCam?.air,
        health: mainCam?.health,
        version: appState.status?.version,
        host: (localIp != null && localIp.isNotEmpty) ? localIp : null,
        detect: mainCam?.detect ?? const [],
        nightAllowed: mainCam?.nightAllowed ?? false,
        instant: mainCam?.instant,
        onUpdateDetect: (!isConfigured || mainCam == null)
            ? null
            : (next) => notifier.updateSensor(mainCam.id, detect: next),
        onToggleInstant: (!isConfigured || mainCam == null)
            ? null
            : (value) => notifier.updateSensor(mainCam.id, instant: value),
        onToggleNightAllowed: (!isConfigured || mainCam == null)
            ? null
            : notifier.setCameraNightAllowed,
        onRename: (!isConfigured || mainCam == null)
            ? null
            : (newLabel) => notifier.updateSensor(mainCam.id, label: newLabel),
      ),
    );
  }

  Widget _buildSensorTile(
    Sensor s,
    OpenQiaraNotifier notifier,
    bool isConfigured,
  ) {
    if (s.isSecondaryCamera) {
      final secondaryCameraState = CameraSensorState(
        motion: s.isCameraAlertState,
        shutterOpen: s.shutterOpen,
        shutterFollows: 'all',
        rememberedNightAllowed: s.nightAllowed,
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: CameraSensorCard(
          key: ValueKey('sensor_cam_${s.id}'),
          title: s.label,
          subtitle: 'Caméra secondaire',
          detectionLabel: s.cameraDetectionLabel,
          isAlert: s.isCameraAlertState,
          reachable: s.reachable,
          air: s.air,
          health: s.health,
          version: s.version,
          host: s.host,
          detect: s.detect,
          nightAllowed: s.nightAllowed,
          instant: s.instant,
          camera: secondaryCameraState,
          onUpdateDetect: !isConfigured
              ? null
              : (next) => notifier.updateSensor(s.id, detect: next),
          onToggleInstant: !isConfigured
              ? null
              : (value) => notifier.updateSensor(s.id, instant: value),
          onToggleNightAllowed: !isConfigured
              ? null
              : (allowed) => _toggleSecondaryNightAllowed(s, allowed),
          onRename: !isConfigured
              ? null
              : (newLabel) => notifier.updateSensor(s.id, label: newLabel),
          onDelete: !isConfigured ? null : () => _deleteSecondarySensor(s),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SensorCard(
        sensor: s,
        onToggleNightAllowed: (value) =>
            notifier.updateSensor(s.id, nightAllowed: value),
        onToggleInstant: (value) =>
            notifier.updateSensor(s.id, instant: value),
        onRename: (newLabel) => notifier.updateSensor(s.id, label: newLabel),
        onDelete: () => notifier.deleteSensor(s.id),
        onTestSiren:
            s.type.toUpperCase() == 'SRN' ? notifier.testSiren : null,
      ),
    );
  }

  Widget _buildHomeTab(OpenQiaraState appState, OpenQiaraNotifier notifier) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isConfigured = appState.connection != ConnectionStatus.unconfigured;
    final nonMainSensors = appState.nonMainSensors;
    final rooms = ref.watch(
      settingsProvider.select((async) => async.valueOrNull?.rooms ?? const []),
    );

    final assignedKeys = <String>{
      for (final room in rooms) ...room.sensorKeys,
    };
    final sensorByKey = {
      for (final s in nonMainSensors) s.sensorKey: s,
    };

    final unassignedTiles = <Widget>[
      if (!assignedKeys.contains(RoomGroup.primaryCameraSensorKey))
        _buildPrimaryCameraSensorTile(appState, notifier, isConfigured),
      ...nonMainSensors
          .where((s) => !assignedKeys.contains(s.sensorKey))
          .map((s) => _buildSensorTile(s, notifier, isConfigured)),
    ];

    final visibleRoomIds = <String>[
      if (unassignedTiles.isNotEmpty) _unassignedRoomId,
      ...rooms.map((r) => r.id),
    ];
    final String? effectiveExpandedRoomId = _allRoomsCollapsed
        ? null
        : (_expandedRoomId != null && visibleRoomIds.contains(_expandedRoomId)
            ? _expandedRoomId
            : visibleRoomIds.firstOrNull);

    return RefreshIndicator(
      onRefresh: () => Future.wait([
        notifier.refreshSensors(),
        notifier.refreshAlarmConfig(),
      ]),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          if (!isConfigured && appState.lastMessage != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                appState.lastMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          AlarmCard(
            alarm: appState.alarm,
            commandInProgress: appState.commandInProgress,
            onCommand: notifier.sendAlarmCommand,
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Text(
                'Mes capteurs',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF191C26)
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF282D3D)
                        : scheme.outlineVariant,
                  ),
                ),
                child: Text(
                  '${nonMainSensors.length + 1}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              PopupMenuButton<HomeAddMenuAction>(
                key: const ValueKey('home_add_menu_button'),
                tooltip: 'Ajouter un capteur ou une pièce',
                onSelected: (action) {
                  switch (action) {
                    case HomeAddMenuAction.addSensor:
                      _openPairing();
                      break;
                    case HomeAddMenuAction.addRoom:
                      unawaited(_addRoom());
                      break;
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem<HomeAddMenuAction>(
                    value: HomeAddMenuAction.addSensor,
                    child: Row(
                      children: [
                        Icon(Icons.sensors, size: 18),
                        SizedBox(width: 10),
                        Text('Ajouter un capteur'),
                      ],
                    ),
                  ),
                  PopupMenuItem<HomeAddMenuAction>(
                    value: HomeAddMenuAction.addRoom,
                    child: Row(
                      children: [
                        Icon(Icons.meeting_room_outlined, size: 18),
                        SizedBox(width: 10),
                        Text('Ajouter une pièce'),
                      ],
                    ),
                  ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, size: 18, color: scheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Ajouter',
                        style: TextStyle(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (unassignedTiles.isNotEmpty)
            RoomGroupSection(
              room: const RoomGroup(
                id: _unassignedRoomId,
                name: 'Non localisé',
              ),
              readOnly: true,
              expanded: effectiveExpandedRoomId == _unassignedRoomId,
              onToggleExpand: () => _toggleRoomExpanded(
                _unassignedRoomId,
                effectiveExpandedRoomId,
              ),
              children: unassignedTiles,
            ),
          ...List.generate(rooms.length, (index) {
            final room = rooms[index];
            final roomTiles = <Widget>[];
            for (final key in room.sensorKeys) {
              if (key == RoomGroup.primaryCameraSensorKey) {
                roomTiles.add(
                  _buildPrimaryCameraSensorTile(
                    appState,
                    notifier,
                    isConfigured,
                  ),
                );
              } else {
                final s = sensorByKey[key];
                if (s != null) {
                  roomTiles.add(_buildSensorTile(s, notifier, isConfigured));
                }
              }
            }
            final roomEnv = resolveFirstRoomCameraEnvironment(
              room.sensorKeys,
              mainCamera: appState.mainCameraSensor,
              sensorByKey: sensorByKey,
            );
            return RoomGroupSection(
              room: room,
              expanded: effectiveExpandedRoomId == room.id,
              onToggleExpand: () => _toggleRoomExpanded(
                room.id,
                effectiveExpandedRoomId,
              ),
              canMoveUp: index > 0,
              canMoveDown: index < rooms.length - 1,
              onMoveUp: () => unawaited(_moveRoom(room, delta: -1)),
              onMoveDown: () => unawaited(_moveRoom(room, delta: 1)),
              onEditSensors: () =>
                  unawaited(_editRoomSensors(room, rooms, nonMainSensors)),
              onDelete: () => unawaited(_deleteRoom(room)),
              cameraEnvironment: roomEnv,
              children: roomTiles,
            );
          }),
        ],
      ),
    );
  }

  Widget _buildAlarmTab(OpenQiaraState appState, OpenQiaraNotifier notifier) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        AlarmCard(
          alarm: appState.alarm,
          commandInProgress: appState.commandInProgress,
          onCommand: notifier.sendAlarmCommand,
        ),
        const SizedBox(height: 16),
        const KeypadCodesCard(),
      ],
    );
  }

  Widget _buildCameraTab(
    OpenQiaraState appState,
    OpenQiaraNotifier notifier,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final keepsShutterOpenOnStop = appState.alarm != null &&
        !appState.camera.shouldCloseShutterOnStop(appState.alarm?.state);
    final secondaryCameras = _secondaryCameraSensors(appState.sensors);
    final totalCameras = 1 + secondaryCameras.length;

    return RefreshIndicator(
      onRefresh: () => Future.wait([
        notifier.refreshSensors().then((_) => _refreshSecondaryReachability()),
        notifier.refreshStatus(),
        notifier.refreshCameraConfig(),
      ]),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Row(
            children: [
              Text(
                'Mes caméras',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF191C26)
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF282D3D)
                        : scheme.outlineVariant,
                  ),
                ),
                child: Text(
                  '$totalCameras',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          CameraTileCard(
            cameraKey: _primaryCameraKey,
            name: appState.primaryCameraLabel,
            connectionStatus: _primaryConnectionStatus(appState),
            expanded: _expandedCameraId == _primaryCameraKey,
            onToggleExpand: () =>
                unawaited(_toggleCameraExpanded(_primaryCameraKey)),
            activeVideoController:
                _activeVideoCameraId == _primaryCameraKey
                    ? _videoController
                    : null,
            isPlaying: _playingCameraId == _primaryCameraKey,
            isLoadingStream: _loadingCameraId == _primaryCameraKey,
            countdownSeconds: 3,
            actionInProgress: _cameraActionInProgress,
            upsideDown: appState.cameraUpsideDown ?? false,
            upsideDownBusy: _upsideDownBusyIds.contains(_primaryCameraKey),
            onToggleUpsideDown:
                appState.connection == ConnectionStatus.unconfigured
                    ? null
                    : _togglePrimaryUpsideDown,
            onPlay: _playCamera,
            onStop: _stopCamera,
            onFullscreen: () =>
                _openFullscreen(title: appState.primaryCameraLabel),
            footerHint: keepsShutterOpenOnStop
                ? 'Le cache objectif restera ouvert lors de l\'arrêt du flux.'
                : null,
          ),
          ...secondaryCameras.map((cam) {
            final key = cam.sensorKey;
            final currentSettings = ref.watch(settingsProvider).valueOrNull;
            final effectiveUrl = currentSettings != null
                ? currentSettings.effectiveSecondaryBaseUrl(
                    cam,
                    secondaryCameras,
                  )
                : cam.localBaseUrl;
            final hasUrl = effectiveUrl != null && effectiveUrl.isNotEmpty;
            return Padding(
              padding: const EdgeInsets.only(top: 10),
              child: CameraTileCard(
                key: ValueKey('cam_tile_$key'),
                cameraKey: key,
                name: cam.label,
                connectionStatus: _secondaryConnectionStatus(
                  cam,
                  secondaryCameras,
                  currentSettings,
                ),
                expanded: _expandedCameraId == key,
                onToggleExpand: () => unawaited(_toggleCameraExpanded(key)),
                activeVideoController:
                    _activeVideoCameraId == key ? _videoController : null,
                isPlaying: _playingCameraId == key,
                isLoadingStream: _loadingCameraId == key,
                countdownSeconds: 3,
                actionInProgress: _cameraActionInProgress,
                upsideDown: _secondaryUpsideDown[key] ?? false,
                upsideDownBusy: _upsideDownBusyIds.contains(key),
                onToggleUpsideDown: hasUrl
                    ? (value) => _toggleSecondaryUpsideDown(cam, value)
                    : null,
                onPlay: hasUrl ? () => _playSecondaryCamera(cam) : null,
                onStop: hasUrl ? () => _stopSecondaryCamera(cam) : null,
                onFullscreen: () => _openFullscreen(title: cam.label),
                footerHint: !hasUrl
                    ? 'Adresse IP locale en attente d\'annonce sur le réseau.'
                    : (keepsShutterOpenOnStop
                        ? 'Le cache objectif restera ouvert lors de l\'arrêt du flux.'
                        : null),
              ),
            );
          }),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<AppSettings>>(settingsProvider, (_, next) {
      final loaded = next.valueOrNull;
      if (loaded != null) {
        _maybeLaunchAssociationOnStartup(loaded);
        _updateDynamicPublicIpSchedule(loaded);
      }
    });

    final appState = ref.watch(openQiaraProvider);
    final notifier = ref.read(openQiaraProvider.notifier);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'OpenQiara',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            color: isDark
                ? const Color(0xFF222634)
                : theme.colorScheme.outlineVariant,
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Reconnecter la caméra principale',
            icon: Icon(
              appState.connection == ConnectionStatus.connected
                  ? Icons.wifi
                  : Icons.wifi_off,
              color: appState.connection == ConnectionStatus.connected
                  ? Colors.green
                  : Colors.orange,
            ),
            onPressed: notifier.forceReconnect,
          ),
        ],
      ),
      body: IndexedStack(
        index: _selectedTab,
        children: [
          _buildHomeTab(appState, notifier),
          _buildAlarmTab(appState, notifier),
          _buildCameraTab(appState, notifier),
          const SettingsForm(),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: isDark
                  ? const Color(0xFF222634)
                  : theme.colorScheme.outlineVariant,
            ),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _selectedTab,
          onDestinationSelected: (idx) {
            setState(() => _selectedTab = idx);
            if (idx == 2) {
              unawaited(_refreshSecondaryReachability());
              unawaited(notifier.refreshCameraConfig());
            }
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Accueil',
            ),
            NavigationDestination(
              icon: Icon(Icons.verified_user_outlined),
              selectedIcon: Icon(Icons.verified_user),
              label: 'Alarme',
            ),
            NavigationDestination(
              icon: Icon(Icons.videocam_outlined),
              selectedIcon: Icon(Icons.videocam),
              label: 'Caméras',
            ),
            NavigationDestination(
              icon: Icon(Icons.tune),
              selectedIcon: Icon(Icons.tune),
              label: 'Réglages',
            ),
          ],
        ),
      ),
    );
  }
}
