import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../../core/constants/app_constants.dart';
import '../../../../core/services/csv_metadata_service.dart';
import '../../../../core/state/files_provider.dart';
import '../../../../core/state/settings_provider.dart';
import '../../../../core/state/upload_queue_provider.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/design_tokens.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/single_click_area.dart';
import '../../../../models/app_file.dart';
import '../../../../models/upload_job.dart';
import '../../domain/metadata_generation_operation.dart';
import 'generation_editorial_section.dart';
import 'generation_widgets.dart';

/// Режим применения ключевых слов к нескольким файлам.
enum KeywordsApplyMode { add, replace }

extension KeywordsApplyModeX on KeywordsApplyMode {
  String get label => this == KeywordsApplyMode.add ? 'Добавить' : 'Заменить';
}

/// Запрошенные изменения одного «применения» к выделению.
///
/// Незатронутые поля остаются `null`, чтобы не перезаписывать
/// индивидуальные значения файлов.
class BatchEditRequest {
  final bool titleTouched;
  final String title;
  final bool descriptionTouched;
  final String description;
  final KeywordsApplyMode keywordsMode;
  final List<String> keywordsToAdd;
  final List<String> keywordsToRemove;

  /// `null` — не трогать Editorial, `true` — включить, `false` — выключить.
  final bool? editorial;
  final String city;
  final String country;
  final DateTime? date;

  /// Поля локации применяются только при явном редактировании — иначе
  /// у файлов сохраняются их собственные город/страна/дата.
  final bool cityTouched;
  final bool countryTouched;
  final bool dateTouched;

  /// `null` — не трогать тег AI.
  final bool? aiTag;

  /// Пока флаг выключен, категорию в `copyWith` не передают:
  /// `null` у Adobe стирает значение.
  final bool adobeTouched;
  final int? adobeCategory;
  final bool shutterstockTouched;
  final List<String> shutterstockCategories;

  const BatchEditRequest({
    this.titleTouched = false,
    this.title = '',
    this.descriptionTouched = false,
    this.description = '',
    this.keywordsMode = KeywordsApplyMode.add,
    this.keywordsToAdd = const [],
    this.keywordsToRemove = const [],
    this.editorial,
    this.city = '',
    this.country = '',
    this.date,
    this.cityTouched = false,
    this.countryTouched = false,
    this.dateTouched = false,
    this.aiTag,
    this.adobeTouched = false,
    this.adobeCategory,
    this.shutterstockTouched = false,
    this.shutterstockCategories = const [],
  });

  bool get hasChanges =>
      titleTouched ||
      descriptionTouched ||
      keywordsMode == KeywordsApplyMode.replace ||
      keywordsToAdd.isNotEmpty ||
      keywordsToRemove.isNotEmpty ||
      editorial != null ||
      cityTouched ||
      countryTouched ||
      dateTouched ||
      aiTag != null ||
      adobeTouched ||
      shutterstockTouched;
}

/// Общие и различные значения выделения для полей редактора.
class BatchFieldInfo {
  final int count;
  final bool titleMixed;
  final String? titleCommon;
  final bool descriptionMixed;
  final String? descriptionCommon;
  final bool keywordsMixed;
  final List<String> keywordsCommon;
  final bool editorialMixed;
  final bool editorialCommon;
  final bool cityMixed;
  final String cityCommon;
  final bool countryMixed;
  final String countryCommon;
  final DateTime? dateCommon;
  final bool aiMixed;
  final bool aiCommon;
  final bool adobeMixed;
  final int? adobeCommon;
  final bool shutterstockMixed;
  final List<String> shutterstockCommon;

  const BatchFieldInfo({
    required this.count,
    required this.titleMixed,
    required this.titleCommon,
    required this.descriptionMixed,
    required this.descriptionCommon,
    required this.keywordsMixed,
    required this.keywordsCommon,
    required this.editorialMixed,
    required this.editorialCommon,
    required this.cityMixed,
    required this.cityCommon,
    required this.countryMixed,
    required this.countryCommon,
    required this.dateCommon,
    required this.aiMixed,
    required this.aiCommon,
    this.adobeMixed = false,
    this.adobeCommon,
    this.shutterstockMixed = false,
    this.shutterstockCommon = const [],
  });

  static const empty = BatchFieldInfo(
    count: 0,
    titleMixed: false,
    titleCommon: null,
    descriptionMixed: false,
    descriptionCommon: null,
    keywordsMixed: false,
    keywordsCommon: [],
    editorialMixed: false,
    editorialCommon: false,
    cityMixed: false,
    cityCommon: '',
    countryMixed: false,
    countryCommon: '',
    dateCommon: null,
    aiMixed: false,
    aiCommon: false,
  );
}

/// Нижний общий редактор метаданных на всю ширину.
///
/// Для одного файла работает с контроллерами экрана и существующим
/// черновиком; для нескольких — держит собственный staged-черновик и
/// отдаёт его только по «Применить к N файлам».
class GenerationEditorPanel extends ConsumerStatefulWidget {
  final List<String> selectedPaths;
  final AppFile? selectedFile;
  final String? selectedLocalPath;
  final int hiddenSelectedCount;

  final TextEditingController titleController;
  final TextEditingController descriptionController;
  final TextEditingController keywordsController;
  final int? adobeCategory;
  final List<String> shutterstockCategories;
  final ValueChanged<int?>? onAdobeCategoryChanged;
  final ValueChanged<List<String>>? onShutterstockCategoriesChanged;
  final bool metadataDirty;
  final bool isBusy;
  final bool isSaving;
  final int draftRevision;

  final BatchFieldInfo batchInfo;

  final VoidCallback onClearSelection;
  final VoidCallback onSaveSingle;
  final VoidCallback onSingleChanged;
  final ValueChanged<BatchEditRequest> onApplyBatch;
  final ValueChanged<BatchEditRequest?> onBatchDraftChanged;

  /// Подсказка для AI; общая для одного файла и для всего выделения.
  final TextEditingController aiHintController;
  final VoidCallback onGenerateAI;
  final VoidCallback onGenerateBatchAI;
  final VoidCallback onExportCsv;
  final VoidCallback onImportCsv;
  final VoidCallback onRunQc;
  final VoidCallback onQueue;
  final VoidCallback onSaveAllMetadata;

  final bool collapsed;
  final ValueChanged<bool> onCollapsedChanged;
  final double width;
  final ValueChanged<double> onWidthChanged;

  const GenerationEditorPanel({
    super.key,
    required this.selectedPaths,
    required this.selectedFile,
    required this.selectedLocalPath,
    required this.hiddenSelectedCount,
    required this.titleController,
    required this.descriptionController,
    required this.keywordsController,
    this.adobeCategory,
    this.shutterstockCategories = const [],
    this.onAdobeCategoryChanged,
    this.onShutterstockCategoriesChanged,
    required this.metadataDirty,
    required this.isBusy,
    required this.isSaving,
    required this.draftRevision,
    required this.batchInfo,
    required this.onClearSelection,
    required this.onSaveSingle,
    required this.onSingleChanged,
    required this.onApplyBatch,
    required this.onBatchDraftChanged,
    required this.aiHintController,
    required this.onGenerateAI,
    required this.onGenerateBatchAI,
    required this.onExportCsv,
    required this.onImportCsv,
    required this.onRunQc,
    required this.onQueue,
    required this.onSaveAllMetadata,
    required this.collapsed,
    required this.onCollapsedChanged,
    required this.width,
    required this.onWidthChanged,
  });

  @override
  ConsumerState<GenerationEditorPanel> createState() =>
      _GenerationEditorPanelState();
}

class _GenerationEditorPanelState extends ConsumerState<GenerationEditorPanel> {
  final _multiTitleController = TextEditingController();
  final _multiDescriptionController = TextEditingController();
  final _multiCityController = TextEditingController();
  final _multiCountryController = TextEditingController();
  final _multiKeywordInputController = TextEditingController();
  final _multiCityFocusNode = FocusNode();
  final _multiCountryFocusNode = FocusNode();

  bool _titleTouched = false;
  bool _descriptionTouched = false;
  bool _titleCleared = false;
  bool _descriptionCleared = false;
  bool _cityTouched = false;
  bool _countryTouched = false;
  bool _dateTouched = false;
  KeywordsApplyMode _keywordsMode = KeywordsApplyMode.add;
  final List<String> _keywordsToAdd = [];
  final List<String> _keywordsToRemove = [];
  final Set<String> _hiddenCommonKeywords = {};
  bool? _editorialMode;
  bool? _aiMode;
  DateTime? _editorialDate;
  bool _stockCsvExporting = false;
  bool _categoriesExpanded = false;
  bool _adobeTouched = false;
  bool _adobeCleared = false;
  int? _batchAdobeCategory;
  bool _shutterstockTouched = false;
  bool _shutterstockCleared = false;
  List<String> _batchShutterstock = const [];

  bool get _isSingle => widget.selectedPaths.length == 1;

  bool get _isBatch => widget.selectedPaths.length > 1;

  int? get _adobeValue =>
      _isSingle ? widget.adobeCategory : _batchAdobeCategory;

  bool get _adobeMixed =>
      _isBatch && !_adobeTouched && widget.batchInfo.adobeMixed;

  List<String> get _shutterstockValue =>
      _isSingle ? widget.shutterstockCategories : _batchShutterstock;

  bool get _shutterstockMixed =>
      _isBatch && !_shutterstockTouched && widget.batchInfo.shutterstockMixed;

  @override
  void didUpdateWidget(GenerationEditorPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draftRevision != widget.draftRevision) {
      _resetBatchDraft();
    } else if (!_sameSelection(oldWidget.selectedPaths, widget.selectedPaths)) {
      // Черновик привязан к конкретному набору: другой набор той же длины
      // не должен получить чужие правки.
      _resetBatchDraft();
    }
  }

  @override
  void dispose() {
    _multiTitleController.dispose();
    _multiDescriptionController.dispose();
    _multiCityController.dispose();
    _multiCountryController.dispose();
    _multiKeywordInputController.dispose();
    _multiCityFocusNode.dispose();
    _multiCountryFocusNode.dispose();
    super.dispose();
  }

  bool _sameSelection(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _resetBatchDraft() {
    _titleTouched = false;
    _descriptionTouched = false;
    _titleCleared = false;
    _descriptionCleared = false;
    _cityTouched = false;
    _countryTouched = false;
    _dateTouched = false;
    _keywordsMode = KeywordsApplyMode.add;
    _keywordsToAdd.clear();
    _keywordsToRemove.clear();
    _hiddenCommonKeywords.clear();
    _editorialMode = null;
    _aiMode = null;
    _editorialDate = null;
    _adobeTouched = false;
    _adobeCleared = false;
    _shutterstockTouched = false;
    _shutterstockCleared = false;
    _batchAdobeCategory = null;
    _batchShutterstock = const [];
    _multiTitleController.clear();
    _multiDescriptionController.clear();
    _multiCityController.clear();
    _multiCountryController.clear();
    _multiKeywordInputController.clear();
    widget.onBatchDraftChanged(null);
  }

  BatchEditRequest _buildRequest() {
    return BatchEditRequest(
      titleTouched: _titleTouched,
      title: _multiTitleController.text.trim(),
      descriptionTouched: _descriptionTouched,
      description: _multiDescriptionController.text.trim(),
      keywordsMode: _keywordsMode,
      keywordsToAdd: List.unmodifiable(_keywordsToAdd),
      keywordsToRemove: List.unmodifiable(_keywordsToRemove),
      editorial: _editorialMode,
      city: _multiCityController.text.trim(),
      country: _multiCountryController.text.trim(),
      date: _editorialDate,
      cityTouched: _cityTouched,
      countryTouched: _countryTouched,
      dateTouched: _dateTouched,
      aiTag: _aiMode,
      adobeTouched: _adobeTouched,
      adobeCategory: _batchAdobeCategory,
      shutterstockTouched: _shutterstockTouched,
      shutterstockCategories: List.unmodifiable(_batchShutterstock),
    );
  }

  void _emitDraft() {
    if (!_isBatch) return;
    setState(() {});
    final request = _buildRequest();
    widget.onBatchDraftChanged(request.hasChanges ? request : null);
  }

  void _applyBatch() {
    final request = _buildRequest();
    if (!request.hasChanges) return;
    widget.onApplyBatch(request);
  }

  // ─── Layout ────────────────────────────────────────────────────────────────

  /// Общие значения показываются как значения, различающиеся — как placeholder.
  /// Значение из контроллера применяется только при явном редактировании
  /// (touched-флаги), поэтому показ не означает запись.
  void _syncCommonValues(BatchFieldInfo info) {
    if (!_isBatch) return;
    if (!_titleTouched) {
      final common = info.titleMixed ? '' : (info.titleCommon ?? '');
      if (_multiTitleController.text != common) {
        _multiTitleController.text = common;
      }
    }
    if (!_descriptionTouched) {
      final common =
          info.descriptionMixed ? '' : (info.descriptionCommon ?? '');
      if (_multiDescriptionController.text != common) {
        _multiDescriptionController.text = common;
      }
    }
    if (!_cityTouched) {
      final common = info.cityMixed ? '' : info.cityCommon;
      if (_multiCityController.text != common) {
        _multiCityController.text = common;
      }
    }
    if (!_countryTouched) {
      final common = info.countryMixed ? '' : info.countryCommon;
      if (_multiCountryController.text != common) {
        _multiCountryController.text = common;
      }
    }
    if (!_dateTouched) {
      _editorialDate = info.dateCommon;
    }
    if (!_adobeTouched) {
      _batchAdobeCategory = info.adobeMixed ? null : info.adobeCommon;
    }
    if (!_shutterstockTouched) {
      _batchShutterstock =
          info.shutterstockMixed
              ? const []
              : List<String>.of(info.shutterstockCommon);
    }
  }

  void _onAdobeChanged(int? value) {
    if (!mounted) return;
    if (_isSingle) {
      widget.onAdobeCategoryChanged?.call(value);
      return;
    }
    _adobeTouched = true;
    _adobeCleared = value == null;
    _batchAdobeCategory = value;
    _emitDraft();
  }

  void _onShutterstockChanged(List<String> value) {
    if (!mounted) return;
    if (_isSingle) {
      widget.onShutterstockCategoriesChanged?.call(value);
      return;
    }
    _shutterstockTouched = true;
    _shutterstockCleared = value.isEmpty;
    _batchShutterstock = List<String>.of(value);
    _emitDraft();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final count = widget.selectedPaths.length;
    if (count > 1) _syncCommonValues(widget.batchInfo);
    if (count == 0) return const SizedBox.shrink();

    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(left: BorderSide(color: palette.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildGrabber(palette),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.sm,
                AppSizes.pagePadding,
                AppSpacing.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _textColumn(palette),
                  _divider(palette),
                  _keywordsColumn(palette),
                  _divider(palette),
                  _actionsColumn(palette),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Левый край панели: перетаскивание меняет её ширину.
  Widget _buildGrabber(AppPalette palette) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (details) {
          widget.onWidthChanged(widget.width - details.delta.dx);
        },
        child: Container(
          width: 8,
          color: Colors.transparent,
          alignment: Alignment.center,
          child: Container(
            width: 3,
            height: 42,
            decoration: BoxDecoration(
              color: palette.controlBorder,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _divider(AppPalette palette) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Container(height: AppStroke.normal, color: palette.border),
    );
  }

  Widget _textColumn(AppPalette palette) {
    final count = widget.selectedPaths.length;
    final isSingle = _isSingle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                isSingle ? '1 файл выбран' : '$count файлов выбрано',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
            ),
            _stockCategoriesToggle(palette),
            IconButton(
              tooltip: 'Экспорт CSV для стока',
              onPressed:
                  (widget.isBusy || widget.isSaving) ? null : _exportStockCsv,
              icon: const Icon(Icons.dataset_outlined, size: 18),
            ),
            IconButton(
              tooltip: 'Свернуть редактор',
              onPressed: () => widget.onCollapsedChanged(true),
              icon: const Icon(Icons.chevron_right, size: 18),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                widget.hiddenSelectedCount > 0
                    ? 'скрыто фильтром: ${widget.hiddenSelectedCount}'
                    : '',
                style: TextStyle(fontSize: 11, color: palette.textMuted),
              ),
            ),
            AppTooltip(
              message: 'Снять выделение, не меняя метаданные',
              child: TextButton.icon(
                onPressed: widget.onClearSelection,
                icon: const Icon(Icons.close, size: 15),
                label: const Text('Снять выделение'),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        _fieldLabel(palette, 'Заголовок (Title)'),
        const SizedBox(height: AppSpacing.xs),
        if (isSingle)
          _singleTextField(
            palette,
            controller: widget.titleController,
            maxLines: 1,
            hint: 'Заголовок',
            onChanged: (_) => widget.onSingleChanged(),
            onClear: () {
              widget.titleController.clear();
              widget.onSingleChanged();
            },
          )
        else
          _batchTextField(
            palette,
            controller: _multiTitleController,
            mixed: widget.batchInfo.titleMixed,
            mixedValue: widget.batchInfo.titleCommon,
            cleared: _titleCleared,
            maxLines: 1,
            hint: 'Заголовок',
            onTouched: () {
              if (!_titleTouched) {
                _titleTouched = true;
                _titleCleared = false;
              }
            },
            onClear: () {
              _multiTitleController.clear();
              _titleTouched = true;
              _titleCleared = true;
              _emitDraft();
            },
          ),
        if (!isSingle && _titleTouched && _titleCleared)
          _clearNote(palette, 'Значение будет очищено у выбранных файлов'),
        const SizedBox(height: AppSpacing.md),
        _fieldLabel(palette, 'Описание (Description)'),
        const SizedBox(height: AppSpacing.xs),
        if (isSingle)
          _singleTextField(
            palette,
            controller: widget.descriptionController,
            maxLines: 3,
            hint: 'Описание',
            onChanged: (_) => widget.onSingleChanged(),
            onClear: () {
              widget.descriptionController.clear();
              widget.onSingleChanged();
            },
          )
        else
          _batchTextField(
            palette,
            controller: _multiDescriptionController,
            mixed: widget.batchInfo.descriptionMixed,
            mixedValue: widget.batchInfo.descriptionCommon,
            cleared: _descriptionCleared,
            maxLines: 3,
            hint: 'Описание',
            onTouched: () {
              if (!_descriptionTouched) {
                _descriptionTouched = true;
                _descriptionCleared = false;
              }
            },
            onClear: () {
              _multiDescriptionController.clear();
              _descriptionTouched = true;
              _descriptionCleared = true;
              _emitDraft();
            },
          ),
        if (!isSingle && _descriptionTouched && _descriptionCleared)
          _clearNote(palette, 'Описание будет очищено у выбранных файлов'),
        // Свёрнуто по умолчанию: открытый блок выталкивает «Применить»
        // за край панели высотой с экран теста.
        if (_categoriesExpanded) ...[
          const SizedBox(height: AppSpacing.md),
          _fieldLabel(palette, 'Категория Adobe'),
          const SizedBox(height: AppSpacing.xs),
          _AdobeCategoryField(
            value: _adobeValue,
            mixed: _adobeMixed,
            onChanged: _onAdobeChanged,
          ),
          if (!isSingle && _adobeTouched && _adobeCleared)
            _clearNote(
              palette,
              'Категория Adobe будет очищена у выбранных файлов',
            ),
          const SizedBox(height: AppSpacing.md),
          _fieldLabel(palette, 'Категории Shutterstock'),
          const SizedBox(height: AppSpacing.xs),
          _ShutterstockCategorySlots(
            options: StockCategories.shutterstockVideo,
            selected: _shutterstockValue,
            mixed: _shutterstockMixed,
            onChanged: _onShutterstockChanged,
          ),
          if (!isSingle && _shutterstockTouched && _shutterstockCleared)
            _clearNote(
              palette,
              'Категории Shutterstock будут очищены у выбранных файлов',
            ),
        ],
      ],
    );
  }

  /// Заголовок секции в строке счётчика: в свёрнутом виде не добавляет высоты.
  Widget _stockCategoriesToggle(AppPalette palette) {
    return AppTooltip(
      message: 'Категории Adobe и Shutterstock',
      child: Semantics(
        expanded: _categoriesExpanded,
        child: TextButton.icon(
          key: const Key('stock-categories-toggle'),
          style: TextButton.styleFrom(
            foregroundColor: palette.text,
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            minimumSize: const Size(0, 32),
            textStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          onPressed:
              () => setState(() => _categoriesExpanded = !_categoriesExpanded),
          icon: Icon(
            _categoriesExpanded ? Icons.expand_less : Icons.expand_more,
            size: 16,
          ),
          label: const Text('Категории'),
        ),
      ),
    );
  }

  Widget _fieldLabel(AppPalette palette, String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: palette.textMuted,
      ),
    );
  }

  Widget _clearNote(AppPalette palette, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 13, color: palette.warning),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11, color: palette.warning),
            ),
          ),
        ],
      ),
    );
  }

  Widget _singleTextField(
    AppPalette palette, {
    required TextEditingController controller,
    required int maxLines,
    required String hint,
    required ValueChanged<String> onChanged,
    required VoidCallback onClear,
  }) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        return TextField(
          controller: controller,
          maxLines: maxLines,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: hint,
            suffixIcon:
                value.text.isEmpty
                    ? null
                    : IconButton(
                      tooltip: 'Очистить поле',
                      onPressed: onClear,
                      icon: const Icon(Icons.backspace_outlined, size: 15),
                    ),
          ),
          onChanged: onChanged,
        );
      },
    );
  }

  Widget _batchTextField(
    AppPalette palette, {
    required TextEditingController controller,
    required bool mixed,
    required String? mixedValue,
    required bool cleared,
    required int maxLines,
    required String hint,
    required VoidCallback onTouched,
    required VoidCallback onClear,
  }) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final untouched = !_isFieldTouched(controller) && !cleared;
        return TextField(
          controller: controller,
          maxLines: maxLines,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText:
                untouched && mixed
                    ? 'Разные значения'
                    : (untouched && (mixedValue ?? '').isNotEmpty
                        ? mixedValue
                        : hint),
            hintStyle: TextStyle(
              fontSize: 13,
              fontStyle:
                  untouched && mixed ? FontStyle.italic : FontStyle.normal,
              color: mixed ? palette.warning : palette.textMuted,
            ),
            suffixIcon:
                value.text.isNotEmpty || !untouched
                    ? IconButton(
                      tooltip: 'Очистить у выбранных файлов',
                      onPressed: onClear,
                      icon: const Icon(Icons.backspace_outlined, size: 15),
                    )
                    : null,
          ),
          onChanged: (_) {
            onTouched();
            _emitDraft();
          },
        );
      },
    );
  }

  bool _isFieldTouched(TextEditingController controller) {
    return controller == _multiTitleController
        ? _titleTouched
        : _descriptionTouched;
  }

  // ─── Средняя колонка: ключи и тип контента ───────────────────────────────

  Widget _keywordsColumn(AppPalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(palette, 'Ключевые слова'),
        if (_isBatch) ...[
          const SizedBox(height: AppSpacing.sm),
          _modeToggle(palette),
        ],
        const SizedBox(height: AppSpacing.sm),
        if (_isSingle)
          _KeywordsChipsField(
            controller: widget.keywordsController,
            onChanged: (_) => widget.onSingleChanged(),
          )
        else
          _batchKeywordsField(palette),
        const SizedBox(height: AppSpacing.lg),
        _sectionTitle(palette, contentTypeGroupTitle, header: true),
        if (_isSingle) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            aiProvenanceCaption,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: palette.textMuted,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        if (_isSingle)
          GenerationEditorialSection(
            key: ValueKey(
              'editorial_${widget.selectedFile?.id ?? widget.selectedLocalPath ?? 'none'}',
            ),
            isMulti: false,
            selectedPaths: widget.selectedPaths.toSet(),
            selectedExistingFile: widget.selectedFile,
            selectedLocalInspectorPath: widget.selectedLocalPath,
            onChanged: widget.onSingleChanged,
          )
        else
          _batchEditorialField(palette),
      ],
    );
  }

  Widget _sectionTitle(AppPalette palette, String text, {bool header = false}) {
    final title = Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: palette.textMuted,
      ),
    );
    if (!header) return title;
    return Semantics(header: true, child: title);
  }

  Widget _controlLabel(AppPalette palette, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          fontWeight: FontWeight.w600,
          color: palette.text,
        ),
      ),
    );
  }

  Widget _modeToggle(AppPalette palette) {
    Widget item(KeywordsApplyMode mode) {
      final isActive = _keywordsMode == mode;
      return Expanded(
        child: AppTooltip(
          message:
              mode == KeywordsApplyMode.add
                  ? 'Безопасный режим: новые ключи добавляются к индивидуальным'
                  : 'Полная замена ключей у выбранных файлов',
          child: SingleClickArea(
            onTap: () {
              setState(() {
                _keywordsMode = mode;
              });
              _emitDraft();
            },
            child: Container(
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isActive ? palette.surfaceRaised : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.chip),
                border: Border.all(
                  color: isActive ? palette.controlBorder : Colors.transparent,
                ),
              ),
              child: Text(
                mode.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                  color: isActive ? palette.text : palette.textMuted,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 30,
      padding: const EdgeInsets.all(1),
      decoration: BoxDecoration(
        color: palette.field,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          item(KeywordsApplyMode.add),
          item(KeywordsApplyMode.replace),
        ],
      ),
    );
  }

  Widget _batchKeywordsField(AppPalette palette) {
    final info = widget.batchInfo;
    final showCommon =
        !info.keywordsMixed && _keywordsMode == KeywordsApplyMode.add;
    final chips = <Widget>[];
    if (showCommon) {
      for (final keyword in info.keywordsCommon) {
        if (_hiddenCommonKeywords.contains(keyword)) continue;
        chips.add(
          _RemovableChip(
            label: keyword,
            tooltip: 'Удалить у выбранных файлов',
            onRemove: () {
              setState(() {
                _hiddenCommonKeywords.add(keyword);
                if (!_keywordsToRemove.contains(keyword)) {
                  _keywordsToRemove.add(keyword);
                }
              });
              _emitDraft();
            },
          ),
        );
      }
    }
    for (final keyword in _keywordsToAdd) {
      chips.add(
        _RemovableChip(
          label: keyword,
          tooltip: 'Убрать из списка добавления',
          onRemove: () {
            setState(() => _keywordsToAdd.remove(keyword));
            _emitDraft();
          },
        ),
      );
    }
    final replacedChips =
        _keywordsMode == KeywordsApplyMode.replace
            ? _keywordsToAdd
            : const <String>[];
    if (_keywordsMode == KeywordsApplyMode.replace &&
        replacedChips.isEmpty &&
        (info.keywordsCommon.isNotEmpty || info.keywordsMixed)) {
      chips.add(
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
          child: Text(
            info.keywordsMixed
                ? 'Разные значения — введите новый список'
                : info.keywordsCommon.join(', '),
            style: TextStyle(
              fontSize: 12,
              fontStyle: FontStyle.italic,
              color: palette.textMuted,
            ),
          ),
        ),
      );
    }

    return Container(
      constraints: const BoxConstraints(minHeight: AppSizes.controlHeight),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: palette.field,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: palette.controlBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (chips.isNotEmpty) ...[
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [for (final chip in chips) chip],
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
          TextField(
            controller: _multiKeywordInputController,
            style: const TextStyle(fontSize: 12),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText:
                  _keywordsMode == KeywordsApplyMode.add
                      ? (info.keywordsMixed
                          ? 'Индивидуальные ключи сохранятся · добавить через запятую'
                          : 'Добавить ключи через запятую')
                      : 'Новый список ключей через запятую',
              hintStyle: TextStyle(fontSize: 12, color: palette.textMuted),
            ),
            onSubmitted: _addKeywordInput,
            onChanged: (value) {
              if (value.contains(',')) {
                final parts = value.split(',');
                for (var i = 0; i < parts.length - 1; i++) {
                  _addKeyword(parts[i]);
                }
                _multiKeywordInputController.text = parts.last;
                _multiKeywordInputController
                    .selection = TextSelection.fromPosition(
                  TextPosition(
                    offset: _multiKeywordInputController.text.length,
                  ),
                );
              }
            },
          ),
          if (_keywordsMode == KeywordsApplyMode.replace &&
              _keywordsToAdd.isEmpty)
            Text(
              'Пустой список заменит ключи выбранных файлов',
              style: TextStyle(fontSize: 11, color: palette.warning),
            ),
        ],
      ),
    );
  }

  void _addKeywordInput(String value) {
    _addKeyword(value);
    _multiKeywordInputController.clear();
  }

  void _addKeyword(String raw) {
    final keyword = raw.trim();
    if (keyword.isEmpty) return;
    setState(() {
      if (!_keywordsToAdd.contains(keyword)) {
        _keywordsToAdd.add(keyword);
      }
      _hiddenCommonKeywords.remove(keyword);
      _keywordsToRemove.remove(keyword);
    });
    _emitDraft();
  }

  Widget _batchEditorialField(AppPalette palette) {
    final info = widget.batchInfo;
    final savedLocations =
        ref.watch(settingsProvider).value?.savedLocations ?? const <String>[];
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
        }.where((entry) => entry != '|').toList();

    final cities =
        knownLocations
            .map((entry) => entry.split('|').first)
            .where((entry) => entry.isNotEmpty)
            .toSet()
            .toList();
    final countries =
        knownLocations
            .map(
              (entry) =>
                  entry.split('|').length > 1 ? entry.split('|').last : '',
            )
            .where((entry) => entry.isNotEmpty)
            .toSet()
            .toList();
    // Поля локации доступны и когда среди выбранных файлов есть Editorial:
    // иначе их нельзя ни увидеть, ни изменить без смены tri-state.
    final hasEditorial = info.editorialCommon || info.editorialMixed;
    final locationAvailable =
        _editorialMode == true || (_editorialMode == null && hasEditorial);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _controlLabel(palette, editorialContentLabel),
        _triStateRow(
          palette,
          choiceId: 'editorial',
          semanticsGroup: editorialSemanticsLabel,
          value: _editorialMode,
          mixed: info.editorialMixed,
          onChange: (value) {
            setState(() => _editorialMode = value);
            _emitDraft();
          },
        ),
        if (info.editorialMixed)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              _editorialMode == null
                  ? 'Редакционные флаги различаются: локация применится к эдиториал-файлам'
                  : 'Редакционные флаги выбранных файлов различаются',
              style: TextStyle(fontSize: 11, color: palette.textMuted),
            ),
          ),
        if (locationAvailable) ...[
          const SizedBox(height: AppSpacing.sm),
          if (knownLocations.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Align(
                alignment: Alignment.centerLeft,
                child: PopupMenuButton<String>(
                  tooltip: 'Выбрать из известных мест',
                  onSelected: (loc) {
                    final parts = loc.split('|');
                    _multiCityController.text = parts.first;
                    _cityTouched = true;
                    if (parts.length > 1 && parts.last.isNotEmpty) {
                      _multiCountryController.text = parts.last;
                      _countryTouched = true;
                    }
                    _emitDraft();
                  },
                  itemBuilder:
                      (context) => [
                        for (final loc in knownLocations)
                          PopupMenuItem(
                            value: loc,
                            child: Text(
                              loc
                                  .split('|')
                                  .where((s) => s.isNotEmpty)
                                  .join(', '),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.place_outlined,
                        size: 14,
                        color: palette.primary,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        'Выбрать место…',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.primary,
                        ),
                      ),
                      Icon(
                        Icons.arrow_drop_down,
                        size: 14,
                        color: palette.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: _batchLocationField(
                  palette,
                  controller: _multiCityController,
                  focusNode: _multiCityFocusNode,
                  hint: 'Город',
                  mixed: info.cityMixed,
                  touched: _cityTouched,
                  options: cities,
                  onSelected: (selection) {
                    _cityTouched = true;
                    if (!_countryTouched &&
                        _multiCountryController.text.isEmpty) {
                      final match = knownLocations.firstWhere(
                        (entry) => entry.startsWith('$selection|'),
                        orElse: () => '',
                      );
                      if (match.isNotEmpty) {
                        _multiCountryController.text = match.split('|').last;
                        _countryTouched = true;
                      }
                    }
                    _emitDraft();
                  },
                  onTouched: () => _cityTouched = true,
                  onClear: () {
                    _multiCityController.clear();
                    _cityTouched = true;
                    _emitDraft();
                  },
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _batchLocationField(
                  palette,
                  controller: _multiCountryController,
                  focusNode: _multiCountryFocusNode,
                  hint: 'Страна',
                  mixed: info.countryMixed,
                  touched: _countryTouched,
                  options: countries,
                  onSelected: (selection) {
                    _countryTouched = true;
                    _emitDraft();
                  },
                  onTouched: () => _countryTouched = true,
                  onClear: () {
                    _multiCountryController.clear();
                    _countryTouched = true;
                    _emitDraft();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton.icon(
            onPressed: () async {
              final today = DateTime.now();
              final picked = await showDatePicker(
                context: context,
                initialDate: _editorialDate ?? today,
                firstDate: DateTime(1970),
                lastDate: today,
                helpText: 'Дата съёмки',
              );
              if (picked == null) return;
              setState(() {
                _editorialDate = picked;
                _dateTouched = true;
              });
              _emitDraft();
            },
            icon: const Icon(Icons.calendar_today, size: 14),
            label: Text(
              _editorialDate == null
                  ? 'Дата съёмки'
                  : formatEditorialDate(_editorialDate!),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        AppTooltip(
          message: aiProvenanceTooltip,
          child: _controlLabel(palette, aiProvenanceLabel),
        ),
        _triStateRow(
          palette,
          choiceId: 'ai',
          semanticsGroup: aiProvenanceSemanticsLabel,
          value: _aiMode,
          mixed: info.aiMixed,
          onChange: (value) {
            setState(() => _aiMode = value);
            _emitDraft();
          },
        ),
      ],
    );
  }

  /// Поле локации с выбором из сохранённых мест: общие значения показываются
  /// как значения, различающиеся — как placeholder; применяется только
  /// при явном редактировании (`touched`).
  Widget _batchLocationField(
    AppPalette palette, {
    required TextEditingController controller,
    required FocusNode focusNode,
    required String hint,
    required bool mixed,
    required bool touched,
    required List<String> options,
    required VoidCallback onTouched,
    required VoidCallback onClear,
    ValueChanged<String>? onSelected,
  }) {
    return RawAutocomplete<String>(
      textEditingController: controller,
      focusNode: focusNode,
      optionsBuilder: (value) {
        if (value.text.isEmpty) return options;
        return options.where(
          (option) => option.toLowerCase().contains(value.text.toLowerCase()),
        );
      },
      onSelected: onSelected ?? (_) {},
      fieldViewBuilder: (context, fieldController, fieldFocus, _) {
        return ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            return TextField(
              controller: fieldController,
              focusNode: fieldFocus,
              style: const TextStyle(fontSize: 12),
              decoration: InputDecoration(
                hintText: !touched && mixed ? 'Разные значения' : hint,
                hintStyle: TextStyle(
                  fontSize: 12,
                  fontStyle:
                      !touched && mixed ? FontStyle.italic : FontStyle.normal,
                  color: mixed ? palette.warning : palette.textMuted,
                ),
                isDense: true,
                suffixIcon: () {
                  final showClear = value.text.isNotEmpty || touched;
                  final showDropdown = options.isNotEmpty;
                  if (!showClear && !showDropdown) return null;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showClear)
                        IconButton(
                          tooltip: 'Очистить у выбранных файлов',
                          onPressed: onClear,
                          icon: const Icon(Icons.backspace_outlined, size: 14),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 24,
                            minHeight: 24,
                          ),
                        ),
                      if (showDropdown)
                        PopupMenuButton<String>(
                          tooltip: 'Выбрать $hint',
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.arrow_drop_down, size: 18),
                          constraints: const BoxConstraints(maxHeight: 220),
                          onSelected: (selected) {
                            controller.text = selected;
                            onSelected?.call(selected);
                            onTouched();
                            _emitDraft();
                          },
                          itemBuilder:
                              (context) => [
                                for (final opt in options)
                                  PopupMenuItem(
                                    value: opt,
                                    height: 32,
                                    child: Text(
                                      opt,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                              ],
                        ),
                    ],
                  );
                }(),
              ),
              onChanged: (_) {
                onTouched();
                _emitDraft();
              },
            );
          },
        );
      },
      optionsViewBuilder:
          (context, selected, opts) => buildLocationAutocompleteOptions(
            context,
            selected,
            opts,
            Theme.of(context).colorScheme,
            maxWidth: 240,
          ),
    );
  }

  /// Три состояния для полей, которые не должны затрагиваться по умолчанию.
  /// Общее значение файлов не подставляется в выбор: строка остаётся на
  /// «Не менять», пока его не переключат явно.
  Widget _triStateRow(
    AppPalette palette, {
    required String choiceId,
    required String semanticsGroup,
    required bool? value,
    required bool mixed,
    required ValueChanged<bool?> onChange,
  }) {
    Widget item(String label, bool? itemValue) {
      final suffix = itemValue == null ? 'keep' : '$itemValue';
      return Expanded(
        child: _TriStateChoice(
          key: ValueKey('$choiceId-$suffix'),
          label: label,
          semanticsLabel: '$semanticsGroup: $label',
          selected: value == itemValue,
          onSelected: () => onChange(itemValue),
        ),
      );
    }

    return Container(
      height: 30,
      padding: const EdgeInsets.all(1),
      decoration: BoxDecoration(
        color: palette.field,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          item(mixed ? 'Не менять (разные)' : 'Не менять', null),
          item('Вкл', true),
          item('Выкл', false),
        ],
      ),
    );
  }

  // ─── Правая колонка: действия ──────────────────────────────────────────────

  Widget _actionsColumn(AppPalette palette) {
    final count = widget.selectedPaths.length;
    final busy = widget.isBusy || widget.isSaving;
    final request = _isBatch ? _buildRequest() : null;
    final canApply =
        _isSingle
            ? widget.metadataDirty && !busy
            : (request?.hasChanges ?? false) && !busy;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(
          palette,
          _isSingle ? 'Действия для файла' : 'Действия для $count файлов',
        ),
        const SizedBox(height: AppSpacing.sm),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: widget.aiHintController,
          builder:
              (context, value, _) => TextField(
                controller: widget.aiHintController,
                maxLines: 2,
                minLines: 1,
                // Длиннее 150 символов подсказка в запрос не попадёт.
                maxLength: 150,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText:
                      _isSingle
                          ? 'Подсказка для AI: событие, место, бренд…'
                          : 'Подсказка для AI ко всем $count файлам: событие, место…',
                  counterText: '',
                  suffixIcon:
                      value.text.isEmpty
                          ? null
                          : IconButton(
                            tooltip: 'Очистить подсказку',
                            onPressed: widget.aiHintController.clear,
                            icon: const Icon(
                              Icons.backspace_outlined,
                              size: 15,
                            ),
                          ),
                ),
              ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: _actionButton(
                palette,
                icon: Icons.auto_awesome,
                label: 'AI метаданные',
                onTap:
                    busy
                        ? null
                        : () {
                          if (count > 1) {
                            widget.onGenerateBatchAI();
                          } else {
                            widget.onGenerateAI();
                          }
                        },
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: _actionButton(
                palette,
                icon: Icons.fact_check_outlined,
                label: 'QC проверка',
                onTap: busy ? null : widget.onRunQc,
              ),
            ),
          ],
        ),
        // В узкой правой панели четыре кнопки в ряд обрезают подписи.
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: _actionButton(
                palette,
                icon: Icons.description_outlined,
                label: 'CSV экспорт',
                onTap: busy ? null : widget.onExportCsv,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: _actionButton(
                palette,
                icon: Icons.cloud_upload_outlined,
                label: 'В очередь',
                onTap: busy ? null : widget.onQueue,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _buildSummary(palette),
        const SizedBox(height: AppSpacing.sm),
        FilledButton(
          onPressed:
              canApply ? (_isSingle ? widget.onSaveSingle : _applyBatch) : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(40)),
          child: Text(
            _isSingle
                ? 'Сохранить изменения'
                : busy
                ? 'Применение…'
                : 'Применить к $count файлам',
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        AppTooltip(
          message:
              'Записать метаданные всех файлов во всех рабочих областях в файлы',
          child: TextButton(
            onPressed: busy ? null : widget.onSaveAllMetadata,
            child: const Text('Записать все метаданные в файлы'),
          ),
        ),
        if (_isSingle && _isVideoSelected())
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              'Для видео запись метаданных в файл недоступна — сохраняются в базе',
              style: TextStyle(fontSize: 11, color: palette.textMuted),
            ),
          ),
        if (_isSingle) ...[
          const SizedBox(height: AppSpacing.md),
          _buildStockStatus(palette),
        ],
      ],
    );
  }

  Future<void> _exportStockCsv() async {
    if (_stockCsvExporting) return;
    _stockCsvExporting = true;
    try {
      final profile = await _pickStockProfile();
      if (profile == null || !mounted) return;
      final document = CsvMetadataService.exportStockCsv(
        profile,
        _filesForStockExport(),
      );
      if (document.parts.isEmpty) {
        if (!mounted) return;
        await _showStockCsvReport(profile, const [], document.errors);
        return;
      }
      final suggested =
          profile == StockCsvProfile.adobe
              ? 'adobe-stock.csv'
              : 'shutterstock.csv';
      final location = await getSaveLocation(suggestedName: suggested);
      if (location == null || !mounted) return;
      final paths = await CsvMetadataService.writeStockCsv(
        document,
        location.path,
      );
      if (!mounted) return;
      await _showStockCsvReport(profile, paths, document.errors);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить CSV: $error')),
      );
    } finally {
      _stockCsvExporting = false;
    }
  }

  List<AppFile> _filesForStockExport() {
    final catalog = ref.read(filesProvider).value ?? const <AppFile>[];
    final byPath = {for (final file in catalog) file.path: file};
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      for (final path in widget.selectedPaths)
        _withSingleDraft(
          byPath[path] ??
              AppFile(
                id: path,
                path: path,
                filename: p.basename(path),
                createdAt: now,
              ),
        ),
    ];
  }

  /// Для одного файла в CSV попадают значения из полей редактора,
  /// включая ещё не сохранённые.
  AppFile _withSingleDraft(AppFile file) {
    if (!_isSingle) return file;
    return file.copyWith(
      metadataTitle: widget.titleController.text.trim(),
      metadataDescription: widget.descriptionController.text.trim(),
      metadataKeywords: widget.keywordsController.text.trim(),
      adobeCategory: widget.adobeCategory,
      shutterstockCategories: List<String>.of(widget.shutterstockCategories),
    );
  }

  Future<StockCsvProfile?> _pickStockProfile() {
    return showDialog<StockCsvProfile>(
      context: context,
      builder: (context) {
        final palette = AppPalette.of(context);
        return AlertDialog(
          title: const Text('Экспорт CSV для стока'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton(
                onPressed: () => Navigator.pop(context, StockCsvProfile.adobe),
                child: const Text('Adobe Stock'),
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton(
                onPressed:
                    () => Navigator.pop(context, StockCsvProfile.shutterstock),
                child: const Text('Shutterstock'),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                CsvMetadataService.shutterstockPortalHint,
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showStockCsvReport(
    StockCsvProfile profile,
    List<String> paths,
    List<StockCsvRowError> errors,
  ) {
    return showDialog<void>(
      context: context,
      builder:
          (context) => _StockCsvReportDialog(
            profile: profile,
            paths: paths,
            errors: errors,
          ),
    );
  }

  bool _isVideoSelected() {
    final path = widget.selectedFile?.path ?? widget.selectedLocalPath;
    return path != null && AppConstants.isVideo(path);
  }

  Widget _buildSummary(AppPalette palette) {
    final String summary;
    if (_isSingle) {
      summary =
          widget.metadataDirty
              ? 'Есть несохранённые изменения'
              : 'Изменений нет';
    } else {
      final request = _buildRequest();
      if (!request.hasChanges) {
        summary = 'Изменённых полей нет — «Применить» недоступно';
      } else {
        final parts = <String>[];
        if (request.titleTouched) {
          parts.add(
            request.title.isEmpty ? 'заголовок: очистить' : 'заголовок',
          );
        }
        if (request.descriptionTouched) {
          parts.add(
            request.description.isEmpty ? 'описание: очистить' : 'описание',
          );
        }
        if (request.keywordsMode == KeywordsApplyMode.replace) {
          parts.add('ключи: заменить');
        } else if (request.keywordsToAdd.isNotEmpty ||
            request.keywordsToRemove.isNotEmpty) {
          parts.add(
            'ключи: добавить ${request.keywordsToAdd.length}'
            '${request.keywordsToRemove.isNotEmpty ? ', удалить ${request.keywordsToRemove.length}' : ''}',
          );
        }
        if (request.editorial != null) {
          parts.add(
            request.editorial!
                ? '$editorialContentLabel: включить'
                : '$editorialContentLabel: выключить',
          );
        }
        if (request.cityTouched || request.countryTouched) {
          parts.add('место съёмки');
        }
        if (request.dateTouched) {
          parts.add('дата съёмки');
        }
        if (request.aiTag != null) {
          parts.add(
            request.aiTag!
                ? '$aiProvenanceLabel: включить'
                : '$aiProvenanceLabel: выключить',
          );
        }
        if (request.adobeTouched) {
          final name =
              request.adobeCategory == null
                  ? null
                  : StockCategories.adobe[request.adobeCategory];
          parts.add(name == null ? 'Adobe: очистить' : 'Adobe: $name');
        }
        if (request.shutterstockTouched) {
          parts.add(
            request.shutterstockCategories.isEmpty
                ? 'Shutterstock: очистить'
                : 'Shutterstock: ${request.shutterstockCategories.join(', ')}',
          );
        }
        summary = parts.join(' · ');
      }
    }
    return Text(
      summary,
      style: TextStyle(fontSize: 11, color: palette.textMuted),
    );
  }

  Widget _actionButton(
    AppPalette palette, {
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    return AppTooltip(
      message: enabled ? label : 'Недоступно во время выполнения',
      child: SingleClickArea(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: palette.surfaceRaised,
            borderRadius: BorderRadius.circular(AppRadius.control),
            border: Border.all(color: palette.controlBorder),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: enabled ? palette.primary : palette.textMuted,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: enabled ? palette.text : palette.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStockStatus(AppPalette palette) {
    final settings = ref.watch(settingsProvider).value;
    final adobeCreds = settings?.adobeCredentials;
    final shutterCreds = settings?.shutterstockCredentials;
    final hasAdobe = adobeCreds != null && !adobeCreds.isEmpty;
    final hasShutter = shutterCreds != null && !shutterCreds.isEmpty;
    if (!hasAdobe && !hasShutter) {
      return Text(
        'Добавьте учётные данные стоков в настройках',
        style: TextStyle(fontSize: 11, color: palette.textMuted),
      );
    }
    final queue = ref.watch(uploadQueueProvider).value ?? const <UploadJob>[];
    final fileId = widget.selectedFile?.id;
    bool isUploadedTo(String stockKey) {
      if (fileId == null) return false;
      return queue.any(
        (job) =>
            job.fileId == fileId &&
            job.stockKey == stockKey &&
            job.status == UploadJobStatus.success,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasAdobe) ...[
          GenerationStockStatusCard(
            code: 'AS',
            label: 'Adobe Stock',
            color: palette.error,
            isUploaded: isUploadedTo('adobe'),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        if (hasShutter)
          GenerationStockStatusCard(
            code: 'SS',
            label: 'Shutterstock',
            color: palette.selection,
            isUploaded: isUploadedTo('shutterstock'),
          ),
      ],
    );
  }
}

class _StockCsvReportDialog extends StatelessWidget {
  const _StockCsvReportDialog({
    required this.profile,
    required this.paths,
    required this.errors,
  });

  final StockCsvProfile profile;
  final List<String> paths;
  final List<StockCsvRowError> errors;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final shown = errors.take(30);
    return AlertDialog(
      title: Text('CSV для ${profile.label}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (profile == StockCsvProfile.shutterstock) ...[
                Text(
                  CsvMetadataService.shutterstockPortalHint,
                  style: TextStyle(fontSize: 12, color: palette.textMuted),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              Text(
                paths.isEmpty
                    ? 'Файл не создан: нет строк, которые проходят лимиты стока.'
                    : 'Сохранено файлов: ${paths.length}.',
                style: TextStyle(color: palette.text),
              ),
              for (final path in paths)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: SelectableText(
                    path,
                    style: TextStyle(fontSize: 12, color: palette.textMuted),
                  ),
                ),
              if (errors.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Пропущенные строки: ${errors.length}',
                  style: TextStyle(
                    color: palette.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                for (final error in shown)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      '${error.filename.isEmpty ? '(без имени)' : error.filename}: ${error.message}',
                      style: TextStyle(fontSize: 12, color: palette.error),
                    ),
                  ),
                if (errors.length > 30)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      'И ещё ${errors.length - 30}.',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

// ─── Ключевые слова ──────────────────────────────────────────────────────────

class _KeywordsChipsField extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  const _KeywordsChipsField({
    required this.controller,
    required this.onChanged,
  });

  @override
  State<_KeywordsChipsField> createState() => _KeywordsChipsFieldState();
}

class _KeywordsChipsFieldState extends State<_KeywordsChipsField> {
  final _inputController = TextEditingController();
  final _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onParentChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onParentChanged);
    _inputController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onParentChanged() {
    if (mounted) setState(() {});
  }

  List<String> get _keywords => _parseKeywords(widget.controller.text);

  void _add(String raw) {
    final keyword = raw.trim();
    if (keyword.isEmpty) return;
    if (_keywords.contains(keyword)) return;
    final next = [..._keywords, keyword];
    widget.controller.text = next.join(', ');
    widget.onChanged(widget.controller.text);
  }

  void _remove(String keyword) {
    final next = _keywords.where((k) => k != keyword).toList();
    widget.controller.text = next.join(', ');
    widget.onChanged(widget.controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: AppSizes.controlHeight),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: palette.field,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: palette.controlBorder),
      ),
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final keyword in _keywords)
            _RemovableChip(
              label: keyword,
              tooltip: 'Удалить ключ',
              onRemove: () => _remove(keyword),
            ),
          IntrinsicWidth(
            child: TextField(
              controller: _inputController,
              focusNode: _focusNode,
              style: const TextStyle(fontSize: 12),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText:
                    _keywords.isEmpty
                        ? 'Введите ключи через запятую'
                        : 'Добавить…',
                hintStyle: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              onSubmitted: (value) {
                _add(value);
                _inputController.clear();
              },
              onChanged: (value) {
                if (!value.contains(',')) return;
                final parts = value.split(',');
                for (var i = 0; i < parts.length - 1; i++) {
                  _add(parts[i]);
                }
                _inputController.text = parts.last;
                _inputController.selection = TextSelection.fromPosition(
                  TextPosition(offset: _inputController.text.length),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RemovableChip extends StatelessWidget {
  final String label;
  final String tooltip;
  final VoidCallback onRemove;

  const _RemovableChip({
    required this.label,
    required this.tooltip,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: AppSizes.chipMinHeight),
      padding: const EdgeInsets.only(left: AppSpacing.sm, right: AppSpacing.xs),
      decoration: BoxDecoration(
        color: palette.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadius.chip),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: palette.text)),
          const SizedBox(width: AppSpacing.xs),
          AppTooltip(
            message: tooltip,
            child: SizedBox(
              width: AppSizes.chipRemoveHitArea,
              height: AppSizes.chipRemoveHitArea,
              child: SingleClickArea(
                onTap: onRemove,
                child: Icon(Icons.close, size: 13, color: palette.textMuted),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

List<String> _parseKeywords(String value) {
  return value
      .split(',')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();
}

const _choiceShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
};

/// Сегмент tri-state. Выбранный пункт отмечен галочкой, не только заливкой.
class _TriStateChoice extends StatefulWidget {
  final String label;
  final String semanticsLabel;
  final bool selected;
  final VoidCallback onSelected;

  const _TriStateChoice({
    super.key,
    required this.label,
    required this.semanticsLabel,
    required this.selected,
    required this.onSelected,
  });

  @override
  State<_TriStateChoice> createState() => _TriStateChoiceState();
}

class _TriStateChoiceState extends State<_TriStateChoice> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final fill =
        widget.selected
            ? palette.selectionSurface
            : (_hovered ? palette.surfaceHover : Colors.transparent);
    final borderColor =
        _focused
            ? palette.text
            : (widget.selected ? palette.selection : Colors.transparent);

    return FocusableActionDetector(
      shortcuts: _choiceShortcuts,
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onSelected();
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
        selected: widget.selected,
        inMutuallyExclusiveGroup: true,
        label: widget.semanticsLabel,
        onTap: widget.onSelected,
        excludeSemantics: true,
        child: SingleClickArea(
          onTap: widget.onSelected,
          child: SizedBox.expand(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(AppRadius.chip),
                border: Border.all(color: borderColor, width: AppStroke.focus),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            widget.selected ? FontWeight.w600 : FontWeight.w500,
                        color: palette.text,
                      ),
                    ),
                  ),
                  if (widget.selected)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Icon(Icons.check, size: 14, color: palette.text),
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

/// Выбор из меню. `null` снаружи — меню закрыли, [value] `null` — пустой пункт.
class _Picked<T> {
  final T? value;
  const _Picked(this.value);
}

class _AdobeCategoryField extends StatelessWidget {
  final int? value;
  final bool mixed;
  final ValueChanged<int?> onChanged;

  const _AdobeCategoryField({
    required this.value,
    required this.mixed,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final showMixed = mixed && value == null;
    final label =
        showMixed
            ? 'Разные значения'
            : (value == null
                ? 'Не выбрано'
                : (StockCategories.adobe[value] ?? '$value'));
    return _StockCategoryField(
      key: const Key('adobe-category-field'),
      label: label,
      mixed: showMixed,
      onTap: () {
        unawaited(
          _pickCategory<int>(
            context,
            options: StockCategories.adobe.keys.toList(),
            labelOf: (id) => StockCategories.adobe[id] ?? '$id',
            onChanged: onChanged,
          ),
        );
      },
    );
  }
}

/// Два слота. [options] — только имена категорий, без отдельных подписей.
class _ShutterstockCategorySlots extends StatelessWidget {
  final List<String> options;
  final List<String> selected;
  final bool mixed;
  final ValueChanged<List<String>> onChanged;

  const _ShutterstockCategorySlots({
    required this.options,
    required this.selected,
    required this.mixed,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final first = selected.isNotEmpty ? selected.first : null;
    final second = selected.length > 1 ? selected[1] : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ShutterstockSlot(
          fieldKey: const Key('shutterstock-category-slot-0'),
          value: first,
          mixed: mixed,
          options: options,
          onChanged: (value) {
            if (value == null) {
              onChanged([if (second != null) second]);
            } else if (second != null && second != value) {
              onChanged([value, second]);
            } else {
              onChanged([value]);
            }
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        _ShutterstockSlot(
          fieldKey: const Key('shutterstock-category-slot-1'),
          value: second,
          mixed: mixed && first == null,
          options: [
            for (final option in options)
              if (option != first) option,
          ],
          onChanged: (value) {
            if (first == null) {
              onChanged([if (value != null) value]);
            } else if (value == null || value == first) {
              onChanged([first]);
            } else {
              onChanged([first, value]);
            }
          },
        ),
      ],
    );
  }
}

class _ShutterstockSlot extends StatelessWidget {
  final Key fieldKey;
  final String? value;
  final bool mixed;
  final List<String> options;
  final ValueChanged<String?> onChanged;

  const _ShutterstockSlot({
    required this.fieldKey,
    required this.value,
    required this.mixed,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final showMixed = mixed && value == null;
    return _StockCategoryField(
      key: fieldKey,
      label: showMixed ? 'Разные значения' : (value ?? 'Не выбрано'),
      mixed: showMixed,
      onTap: () {
        unawaited(
          _pickCategory<String>(
            context,
            options: options,
            labelOf: (option) => option,
            onChanged: onChanged,
          ),
        );
      },
    );
  }
}

class _StockCategoryField extends StatelessWidget {
  final String label;
  final bool mixed;
  final VoidCallback onTap;

  const _StockCategoryField({
    super.key,
    required this.label,
    required this.mixed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SingleClickArea(
      onTap: onTap,
      child: InputDecorator(
        decoration: const InputDecoration(),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontStyle: mixed ? FontStyle.italic : FontStyle.normal,
                  color: mixed ? palette.warning : palette.text,
                ),
              ),
            ),
            Icon(Icons.arrow_drop_down, size: 20, color: palette.textMuted),
          ],
        ),
      ),
    );
  }
}

Future<void> _pickCategory<T>(
  BuildContext context, {
  required List<T> options,
  required String Function(T value) labelOf,
  required ValueChanged<T?> onChanged,
}) async {
  final choice = await showDialog<_Picked<T>>(
    context: context,
    builder: (dialogContext) {
      final palette = AppPalette.of(dialogContext);
      return AlertDialog(
        contentPadding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        content: SizedBox(
          width: 360,
          height: 360,
          child: ListView(
            children: [
              _categoryMenuRow(
                palette,
                label: 'Не выбрано',
                onTap: () => Navigator.pop(dialogContext, _Picked<T>(null)),
              ),
              for (final option in options)
                _categoryMenuRow(
                  palette,
                  label: labelOf(option),
                  onTap: () => Navigator.pop(dialogContext, _Picked<T>(option)),
                ),
            ],
          ),
        ),
      );
    },
  );
  if (choice == null || !context.mounted) return;
  onChanged(choice.value);
}

Widget _categoryMenuRow(
  AppPalette palette, {
  required String label,
  required VoidCallback onTap,
}) {
  return SingleClickArea(
    onTap: onTap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppSizes.controlHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: palette.text),
          ),
        ),
      ),
    ),
  );
}
