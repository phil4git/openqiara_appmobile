import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/openqiara_models.dart';
import '../../services/openqiara_client.dart';

class CameraSensorCard extends StatefulWidget {
  final CameraSensorState camera;
  final String title;
  final String subtitle;
  final String? detectionLabel;
  final bool? isAlert;
  final bool? reachable;
  final CameraAirQuality? air;
  final CameraHealth? health;
  final String? version;
  final String? host;
  final List<String> detect;
  final bool? nightAllowed;
  final bool? instant;
  final Future<void> Function(bool allowed)? onToggleNightAllowed;
  final Future<void> Function(List<String> detect)? onUpdateDetect;
  final Future<void> Function(bool instant)? onToggleInstant;
  final Future<void> Function(String newLabel)? onRename;
  final Future<void> Function()? onDelete;

  const CameraSensorCard({
    super.key,
    required this.camera,
    this.title = 'Caméra',
    this.subtitle = 'Détecteur de mouvement',
    this.detectionLabel,
    this.isAlert,
    this.reachable,
    this.air,
    this.health,
    this.version,
    this.host,
    this.detect = const [],
    this.nightAllowed,
    this.instant,
    required this.onToggleNightAllowed,
    this.onUpdateDetect,
    this.onToggleInstant,
    this.onRename,
    this.onDelete,
  });

  @override
  State<CameraSensorCard> createState() => _CameraSensorCardState();
}

class _CameraSensorCardState extends State<CameraSensorCard> {
  bool _expanded = false;
  bool _busy = false;

  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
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
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showRenameDialog() async {
    final onRename = widget.onRename;
    if (onRename == null) return;
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _RenameCameraSensorDialog(initialLabel: widget.title),
    );
    if (result == null || result.isEmpty || result == widget.title) return;
    await _runAction(() => onRename(result));
  }

  Future<void> _showDeleteDialog() async {
    final onDelete = widget.onDelete;
    if (onDelete == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Supprimer la caméra ?'),
        content: Text(
          'Voulez-vous vraiment retirer « ${widget.title} » de la centrale OpenQiara ?',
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
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _runAction(onDelete);
  }

  String _formatBootedAt(String raw) {
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}/${two(dt.month)}/${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Future<void> _showCameraInfoDialog() async {
    final air = widget.air;
    final health = widget.health;
    final version = widget.version?.trim();
    final host = widget.host?.trim();
    final hasVersionOrHost =
        (version != null && version.isNotEmpty) ||
        (host != null && host.isNotEmpty);
    final hasTelemetry = air != null || health != null;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final scheme = theme.colorScheme;

        Widget buildRow(String label, String value) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    value,
                    textAlign: TextAlign.end,
                    softWrap: true,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        Widget buildSectionTitle(String title) {
          return Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          );
        }

        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.videocam_outlined, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.title,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (hasVersionOrHost) ...[
                  if (version != null && version.isNotEmpty)
                    buildRow('Version', version),
                  if (host != null && host.isNotEmpty)
                    buildRow('Adresse locale', host),
                ],
                if (air != null) ...[
                  buildSectionTitle('Qualité de l\'air'),
                  buildRow('Niveau', air.qualityLabel),
                  buildRow('eCO₂', '${air.eco2} ppm'),
                  buildRow('TVOC', '${air.tvoc} ppb'),
                ],
                if (health != null) ...[
                  buildSectionTitle('Santé'),
                  if (health.cpuTemp != null)
                    buildRow('CPU', '${health.cpuTemp} °C'),
                  if (health.memoryMb != null)
                    buildRow('RAM disponible', '${health.memoryMb} Mo'),
                  if (health.dataUsed != null)
                    buildRow('Stockage /data', '${health.dataUsed} %'),
                  if (health.mediaUsed != null)
                    buildRow('Stockage /media', '${health.mediaUsed} %'),
                  if (health.bootedAt != null)
                    buildRow(
                      'Dernier démarrage',
                      _formatBootedAt(health.bootedAt!),
                    ),
                ],
                if (!hasTelemetry)
                  Padding(
                    padding: EdgeInsets.only(top: hasVersionOrHost ? 10 : 0),
                    child: Text(
                      'Aucune donnée de qualité de l\'air ou de santé remontée pour le moment.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Fermer'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.camera;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final iconBoxBg =
        isDark ? const Color(0xFF12151E) : scheme.surfaceContainerHighest;
    final pillBg =
        isDark ? const Color(0xFF10131C) : scheme.surfaceContainerHighest;
    final dividerColor =
        isDark ? const Color(0xFF282D3D) : scheme.outlineVariant;
    final buttonBg = isDark ? const Color(0xFF151822) : null;
    final buttonBorderColor =
        isDark ? const Color(0xFF2B3143) : scheme.outlineVariant;

    final effectiveDetectionLabel = widget.detectionLabel ?? cam.motionLabel;
    final effectiveAlert = widget.isAlert ?? (cam.motion == true);
    final isUnreachable = widget.reachable == false;

    final detectHuman = widget.detect.contains('human');
    final detectPet = widget.detect.contains('pet');
    final hasDetection = detectHuman || detectPet;
    final effectiveNightAllowed = widget.nightAllowed ?? cam.nightAllowed;

    final canEditNight = !_busy && widget.onToggleNightAllowed != null;
    final canEditDetect = !_busy && widget.onUpdateDetect != null;
    final canEditInstant = !_busy && widget.onToggleInstant != null;

    Future<void> toggleDetectKind(String kind, bool enabled) {
      final next = [...widget.detect];
      if (enabled) {
        if (!next.contains(kind)) next.add(kind);
      } else {
        next.remove(kind);
      }
      return _runAction(() => widget.onUpdateDetect!(next));
    }

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Tooltip(
                    message: 'Informations de la caméra',
                    child: Material(
                      color: iconBoxBg,
                      borderRadius: BorderRadius.circular(10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const ValueKey('camera_info_logo_button'),
                        onTap: _showCameraInfoDialog,
                        child: SizedBox(
                          width: 42,
                          height: 42,
                          child: Icon(
                            cam.shutterOpen == false
                                ? Icons.videocam_off_outlined
                                : Icons.videocam_outlined,
                            size: 22,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.subtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          effectiveDetectionLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: effectiveAlert
                                ? Colors.orangeAccent
                                : scheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          cam.shutterLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      if (isUnreachable) ...[
                        const SizedBox(height: 4),
                        const Text(
                          'Injoignable',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFF27474),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(height: 1, color: dividerColor),
                  const SizedBox(height: 6),
                  _CameraOptionCheckbox(
                    value: detectHuman,
                    title: 'Détection des personnes',
                    subtitle:
                        'Déclenche l\'alarme si une personne est détectée',
                    enabled: canEditDetect,
                    onChanged: (next) => toggleDetectKind('human', next),
                  ),
                  _CameraOptionCheckbox(
                    value: detectPet,
                    title: 'Détection des animaux',
                    subtitle:
                        'Déclenche l\'alarme si un animal est détecté',
                    enabled: canEditDetect,
                    onChanged: (next) => toggleDetectKind('pet', next),
                  ),
                  if (hasDetection) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Divider(
                        key: const ValueKey('camera_detect_alarm_divider'),
                        height: 1,
                        color: dividerColor,
                      ),
                    ),
                    if (widget.onToggleInstant != null) ...[
                      _CameraOptionCheckbox(
                        value: widget.instant == true,
                        title: 'Déclenchement instantané',
                        subtitle: 'Déclenche l\'alarme sans délai d\'entrée',
                        enabled: canEditInstant,
                        onChanged: (next) =>
                            _runAction(() => widget.onToggleInstant!(next)),
                      ),
                      const SizedBox(height: 4),
                    ],
                    _CameraOptionCheckbox(
                      value: effectiveNightAllowed,
                      title: 'Autoriser en mode nuit',
                      subtitle: 'Ne déclenche pas l\'alarme en mode nuit',
                      enabled: canEditNight,
                      onChanged: (next) =>
                          _runAction(() => widget.onToggleNightAllowed!(next)),
                    ),
                  ],
                  if (widget.onRename != null || widget.onDelete != null) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        if (widget.onRename != null)
                          OutlinedButton(
                            onPressed: _busy ? null : _showRenameDialog,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 40),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              backgroundColor: buttonBg,
                              foregroundColor: scheme.primary,
                              side: BorderSide(color: buttonBorderColor),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: const Text(
                              'Renommer',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        if (widget.onDelete != null)
                          OutlinedButton(
                            onPressed: _busy ? null : _showDeleteDialog,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 40),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              backgroundColor: buttonBg,
                              foregroundColor: isDark
                                  ? const Color(0xFFF27474)
                                  : scheme.error,
                              side: BorderSide(color: buttonBorderColor),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: const Text(
                              'Supprimer',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RenameCameraSensorDialog extends StatefulWidget {
  final String initialLabel;

  const _RenameCameraSensorDialog({required this.initialLabel});

  @override
  State<_RenameCameraSensorDialog> createState() =>
      _RenameCameraSensorDialogState();
}

class _RenameCameraSensorDialogState extends State<_RenameCameraSensorDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialLabel);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Renommer la caméra'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'Nom de la caméra',
          hintText: 'Ex. Salon',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (val) => Navigator.of(context).pop(val.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}

class _CameraOptionCheckbox extends StatelessWidget {
  final bool value;
  final String title;
  final String subtitle;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  const _CameraOptionCheckbox({
    required this.value,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: value,
      onChanged: enabled ? onChanged : null,
      title: Text(title),
      subtitle: Text(subtitle),
    );
  }
}
