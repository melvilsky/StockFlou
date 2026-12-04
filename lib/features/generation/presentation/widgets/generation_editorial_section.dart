import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/services/geocoding_service.dart';
import '../../../../core/services/metadata_service.dart';
import '../../../../core/state/editorial_state_provider.dart';
import '../../../../core/state/files_provider.dart';
import '../../../../core/state/settings_provider.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/design_tokens.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/single_click_area.dart';
import '../../../../models/app_file.dart';
import '../../domain/metadata_generation_operation.dart';
import 'generation_widgets.dart';

/// Заголовок группы в инспекторе. В ней две разные метки, не только Editorial.
const contentTypeGroupTitle = 'Тип контента';

/// Происхождение файла. Это не кнопка генерации метаданных.
const aiProvenanceLabel = 'Создано ИИ';

const editorialContentLabel = 'Эдиториал';

const aiProvenanceCaption =
    'Создано ИИ — происхождение файла, а не генерация названия и ключей.';

const aiProvenanceTooltip =
    'Метка происхождения: материал создан ИИ. Генерация названия и ключей её не ставит.';

const editorialContentTooltip =
    'Редакционный материал: событие, новость или известная личность.';

const aiProvenanceSemanticsLabel = 'Создано ИИ, происхождение файла';

const editorialSemanticsLabel = 'Эдиториал, тип материала';

const _toggleShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
};

/// Editorial metadata section: toggle pills + city / country / date fields.
/// Reads and writes editorial state via [editorialStateProvider].
class GenerationEditorialSection extends ConsumerStatefulWidget {
  final bool isMulti;
  final Set<String> selectedPaths;
  final AppFile? selectedExistingFile;
  final String? selectedLocalInspectorPath;
  final VoidCallback? onChanged;

  const GenerationEditorialSection({
    super.key,
    required this.isMulti,
    required this.selectedPaths,
    this.selectedExistingFile,
    this.selectedLocalInspectorPath,
    this.onChanged,
  });

  @override
  ConsumerState<GenerationEditorialSection> createState() =>
      _GenerationEditorialSectionState();
}

class _GenerationEditorialSectionState
    extends ConsumerState<GenerationEditorialSection> {
  // Text controllers kept local because RawAutocomplete needs them,
  // but they sync with the provider on every change.
  final _cityController = TextEditingController();
  final _countryController = TextEditingController();
  final _cityFocusNode = FocusNode();
  final _countryFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    // Sync text controllers from provider on first build
    final state = ref.read(editorialStateProvider);
    _cityController.text = state.city;
    _countryController.text = state.country;
  }

  @override
  void didUpdateWidget(GenerationEditorialSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // When selected file changes, sync text controllers from provider
    final newFile = widget.selectedExistingFile;
    final oldFile = oldWidget.selectedExistingFile;
    if (newFile?.id != oldFile?.id) {
      final state = ref.read(editorialStateProvider);
      _cityController.text = state.city;
      _countryController.text = state.country;
    }
  }

  @override
  void dispose() {
    _cityController.dispose();
    _countryController.dispose();
    _cityFocusNode.dispose();
    _countryFocusNode.dispose();
    super.dispose();
  }

  Future<void> _pickShootDate(EditorialStateNotifier notifier) async {
    final current = ref.read(editorialStateProvider).date;
    final today = DateTime.now();
    final last = DateTime(today.year, today.month, today.day);
    final first = DateTime(1970);
    var initial = current ?? last;
    if (initial.isAfter(last)) initial = last;
    if (initial.isBefore(first)) initial = first;

    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      helpText: 'Дата съёмки',
      cancelText: 'Отмена',
      confirmText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    final date = DateTime(picked.year, picked.month, picked.day);
    notifier.setDate(date);
    await _batchUpdate(date: date);
  }

  /// Update editorial fields on DB files or insert local files as new DB entries.
  Future<void> _batchUpdate({
    bool? isEditorial,
    String? city,
    String? country,
    DateTime? date,
  }) async {
    widget.onChanged?.call();
    final allFiles = ref.read(filesProvider).value ?? [];
    for (final path in widget.selectedPaths) {
      final idx = allFiles.indexWhere((f) => f.path == path);

      if (idx == -1) {
        // File does not exist in DB yet, create it preserving any disk metadata
        final shouldBeEditorial = isEditorial ?? false;
        final newTags = shouldBeEditorial ? [AppTags.editorial] : <String>[];
        String? diskTitle;
        String? diskDesc;
        String? diskKeywords;
        if (File(path).existsSync()) {
          final read = await MetadataService.readMetadata(filePath: path);
          if (read.success) {
            diskTitle = read.title;
            diskDesc = read.description;
            if (read.keywords.isNotEmpty) {
              diskKeywords = read.keywords.join(', ');
            }
          }
        }

        final newFile = AppFile(
          id: const Uuid().v4(),
          path: path,
          filename: path.split(Platform.pathSeparator).last,
          metadataTitle: diskTitle,
          metadataDescription: diskDesc,
          metadataKeywords: diskKeywords,
          isEditorial: shouldBeEditorial,
          editorialCity: city,
          editorialCountry: country,
          editorialDate: date?.millisecondsSinceEpoch,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          tags: newTags,
        );
        await ref.read(filesProvider.notifier).addFile(newFile);
      } else {
        // File already in DB, update it
        final f = allFiles[idx];
        final newTags = List<String>.from(f.tags);
        final shouldBeEditorial = isEditorial ?? f.isEditorial;
        if (shouldBeEditorial && !newTags.contains(AppTags.editorial)) {
          newTags.add(AppTags.editorial);
        } else if (!shouldBeEditorial) {
          newTags.remove(AppTags.editorial);
        }
        final updated = f.copyWith(
          isEditorial: isEditorial ?? f.isEditorial,
          editorialCity: city ?? f.editorialCity,
          editorialCountry: country ?? f.editorialCountry,
          editorialDate:
              date != null ? date.millisecondsSinceEpoch : f.editorialDate,
          tags: newTags,
        );
        await ref.read(filesProvider.notifier).updateFile(updated);
      }
    }
  }

  Future<void> _updateAITag(bool isAI) async {
    widget.onChanged?.call();
    final allFiles = ref.read(filesProvider).value ?? [];
    for (final path in widget.selectedPaths) {
      final idx = allFiles.indexWhere((f) => f.path == path);
      if (idx == -1) {
        // File does not exist in DB yet, create it preserving any disk metadata
        final newTags = isAI ? [AppTags.aiGenerated] : <String>[];
        String? diskTitle;
        String? diskDesc;
        String? diskKeywords;
        if (File(path).existsSync()) {
          final read = await MetadataService.readMetadata(filePath: path);
          if (read.success) {
            diskTitle = read.title;
            diskDesc = read.description;
            if (read.keywords.isNotEmpty) {
              diskKeywords = read.keywords.join(', ');
            }
          }
        }
        final newFile = AppFile(
          id: const Uuid().v4(),
          path: path,
          filename: path.split(Platform.pathSeparator).last,
          metadataTitle: diskTitle,
          metadataDescription: diskDesc,
          metadataKeywords: diskKeywords,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          tags: newTags,
        );
        await ref.read(filesProvider.notifier).addFile(newFile);
      } else {
        // File exists, update it
        final f = allFiles[idx];
        final updated =
            isAI
                ? f.withTag(AppTags.aiGenerated)
                : f.withoutTag(AppTags.aiGenerated);
        await ref.read(filesProvider.notifier).updateFile(updated);
      }
    }
  }

  InputDecoration _inputDecor(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InputDecoration(
      filled: true,
      fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final editorial = ref.watch(editorialStateProvider);
    final notifier = ref.read(editorialStateProvider.notifier);

    // Keep text controllers in sync with provider (provider is source of truth
    // when changed externally, e.g. by _toggleSelection in parent).
    if (_cityController.text != editorial.city) {
      _cityController.text = editorial.city;
    }
    if (_countryController.text != editorial.country) {
      _countryController.text = editorial.country;
    }

    final savedLocations =
        ref.watch(settingsProvider).value?.savedLocations ?? [];
    final allFiles = ref.watch(filesProvider).value ?? const <AppFile>[];
    final catalogLocations = <String>{
      for (final file in allFiles)
        if ((file.editorialCity?.isNotEmpty ?? false) ||
            (file.editorialCountry?.isNotEmpty ?? false))
          '${file.editorialCity ?? ''}|${file.editorialCountry ?? ''}',
    };
    final knownLocations =
        <String>{
          ...savedLocations,
          ...catalogLocations,
        }.where((e) => e != '|').toList();
    final cities =
        knownLocations
            .map((e) => e.split('|').first)
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList();
    final countries =
        knownLocations
            .map((e) => e.split('|').length > 1 ? e.split('|').last : '')
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Метки происхождения и типа. Цвет сам по себе не показывает включение.
        const SizedBox(height: 4),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            _TagToggle(
              key: const ValueKey('content-type-ai'),
              label: aiProvenanceLabel,
              semanticsLabel: aiProvenanceSemanticsLabel,
              tooltip: aiProvenanceTooltip,
              icon: Icons.auto_awesome,
              isActive: editorial.isAI,
              onTap: () async {
                final newVal = !editorial.isAI;
                notifier.setAI(newVal);
                await _updateAITag(newVal);
              },
            ),
            _TagToggle(
              key: const ValueKey('content-type-editorial'),
              label: editorialContentLabel,
              semanticsLabel: editorialSemanticsLabel,
              tooltip: editorialContentTooltip,
              icon: Icons.newspaper,
              isActive: editorial.isEditorial,
              onTap: () async {
                final newVal = !editorial.isEditorial;
                notifier.setEditorial(newVal);

                if (newVal) {
                  // turned on: auto-fetch location and date
                  String? filePath =
                      widget.selectedExistingFile?.path ??
                      widget.selectedLocalInspectorPath;
                  if (filePath == null && widget.selectedPaths.isNotEmpty) {
                    filePath = widget.selectedPaths.first;
                  }

                  String newCity = '';
                  String newCountry = '';
                  DateTime? newDate;

                  if (filePath != null) {
                    final exif = await MetadataService.readExifLocationAndDate(
                      filePath,
                    );
                    newDate = exif.date;
                    if (exif.lat != null && exif.lon != null) {
                      final geo = await GeocodingService.resolve(
                        exif.lat,
                        exif.lon,
                      );
                      if (geo.city != null) newCity = geo.city!;
                      newCountry = geo.country ?? geo.state ?? '';
                    }
                  }

                  if (newDate != null) notifier.setDate(newDate);
                  if (newCity.isNotEmpty) {
                    _cityController.text = newCity;
                    notifier.setCity(newCity);
                  }
                  if (newCountry.isNotEmpty) {
                    _countryController.text = newCountry;
                    notifier.setCountry(newCountry);
                  }

                  await _batchUpdate(
                    isEditorial: true,
                    city: _cityController.text,
                    country: _countryController.text,
                    date: ref.read(editorialStateProvider).date,
                  );
                } else {
                  // turned off: clear fields
                  _cityController.clear();
                  _countryController.clear();
                  notifier.setCity('');
                  notifier.setCountry('');
                  notifier.setDate(null);
                  // this explicitly sets fields to null/empty in DB and removes the tag
                  await _batchUpdate(
                    isEditorial: false,
                    city: '',
                    country: '',
                    date: null,
                  );
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (editorial.isEditorial) ...[
          const SizedBox(height: 12),
          const GenerationFormLabel('LOCATION'),
          const SizedBox(height: 6),
          // City autocomplete
          Semantics(
            container: true,
            child: RawAutocomplete<String>(
              textEditingController: _cityController,
              focusNode: _cityFocusNode,
              optionsBuilder: (v) {
                if (v.text.isEmpty) return cities;
                return cities.where(
                  (c) => c.toLowerCase().contains(v.text.toLowerCase()),
                );
              },
              onSelected: (selection) {
                notifier.setCity(selection);
                if (_countryController.text.isEmpty) {
                  final match = knownLocations.firstWhere(
                    (loc) => loc.startsWith('$selection|'),
                    orElse: () => '',
                  );
                  if (match.isNotEmpty) {
                    final countryVal = match.split('|').last;
                    _countryController.text = countryVal;
                    notifier.setCountry(countryVal);
                  }
                }
                _batchUpdate(city: selection, country: _countryController.text);
              },
              fieldViewBuilder: (context, controller, focusNode, _) {
                return TextField(
                  controller: controller,
                  focusNode: focusNode,
                  onChanged: (val) {
                    notifier.setCity(val);
                    _batchUpdate(city: val);
                  },
                  decoration: _inputDecor(context).copyWith(hintText: 'Город'),
                  style: const TextStyle(fontSize: 13),
                );
              },
              optionsViewBuilder:
                  (context, onSelected, options) =>
                      buildLocationAutocompleteOptions(
                        context,
                        onSelected,
                        options,
                        colorScheme,
                      ),
            ),
          ),
          const SizedBox(height: 6),
          // Country autocomplete
          Semantics(
            container: true,
            child: RawAutocomplete<String>(
              textEditingController: _countryController,
              focusNode: _countryFocusNode,
              optionsBuilder: (v) {
                if (v.text.isEmpty) return countries;
                return countries.where(
                  (c) => c.toLowerCase().contains(v.text.toLowerCase()),
                );
              },
              onSelected: (selection) {
                notifier.setCountry(selection);
                _batchUpdate(country: selection);
              },
              fieldViewBuilder: (context, controller, focusNode, _) {
                return TextField(
                  controller: controller,
                  focusNode: focusNode,
                  onChanged: (val) {
                    notifier.setCountry(val);
                    _batchUpdate(country: val);
                  },
                  decoration: _inputDecor(
                    context,
                  ).copyWith(hintText: 'Страна / Штат'),
                  style: const TextStyle(fontSize: 13),
                );
              },
              optionsViewBuilder:
                  (context, onSelected, options) =>
                      buildLocationAutocompleteOptions(
                        context,
                        onSelected,
                        options,
                        colorScheme,
                      ),
            ),
          ),
          const SizedBox(height: 6),
          Semantics(
            button: true,
            label:
                editorial.date == null
                    ? 'Указать дату съёмки'
                    : 'Дата съёмки ${formatEditorialDate(editorial.date!)}',
            child: SingleClickArea(
              onTap: () => _pickShootDate(notifier),
              child: InputDecorator(
                decoration: _inputDecor(context),
                child: Row(
                  children: [
                    Icon(
                      Icons.calendar_today,
                      size: 14,
                      color: colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        editorial.date == null
                            ? 'Дата съёмки'
                            : formatEditorialDate(editorial.date!),
                        style: TextStyle(
                          fontSize: 13,
                          color:
                              editorial.date == null
                                  ? colorScheme.onSurface.withValues(
                                    alpha: 0.45,
                                  )
                                  : colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],

        const SizedBox(height: 16),
      ],
    );
  }
}

/// Переключатель метки. Выключенное состояние нейтральное: пустой квадрат,
/// графитовая поверхность и читаемая подпись. Включение добавляет галочку.
class _TagToggle extends StatefulWidget {
  final String label;
  final String semanticsLabel;
  final String tooltip;
  final IconData icon;
  final bool isActive;
  final VoidCallback onTap;

  const _TagToggle({
    super.key,
    required this.label,
    required this.semanticsLabel,
    required this.tooltip,
    required this.icon,
    required this.isActive,
    required this.onTap,
  });

  @override
  State<_TagToggle> createState() => _TagToggleState();
}

class _TagToggleState extends State<_TagToggle> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final fill =
        widget.isActive
            ? palette.selectionSurface
            : (_hovered ? palette.surfaceHover : palette.surfaceRaised);
    final borderColor =
        _focused
            ? palette.text
            : (widget.isActive ? palette.selection : palette.controlBorder);

    return AppTooltip(
      message: widget.tooltip,
      child: FocusableActionDetector(
        shortcuts: _toggleShortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        includeFocusSemantics: false,
        onShowFocusHighlight: (value) {
          if (_focused == value) return;
          setState(() => _focused = value);
        },
        onShowHoverHighlight: (value) {
          if (_hovered == value) return;
          setState(() => _hovered = value);
        },
        mouseCursor: SystemMouseCursors.click,
        child: Semantics(
          container: true,
          button: true,
          focusable: true,
          focused: _focused,
          toggled: widget.isActive,
          label: widget.semanticsLabel,
          onTap: widget.onTap,
          excludeSemantics: true,
          child: SingleClickArea(
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: reduceMotion ? Duration.zero : AppMotion.stateChange,
              curve: AppMotion.easing,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(AppRadius.chip),
                border: Border.all(color: borderColor, width: AppStroke.focus),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ToggleMark(active: widget.isActive),
                  const SizedBox(width: 6),
                  Icon(widget.icon, size: 14, color: palette.text),
                  const SizedBox(width: 4),
                  Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      fontWeight:
                          widget.isActive ? FontWeight.w600 : FontWeight.w500,
                      color: palette.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToggleMark extends StatelessWidget {
  final bool active;

  const _ToggleMark({required this.active});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SizedBox(
      width: 14,
      height: 14,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(3),
          border: Border.all(
            color: active ? palette.selection : palette.controlBorder,
            width: 1.5,
          ),
        ),
        child: active ? Icon(Icons.check, size: 12, color: palette.text) : null,
      ),
    );
  }
}
