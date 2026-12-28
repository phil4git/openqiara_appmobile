import 'package:material_ui/material_ui.dart';
import '../../models/app_settings.dart';
import '../../models/openqiara_models.dart';

/// Mesures environnementales d'une pièce :
/// - [air] provient de la première caméra affichée dans la pièce ([hasCamera]) ;
/// - [temperature] provient du premier capteur de la pièce qui remonte une
///   température (caméra ou capteur radio PIR/DWS/SRN/KPD).
class RoomCameraEnvironment {
  final bool hasCamera;
  final int? temperature;
  final CameraAirQuality? air;

  const RoomCameraEnvironment({
    this.hasCamera = true,
    this.temperature,
    this.air,
  });

  bool get showTemperature => temperature != null;
  bool get showAir => hasCamera;
}

/// Retourne les mesures environnementales d'une pièce à partir de
/// [orderedSensorKeys] (ordre d'affichage des capteurs de la pièce) :
/// - Qualité de l'air / Particules : issues de la première caméra présente ;
/// - Température : issue du premier capteur (caméra ou capteur radio) qui
///   remonte une température.
/// Retourne `null` si aucune caméra ET aucun capteur remontant la température
/// ne sont associés à la pièce.
RoomCameraEnvironment? resolveFirstRoomCameraEnvironment(
  List<String> orderedSensorKeys, {
  required Sensor? mainCamera,
  required Map<String, Sensor> sensorByKey,
}) {
  bool hasCamera = false;
  CameraAirQuality? firstCameraAir;
  int? firstTemperature;

  for (final key in orderedSensorKeys) {
    final Sensor? sensor = key == RoomGroup.primaryCameraSensorKey
        ? mainCamera
        : sensorByKey[key];
    final isCamera = key == RoomGroup.primaryCameraSensorKey ||
        (sensor != null && sensor.isCamera);

    if (isCamera && !hasCamera) {
      hasCamera = true;
      firstCameraAir = sensor?.air;
    }
    if (firstTemperature == null && sensor?.temperature != null) {
      firstTemperature = sensor!.temperature;
    }
  }

  if (!hasCamera && firstTemperature == null) {
    return null;
  }

  return RoomCameraEnvironment(
    hasCamera: hasCamera,
    temperature: firstTemperature,
    air: firstCameraAir,
  );
}

/// Actions du sous-menu du bouton « Ajouter » dans l'onglet Accueil.
enum HomeAddMenuAction {
  addSensor,
  addRoom,
}

/// Option sélectionnable dans la boîte de dialogue d'affectation des capteurs d'une pièce.
class RoomSensorOption {
  final String key;
  final String label;
  final String typeLabel;
  final String? otherRoomName;

  const RoomSensorOption({
    required this.key,
    required this.label,
    required this.typeLabel,
    this.otherRoomName,
  });
}

/// Boîte de dialogue pour créer une nouvelle pièce vide.
Future<String?> showAddRoomDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (_) => const _AddRoomDialog(),
  );
}

/// Boîte de dialogue de confirmation avant la suppression d'une pièce.
Future<bool> showDeleteRoomDialog(
  BuildContext context, {
  required String roomName,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Supprimer la pièce ?'),
      content: Text(
        'Voulez-vous vraiment supprimer la pièce « $roomName » ?\n\n'
        'Les capteurs associés ne seront pas supprimés et apparaîtront '
        'parmi les capteurs non associés.',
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
  return confirmed == true;
}

class _AddRoomDialog extends StatefulWidget {
  const _AddRoomDialog();

  @override
  State<_AddRoomDialog> createState() => _AddRoomDialogState();
}

class _AddRoomDialogState extends State<_AddRoomDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop(_nameCtrl.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ajouter une pièce'),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _nameCtrl,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: 'Nom de la pièce',
            hintText: 'Ex. Séjour, Salon, Cuisine',
            border: OutlineInputBorder(),
          ),
          validator: (v) {
            if (v == null || v.trim().isEmpty) {
              return 'Veuillez saisir un nom de pièce.';
            }
            return null;
          },
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Ajouter'),
        ),
      ],
    );
  }
}

/// Boîte de dialogue de sélection et d'ordonnancement des capteurs (y compris
/// la caméra principale et les capteurs d'autres pièces) à associer à une pièce.
/// Les capteurs sélectionnés apparaissent dynamiquement en premier avec des
/// flèches haut/bas permettant d'en modifier l'ordre d'affichage.
Future<List<String>?> showRoomSensorsDialog(
  BuildContext context, {
  required String roomName,
  required List<RoomSensorOption> options,
  required List<String> initiallySelected,
  String cancelLabel = 'Annuler',
}) {
  return showDialog<List<String>>(
    context: context,
    builder: (_) => _RoomSensorsDialog(
      roomName: roomName,
      options: options,
      initiallySelected: initiallySelected,
      cancelLabel: cancelLabel,
    ),
  );
}

class _RoomSensorsDialog extends StatefulWidget {
  final String roomName;
  final List<RoomSensorOption> options;
  final List<String> initiallySelected;
  final String cancelLabel;

  const _RoomSensorsDialog({
    required this.roomName,
    required this.options,
    required this.initiallySelected,
    this.cancelLabel = 'Annuler',
  });

  @override
  State<_RoomSensorsDialog> createState() => _RoomSensorsDialogState();
}

class _RoomSensorsDialogState extends State<_RoomSensorsDialog> {
  late final List<String> _selectedOrder = _initSelectedOrder();

  List<String> _initSelectedOrder() {
    final validKeys = widget.options.map((o) => o.key).toSet();
    final ordered = <String>[];
    for (final key in widget.initiallySelected) {
      if (validKeys.contains(key) && !ordered.contains(key)) {
        ordered.add(key);
      }
    }
    return ordered;
  }

  void _toggleSelection(String key, bool checked) {
    setState(() {
      if (checked) {
        if (!_selectedOrder.contains(key)) {
          _selectedOrder.add(key);
        }
      } else {
        _selectedOrder.remove(key);
      }
    });
  }

  void _moveSelected(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _selectedOrder.length) return;
    setState(() {
      final moved = _selectedOrder.removeAt(index);
      _selectedOrder.insert(target, moved);
    });
  }

  String? _subtitleFor(RoomSensorOption opt) {
    if (opt.otherRoomName != null) {
      return '${opt.typeLabel} • Actuellement dans : ${opt.otherRoomName}';
    }
    return opt.typeLabel != opt.label ? opt.typeLabel : null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final optionByKey = {for (final opt in widget.options) opt.key: opt};
    final selectedSet = _selectedOrder.toSet();
    final selectedOptions = _selectedOrder
        .map((k) => optionByKey[k])
        .whereType<RoomSensorOption>()
        .toList();
    final unselectedOptions =
        widget.options.where((o) => !selectedSet.contains(o.key)).toList();

    return AlertDialog(
      title: Text('Capteurs — ${widget.roomName}'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (selectedOptions.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    'Associés à la pièce',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ...List.generate(selectedOptions.length, (index) {
                  final opt = selectedOptions[index];
                  final subtitleText = _subtitleFor(opt);
                  final canUp = index > 0;
                  final canDown = index < selectedOptions.length - 1;
                  return InkWell(
                    key: ValueKey('room_sensor_selected_${opt.key}'),
                    onTap: () => _toggleSelection(opt.key, false),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Checkbox(
                            value: true,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onChanged: (v) =>
                                _toggleSelection(opt.key, v == true),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  opt.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (subtitleText != null)
                                  Text(
                                    subtitleText,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: opt.otherRoomName != null
                                          ? scheme.primary
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: ValueKey('room_sensor_up_${opt.key}'),
                            tooltip: 'Monter le capteur',
                            icon: const Icon(Icons.arrow_upward, size: 16),
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              minimumSize: const Size(26, 26),
                              padding: EdgeInsets.zero,
                            ),
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            onPressed:
                                canUp ? () => _moveSelected(index, -1) : null,
                          ),
                          IconButton(
                            key: ValueKey('room_sensor_down_${opt.key}'),
                            tooltip: 'Descendre le capteur',
                            icon: const Icon(Icons.arrow_downward, size: 16),
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              minimumSize: const Size(26, 26),
                              padding: EdgeInsets.zero,
                            ),
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            onPressed:
                                canDown ? () => _moveSelected(index, 1) : null,
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
              if (selectedOptions.isNotEmpty && unselectedOptions.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Divider(height: 1),
                ),
              if (unselectedOptions.isNotEmpty) ...[
                if (selectedOptions.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      'Autres capteurs',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ...unselectedOptions.map((opt) {
                  final subtitleText = _subtitleFor(opt);
                  return InkWell(
                    key: ValueKey('room_sensor_unselected_${opt.key}'),
                    onTap: () => _toggleSelection(opt.key, true),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Checkbox(
                            value: false,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onChanged: (v) =>
                                _toggleSelection(opt.key, v == true),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  opt.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium,
                                ),
                                if (subtitleText != null)
                                  Text(
                                    subtitleText,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: opt.otherRoomName != null
                                          ? scheme.primary
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(List<String>.from(_selectedOrder)),
          child: const Text('Valider'),
        ),
      ],
    );
  }
}

/// Section visuelle d'une pièce dans l'onglet Accueil :
/// en-tête sur une ligne (nom, flèches haut/bas, Capteurs, Supprimer) + tuiles capteurs.
/// Lorsque [readOnly] est vrai (ex. pièce « Non localisé »), seuls le nom et
/// les tuiles sont affichés (aucune action de modification/suppression/ordre).
class RoomGroupSection extends StatelessWidget {
  final RoomGroup room;
  final bool readOnly;
  final bool expanded;
  final VoidCallback? onToggleExpand;
  final bool canMoveUp;
  final bool canMoveDown;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onEditSensors;
  final VoidCallback? onDelete;
  final RoomCameraEnvironment? cameraEnvironment;
  final List<Widget> children;

  const RoomGroupSection({
    super.key,
    required this.room,
    this.readOnly = false,
    this.expanded = true,
    this.onToggleExpand,
    this.canMoveUp = false,
    this.canMoveDown = false,
    this.onMoveUp,
    this.onMoveDown,
    this.onEditSensors,
    this.onDelete,
    this.cameraEnvironment,
    required this.children,
  });

  Color _airQualityColor(String? quality, ColorScheme scheme) {
    switch (quality?.toLowerCase()) {
      case 'excellent':
      case 'good':
        return Colors.green;
      case 'moderate':
        return Colors.orange;
      case 'poor':
      case 'unhealthy':
        return scheme.error;
      default:
        return scheme.onSurfaceVariant;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final borderColor =
        isDark ? const Color(0xFF282D3D) : scheme.outlineVariant;
    final bgColor = isDark
        ? const Color(0xFF141822)
        : scheme.surfaceContainerLowest;

    final effectiveEnvironment = readOnly ? null : cameraEnvironment;

    return Container(
      key: ValueKey('room_group_${room.id}'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('room_header_${room.id}'),
            onTap: onToggleExpand,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      room.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (!readOnly) ...[
                    IconButton(
                      key: ValueKey('room_up_${room.id}'),
                      tooltip: 'Monter la pièce',
                      icon: const Icon(Icons.arrow_upward, size: 16),
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        minimumSize: const Size(26, 26),
                        padding: EdgeInsets.zero,
                      ),
                      constraints:
                          const BoxConstraints(minWidth: 26, minHeight: 26),
                      onPressed: canMoveUp ? onMoveUp : null,
                    ),
                    IconButton(
                      key: ValueKey('room_down_${room.id}'),
                      tooltip: 'Descendre la pièce',
                      icon: const Icon(Icons.arrow_downward, size: 16),
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        minimumSize: const Size(26, 26),
                        padding: EdgeInsets.zero,
                      ),
                      constraints:
                          const BoxConstraints(minWidth: 26, minHeight: 26),
                      onPressed: canMoveDown ? onMoveDown : null,
                    ),
                    TextButton(
                      key: ValueKey('room_sensors_${room.id}'),
                      onPressed: onEditSensors,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('Capteurs'),
                    ),
                    TextButton(
                      key: ValueKey('room_delete_${room.id}'),
                      onPressed: onDelete,
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.error,
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('Supprimer'),
                    ),
                  ],
                  if (onToggleExpand != null) ...[
                    const SizedBox(width: 2),
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: 6),
            if (effectiveEnvironment != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: RoomEnvironmentCard(
                  key: ValueKey('room_env_${room.id}'),
                  environment: effectiveEnvironment,
                  backgroundColor: bgColor,
                  airColor: _airQualityColor(
                    effectiveEnvironment.air?.quality,
                    scheme,
                  ),
                ),
              ),
            if (children.isEmpty && effectiveEnvironment == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
                child: Text(
                  'Aucun capteur associé à cette pièce.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              )
            else
              ...children,
          ],
        ],
      ),
    );
  }
}

/// Tuile environnementale au format d'une tuile capteur, affichée en premier
/// dans une tuile pièce lorsqu'au moins une caméra y est associée.
class RoomEnvironmentCard extends StatelessWidget {
  final RoomCameraEnvironment environment;
  final Color airColor;
  final Color? backgroundColor;

  const RoomEnvironmentCard({
    super.key,
    required this.environment,
    required this.airColor,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = backgroundColor ??
        (isDark ? const Color(0xFF141822) : scheme.surfaceContainerLowest);
    final iconBoxBg =
        isDark ? const Color(0xFF12151E) : scheme.surfaceContainerHighest;
    final pillBg =
        isDark ? const Color(0xFF10131C) : scheme.surfaceContainerHighest;

    final tempText = environment.temperature != null
        ? '${environment.temperature} °C'
        : '—';
    final airText =
        environment.air != null ? environment.air!.qualityLabel : '—';

    Widget buildValuePill(String value, {Color? color}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: pillBg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          value,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: color ?? scheme.onSurface,
          ),
        ),
      );
    }

    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w600,
      color: scheme.onSurfaceVariant,
    );

    final showBoth = environment.showTemperature && environment.showAir;

    return Card(
      color: cardBg,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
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
              child: const Icon(
                Icons.eco_outlined,
                size: 22,
                color: Colors.green,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: constraints.maxWidth,
                      ),
                      child: Row(
                        mainAxisAlignment: showBoth
                            ? MainAxisAlignment.spaceEvenly
                            : MainAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (environment.showTemperature)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Température', style: labelStyle),
                                const SizedBox(width: 6),
                                buildValuePill(tempText),
                              ],
                            ),
                          if (showBoth) const SizedBox(width: 12),
                          if (environment.showAir)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Qualité de l\'air', style: labelStyle),
                                const SizedBox(width: 6),
                                buildValuePill(
                                  airText,
                                  color: environment.air != null
                                      ? airColor
                                      : null,
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
