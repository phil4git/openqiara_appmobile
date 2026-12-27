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
  final Future<void> Function(bool allowed)? onToggleNightAllowed;
  final Future<void> Function(bool manual)? onToggleManualShutter;
  final Future<void> Function()? onOpenShutter;
  final Future<void> Function()? onCloseShutter;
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
    required this.onToggleNightAllowed,
    this.onToggleManualShutter,
    this.onOpenShutter,
    this.onCloseShutter,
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

    final canEditNight =
        !_busy && widget.onToggleNightAllowed != null && !cam.isManualShutter;
    final canEditManual = !_busy && widget.onToggleManualShutter != null;
    final canManualOpen =
        !_busy && cam.isManualShutter && widget.onOpenShutter != null;
    final canManualClose =
        !_busy && cam.isManualShutter && widget.onCloseShutter != null;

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
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: iconBoxBg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      cam.shutterOpen == false
                          ? Icons.videocam_off_outlined
                          : Icons.videocam_outlined,
                      size: 22,
                      color: scheme.onSurfaceVariant,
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
                  const SizedBox(height: 8),
                  _CameraOptionCheckbox(
                    value: cam.nightAllowed,
                    title: 'Autoriser en mode nuit',
                    subtitle: 'Ne déclenche pas l\'alarme en mode nuit',
                    enabled: canEditNight,
                    onChanged: (next) =>
                        _runAction(() => widget.onToggleNightAllowed!(next)),
                  ),
                  const SizedBox(height: 6),
                  _CameraOptionCheckbox(
                    value: cam.isManualShutter,
                    title: 'Mode manuel du cache objectif',
                    subtitle: 'Le cache ne suit plus automatiquement l\'alarme',
                    enabled: canEditManual,
                    onChanged: (next) =>
                        _runAction(() => widget.onToggleManualShutter!(next)),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: canManualOpen
                            ? () => _runAction(widget.onOpenShutter!)
                            : null,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          backgroundColor: buttonBg,
                          foregroundColor: scheme.primary,
                          side: BorderSide(
                            color: canManualOpen
                                ? buttonBorderColor
                                : buttonBorderColor.withValues(alpha: 0.4),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          'Ouvrir',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      OutlinedButton(
                        onPressed: canManualClose
                            ? () => _runAction(widget.onCloseShutter!)
                            : null,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          backgroundColor: buttonBg,
                          foregroundColor: scheme.primary,
                          side: BorderSide(
                            color: canManualClose
                                ? buttonBorderColor
                                : buttonBorderColor.withValues(alpha: 0.4),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          'Fermer',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (widget.onRename != null)
                        OutlinedButton(
                          onPressed: _busy ? null : _showRenameDialog,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 40),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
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
                            padding: const EdgeInsets.symmetric(horizontal: 14),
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
