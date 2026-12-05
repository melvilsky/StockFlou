import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/csv_metadata_service.dart';
import '../../../core/state/files_provider.dart';
import '../../../core/state/upload_queue_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/design_tokens.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/single_click_area.dart';
import '../../../models/app_file.dart';
import '../../../models/upload_job.dart';
import '../../../core/state/history_filter_provider.dart';
import '../../../core/state/active_stocks_provider.dart';

const _stocks = [('adobe', 'Adobe Stock'), ('shutterstock', 'Shutterstock')];

String _stockName(String key) =>
    _stocks.where((s) => s.$1 == key).firstOrNull?.$2 ?? key;

class HistoryScreen extends ConsumerWidget {
  final bool embedded;

  const HistoryScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final allJobs = ref.watch(uploadQueueProvider).value ?? const <UploadJob>[];
    final filter = ref.watch(historyFilterProvider);
    final activeStocks = ref.watch(activeStocksProvider);
    final queue = ref.read(uploadQueueProvider.notifier);

    final errors = unresolvedErrors(allJobs);
    List<UploadJob> withStatus(UploadJobStatus status) =>
        allJobs.where((j) => j.status == status).toList();
    final uploading = withStatus(UploadJobStatus.uploading);
    final waiting = [
      ...withStatus(UploadJobStatus.paused),
      ...withStatus(UploadJobStatus.pending),
    ];
    final done = withStatus(UploadJobStatus.success);

    final hasCleanable = allJobs.any(
      (j) =>
          j.status == UploadJobStatus.cancelled ||
          j.status == UploadJobStatus.error,
    );

    final entries = <Widget>[
      if (filter == UploadFilter.all || filter == UploadFilter.uploading)
        for (final job in uploading) _JobRow(job: job),
      if (filter == UploadFilter.all || filter == UploadFilter.error)
        for (final group in _groupErrors(errors)) ...[
          _ErrorGroupRow(
            message: group.key,
            count: group.value.length,
            onRetryAll: () => queue.retryJobs(group.value.map((j) => j.id)),
          ),
          // В общем списке одинаковые ошибки свёрнуты в одну строку.
          if (filter == UploadFilter.error)
            for (final job in group.value) _JobRow(job: job),
        ],
      if (filter == UploadFilter.all || filter == UploadFilter.pending)
        for (final job in waiting) _JobRow(job: job),
      if (filter == UploadFilter.success)
        for (final job in done) _JobRow(job: job),
      if (filter == UploadFilter.all && done.isNotEmpty)
        _DoneSummaryRow(
          count: done.length,
          onShow:
              () => ref
                  .read(historyFilterProvider.notifier)
                  .setFilter(UploadFilter.success),
        ),
    ];

    final counts = {
      UploadFilter.uploading: uploading.length,
      UploadFilter.pending: waiting.length,
      UploadFilter.success: done.length,
      UploadFilter.error: errors.length,
    };

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Padding(
        padding: const EdgeInsets.all(AppSizes.pagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (index, stock) in _stocks.indexed) ...[
                  if (index > 0) const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: _StockCard(
                      stockKey: stock.$1,
                      name: stock.$2,
                      jobs:
                          allJobs.where((j) => j.stockKey == stock.$1).toList(),
                      errorCount:
                          errors.where((j) => j.stockKey == stock.$1).length,
                      active: activeStocks.contains(stock.$1),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // Кнопка запускает только то, что уже стоит в очереди:
                // файлы добавляются кнопкой «В очередь» на вкладке «Файлы».
                AppTooltip(
                  message:
                      waiting.isEmpty
                          ? 'Очередь пуста. Выделите файлы на вкладке «Файлы» '
                              'и нажмите «В очередь».'
                          : 'Продолжить загрузку файлов из очереди.',
                  child: FilledButton.icon(
                    onPressed:
                        waiting.isEmpty
                            ? null
                            : () {
                              for (final stock in _stocks) {
                                queue.resumeStock(stock.$1);
                              }
                            },
                    icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                    label: Text(
                      waiting.isEmpty
                          ? 'Очередь пуста'
                          : 'Загрузить очередь (${waiting.length})',
                    ),
                  ),
                ),
                AppTooltip(
                  message:
                      'Снять с очереди всё, что ещё не загружено. '
                      'Успешные загрузки остаются в истории.',
                  child: TextButton.icon(
                    onPressed:
                        uploading.isEmpty && waiting.isEmpty
                            ? null
                            : queue.cancelAll,
                    icon: const Icon(Icons.cancel_outlined, size: 16),
                    label: const Text('Отменить все'),
                  ),
                ),
                AppTooltip(
                  message:
                      'Убрать из списка отменённые и ошибочные задания. '
                      'Загруженные остаются в истории.',
                  child: TextButton.icon(
                    onPressed: hasCleanable ? queue.clearInactive : null,
                    icon: const Icon(Icons.clear_all, size: 16),
                    label: const Text('Очистить ошибки и отменённые'),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                for (final item in UploadFilter.values)
                  _HistoryChip(
                    label:
                        counts[item] == null
                            ? item.label
                            : '${item.label} · ${counts[item]}',
                    icon: _filterIcon(item),
                    selected: filter == item,
                    tooltip: 'Показать: ${item.label}',
                    onTap:
                        () => ref
                            .read(historyFilterProvider.notifier)
                            .setFilter(item),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(AppRadius.control),
                  border: Border.all(
                    color: palette.border,
                    width: AppStroke.normal,
                  ),
                ),
                child:
                    entries.isEmpty
                        ? Center(
                          child: Text(
                            filter == UploadFilter.all
                                ? 'Очередь пуста. Отметьте стоки и нажмите «Загрузить на стоки».'
                                : 'Здесь пока ничего нет.',
                            style: TextStyle(color: palette.textMuted),
                          ),
                        )
                        : ListView.separated(
                          itemCount: entries.length,
                          separatorBuilder:
                              (_, __) =>
                                  Divider(height: 1, color: palette.border),
                          itemBuilder: (_, index) => entries[index],
                        ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  IconData _filterIcon(UploadFilter filter) {
    switch (filter) {
      case UploadFilter.all:
        return Icons.list;
      case UploadFilter.uploading:
        return Icons.upload;
      case UploadFilter.pending:
        return Icons.hourglass_empty;
      case UploadFilter.success:
        return Icons.check_circle_outline;
      case UploadFilter.error:
        return Icons.error_outline;
    }
  }
}

List<MapEntry<String, List<UploadJob>>> _groupErrors(List<UploadJob> errors) {
  final groups = <String, List<UploadJob>>{};
  for (final job in errors) {
    groups
        .putIfAbsent(job.errorMessage ?? 'Неизвестная ошибка', () => [])
        .add(job);
  }
  return groups.entries.toList();
}

/// Сводка по одному стоку: сколько загружено, что в очереди, пауза.
class _StockCard extends ConsumerWidget {
  const _StockCard({
    required this.stockKey,
    required this.name,
    required this.jobs,
    required this.errorCount,
    required this.active,
  });

  final String stockKey;
  final String name;
  final List<UploadJob> jobs;
  final int errorCount;
  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    int count(UploadJobStatus status) =>
        jobs.where((j) => j.status == status).length;
    final uploaded = count(UploadJobStatus.success);
    final uploading = count(UploadJobStatus.uploading);
    final pending = count(UploadJobStatus.pending);
    final paused = count(UploadJobStatus.paused);
    final total = uploaded + uploading + pending + paused;
    final queue = ref.read(uploadQueueProvider.notifier);

    final details = [
      if (uploading > 0) 'идёт $uploading',
      if (pending > 0) 'ждёт $pending',
      if (paused > 0) 'на паузе $paused',
    ];
    final uploadedVideos = CsvMetadataService.filesForSuccessfulStockVideos(
      stockKey: stockKey,
      jobs: jobs,
      catalog: ref.watch(filesProvider).value ?? const <AppFile>[],
    );

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(
          color: active ? palette.selection : palette.border,
          width: AppStroke.normal,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _HistoryChip(
                label: name,
                icon: Icons.cloud_outlined,
                checkbox: true,
                selected: active,
                tooltip: 'Загружать новые файлы на $name',
                onTap:
                    () => ref
                        .read(activeStocksProvider.notifier)
                        .toggle(stockKey),
              ),
              const Spacer(),
              if (paused > 0)
                IconButton(
                  tooltip: 'Продолжить загрузку на $name',
                  onPressed: () => queue.resumeStock(stockKey),
                  icon: const Icon(Icons.play_arrow, size: 18),
                )
              else
                IconButton(
                  tooltip: 'Поставить $name на паузу',
                  onPressed:
                      pending > 0 ? () => queue.pauseStock(stockKey) : null,
                  icon: const Icon(Icons.pause, size: 18),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            total == 0 ? 'Нет заданий' : 'Загружено $uploaded из $total',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: palette.text,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          LinearProgressIndicator(
            value: total == 0 ? 0 : uploaded / total,
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
            color: palette.success,
            backgroundColor: palette.surfaceRaised,
            semanticsLabel: 'Прогресс загрузки на $name',
          ),
          const SizedBox(height: AppSpacing.sm),
          Text.rich(
            TextSpan(
              style: TextStyle(fontSize: 12, color: palette.textMuted),
              children: [
                TextSpan(
                  text: details.isEmpty ? 'Очередь пуста' : details.join(' · '),
                ),
                if (errorCount > 0)
                  TextSpan(
                    text: ' · ошибок $errorCount',
                    style: TextStyle(
                      color: palette.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          AppTooltip(
            message:
                uploadedVideos.isEmpty
                    ? 'Нет успешно загруженных видео'
                    : 'CSV по загруженным видео на $name',
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed:
                    uploadedVideos.isEmpty
                        ? null
                        : () => _exportCsv(context, uploadedVideos),
                icon: const Icon(Icons.dataset_outlined, size: 16),
                label: const Text('Экспорт CSV'),
              ),
            ),
          ),
          if (stockKey == 'shutterstock')
            Text(
              CsvMetadataService.shutterstockPortalHint,
              style: TextStyle(fontSize: 11, color: palette.textMuted),
            ),
        ],
      ),
    );
  }

  Future<void> _exportCsv(BuildContext context, List<AppFile> files) async {
    final profile =
        stockKey == 'shutterstock'
            ? StockCsvProfile.shutterstock
            : StockCsvProfile.adobe;
    final document = CsvMetadataService.exportStockCsv(profile, files);
    if (!context.mounted) return;
    if (document.parts.isEmpty) {
      await _showReport(context, profile, const [], document.errors);
      return;
    }
    try {
      final location = await getSaveLocation(
        suggestedName:
            profile == StockCsvProfile.shutterstock
                ? 'shutterstock.csv'
                : 'adobe-stock.csv',
      );
      if (location == null || !context.mounted) return;
      final paths = await CsvMetadataService.writeStockCsv(
        document,
        location.path,
      );
      if (!context.mounted) return;
      await _showReport(context, profile, paths, document.errors);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить CSV: $error')),
      );
    }
  }

  Future<void> _showReport(
    BuildContext context,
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
}

/// Одинаковые ошибки одной строкой с повтором всей группы.
class _ErrorGroupRow extends StatelessWidget {
  const _ErrorGroupRow({
    required this.message,
    required this.count,
    required this.onRetryAll,
  });

  final String message;
  final int count;
  final VoidCallback onRetryAll;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return ListTile(
      leading: Icon(Icons.error_outline, color: palette.error),
      title: Text(
        'Не загружено файлов: $count',
        style: TextStyle(color: palette.text, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        message,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: palette.error, fontSize: 12),
      ),
      trailing: OutlinedButton.icon(
        onPressed: onRetryAll,
        icon: const Icon(Icons.refresh, size: 16),
        label: const Text('Повторить все'),
      ),
    );
  }
}

class _DoneSummaryRow extends StatelessWidget {
  const _DoneSummaryRow({required this.count, required this.onShow});

  final int count;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return ListTile(
      leading: Icon(Icons.check_circle_outline, color: palette.success),
      title: Text(
        'Загружено файлов: $count',
        style: TextStyle(color: palette.text),
      ),
      trailing: TextButton(onPressed: onShow, child: const Text('Показать')),
    );
  }
}

/// Компактный чип фильтра/переключателя в палитре приложения.
class _HistoryChip extends StatefulWidget {
  const _HistoryChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.tooltip,
    required this.onTap,
    this.checkbox = false,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final String tooltip;
  final VoidCallback onTap;

  /// Для переключателей (активные стоки) слева показывается чекбокс.
  final bool checkbox;

  @override
  State<_HistoryChip> createState() => _HistoryChipState();
}

class _HistoryChipState extends State<_HistoryChip> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final duration =
        MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : AppMotion.hover;
    final backgroundColor =
        widget.selected
            ? palette.selectionSurface
            : (_hovered ? palette.surfaceHover : palette.surfaceRaised);
    final borderColor = widget.selected ? palette.selection : palette.border;
    final foreground = widget.selected ? palette.text : palette.textMuted;
    final leadingIcon =
        widget.checkbox
            ? (widget.selected
                ? Icons.check_box
                : Icons.check_box_outline_blank)
            : widget.icon;

    return FocusableActionDetector(
      onShowHoverHighlight: (value) => setState(() => _hovered = value),
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: Semantics(
        container: true,
        excludeSemantics: true,
        button: true,
        selected: widget.selected,
        label: widget.label,
        onTap: widget.onTap,
        child: AppTooltip(
          message: widget.tooltip,
          child: SingleClickArea(
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: duration,
              curve: AppMotion.easing,
              height: AppSizes.chipMinHeight,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              decoration: BoxDecoration(
                color: backgroundColor,
                borderRadius: BorderRadius.circular(AppRadius.chip),
                border: Border.all(color: borderColor, width: AppStroke.normal),
              ),
              foregroundDecoration:
                  _focused
                      ? BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.chip),
                        border: Border.all(
                          color: palette.selection,
                          width: AppStroke.focus,
                        ),
                      )
                      : null,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    leadingIcon,
                    size: 14,
                    color:
                        widget.selected ? palette.selection : palette.textMuted,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    widget.label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight:
                          widget.selected ? FontWeight.w600 : FontWeight.w500,
                      height: 1.35,
                      color: foreground,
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

class _JobRow extends ConsumerWidget {
  const _JobRow({required this.job});

  final UploadJob job;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final queue = ref.read(uploadQueueProvider.notifier);
    final percent = (job.progress.clamp(0.0, 1.0) * 100).round();
    final restartNote = videoRestartNote(job);
    final transferLine = queue.uploadTransferLine(job.id);
    final (label, color) = switch (job.status) {
      UploadJobStatus.uploading => ('идёт $percent%', palette.selection),
      UploadJobStatus.paused => ('пауза', palette.warning),
      UploadJobStatus.success => ('загружено', palette.success),
      UploadJobStatus.error => ('ошибка', palette.error),
      UploadJobStatus.cancelled => ('отменено', palette.textMuted),
      UploadJobStatus.pending => ('ждёт', palette.textMuted),
    };
    final tooltip = uploadActionTooltip(job);
    final Widget? action = switch (job.status) {
      UploadJobStatus.uploading => IconButton(
        tooltip: tooltip,
        onPressed: () => queue.pauseJob(job.id),
        icon: const Icon(Icons.pause, size: 18),
      ),
      UploadJobStatus.paused => IconButton(
        tooltip: tooltip,
        onPressed: () => queue.resumeJob(job.id),
        icon: const Icon(Icons.play_arrow, size: 18),
      ),
      UploadJobStatus.error => IconButton(
        tooltip: tooltip,
        onPressed: () => queue.retryJob(job.id),
        icon: const Icon(Icons.refresh, size: 18),
      ),
      UploadJobStatus.pending => IconButton(
        tooltip: tooltip,
        onPressed: () => queue.cancelJob(job.id),
        icon: const Icon(Icons.close, size: 18),
      ),
      _ => null,
    };
    final showProgress =
        job.status == UploadJobStatus.uploading ||
        job.status == UploadJobStatus.paused;
    final showError =
        job.status == UploadJobStatus.error && job.errorMessage != null;
    // У видео на паузе шкала замирает на месте обрыва, а не крутится.
    final progressValue =
        job.status == UploadJobStatus.paused && restartNote != null
            ? job.progress.clamp(0.0, 1.0)
            : (job.progress <= 0 ? null : job.progress.clamp(0.0, 1.0));

    return ListTile(
      dense: true,
      title: Text(
        job.filename,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: palette.text),
      ),
      subtitle: Text.rich(
        TextSpan(
          style: TextStyle(
            fontSize: 12,
            height: 1.35,
            color: palette.textMuted,
          ),
          children: [
            TextSpan(text: '${_stockName(job.stockKey)} · '),
            TextSpan(
              text: label,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
            if (restartNote != null)
              TextSpan(
                text: ' · $restartNote',
                style: TextStyle(color: color, fontWeight: FontWeight.w600),
              ),
            if (transferLine != null) TextSpan(text: '\n$transferLine'),
            if (showError)
              TextSpan(
                text:
                    restartNote != null
                        ? '\n${job.errorMessage}'
                        : ' · ${job.errorMessage}',
              ),
          ],
        ),
        maxLines: transferLine != null || (restartNote != null && showError)
            ? 2
            : 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: SizedBox(
        width: 220,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (showProgress)
              Expanded(
                child: LinearProgressIndicator(
                  value: progressValue,
                  color: color,
                  backgroundColor: palette.surfaceRaised,
                  semanticsLabel:
                      restartNote == null
                          ? 'Прогресс ${job.filename}'
                          : 'Прогресс ${job.filename}, $restartNote',
                ),
              ),
            if (action != null) action,
          ],
        ),
      ),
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
