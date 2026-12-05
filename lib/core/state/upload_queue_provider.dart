import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../features/generation/domain/metadata_generation_operation.dart';
import '../../models/app_file.dart';
import '../../models/stock_credentials.dart';
import '../../models/upload_job.dart';
import '../../models/workflow_status.dart';
import '../constants/app_constants.dart';
import '../database/database_helper.dart';
import '../services/metadata_service.dart';
import '../services/upload/composite_upload_gateway.dart';
import 'files_provider.dart';
import 'settings_provider.dart';
import '../services/upload/stock_upload_gateway.dart';
import 'upload_queue_schedule.dart';

export 'upload_queue_schedule.dart';

final stockUploadGatewayProvider = Provider<StockUploadGateway>(
  (ref) => const CompositeUploadGateway(),
);

/// Задание, прерванное закрытием приложения, возвращается в очередь.
/// Прогресс остаётся у обоих протоколов: по нему повтор докачивает файл.
UploadJob resetInterruptedJob(UploadJob job) {
  if (job.status != UploadJobStatus.uploading) return job;
  return job.copyWith(
    status: UploadJobStatus.pending,
    progress: progressWhenUploadStops(job),
  );
}

String uploadSlot(String stockKey, String fileId) => '$stockKey|$fileId';

bool _occupiesSlot(UploadJob job) =>
    job.status == UploadJobStatus.pending ||
    job.status == UploadJobStatus.uploading ||
    job.status == UploadJobStatus.paused;

/// Пары «сток|файл», которые уже стоят в очереди или успешно загружены.
Set<String> queuedOrUploadedSlots(List<UploadJob> jobs) => {
  for (final job in jobs)
    if (_occupiesSlot(job) || job.status == UploadJobStatus.success)
      uploadSlot(job.stockKey, job.fileId),
};

/// Время создания самого нового задания (в очереди или успешного) на пару
/// «сток|файл».
Map<String, int> _newestLiveJobTime(List<UploadJob> jobs) {
  final newest = <String, int>{};
  for (final job in jobs) {
    if (!_occupiesSlot(job) && job.status != UploadJobStatus.success) continue;
    final slot = uploadSlot(job.stockKey, job.fileId);
    final known = newest[slot];
    if (known == null || job.createdAt > known) newest[slot] = job.createdAt;
  }
  return newest;
}

/// Ожидающее задание лишнее, если для того же файла и стока есть более новое
/// (в очереди или успешное): иначе один файл уйдёт на сток несколько раз.
/// Повторная отправка после успеха создаётся позже успеха и поэтому остаётся.
List<UploadJob> cancelSupersededPending(List<UploadJob> jobs) {
  final newest = _newestLiveJobTime(jobs);
  return [
    for (final job in jobs)
      job.status == UploadJobStatus.pending &&
              job.createdAt < newest[uploadSlot(job.stockKey, job.fileId)]!
          ? job.copyWith(status: UploadJobStatus.cancelled)
          : job,
  ];
}

/// Переносит ожидающие и приостановленные задания на новый путь.
/// Идущие, успешные, ошибочные и отменённые остаются как история.
/// Возвращает тот же список, если менять нечего.
List<UploadJob> relocateQueuedJobs(
  List<UploadJob> jobs,
  Map<String, String> pathChanges, {
  int? updatedAt,
}) {
  if (pathChanges.isEmpty) return jobs;
  final now = updatedAt ?? DateTime.now().millisecondsSinceEpoch;
  var changed = false;
  final next = <UploadJob>[];
  for (final job in jobs) {
    final target = pathChanges[job.filePath];
    final movable =
        target != null &&
        (job.status == UploadJobStatus.pending ||
            job.status == UploadJobStatus.paused);
    if (!movable) {
      next.add(job);
      continue;
    }
    changed = true;
    next.add(
      job.copyWith(
        filePath: target,
        filename: p.basename(target),
        updatedAt: now,
      ),
    );
  }
  return changed ? next : jobs;
}

/// Ошибки, после которых файл так и не попал на сток: без более нового
/// задания в очереди и без более новой успешной загрузки.
List<UploadJob> unresolvedErrors(List<UploadJob> jobs) {
  final newest = _newestLiveJobTime(jobs);
  return [
    for (final job in jobs)
      if (job.status == UploadJobStatus.error &&
          (newest[uploadSlot(job.stockKey, job.fileId)] ?? -1) <= job.createdAt)
        job,
  ];
}

class UploadQueueNotifier extends AsyncNotifier<List<UploadJob>> {
  final Map<String, int> _fileBytes = {};
  final Map<String, UploadRateSample> _rates = {};

  /// Размер и скорость текущей передачи. Только для статуса «идёт», в БД нет.
  String? uploadTransferLine(String jobId) {
    final job = _findById(jobId);
    if (job == null || job.status != UploadJobStatus.uploading) return null;
    final total = _fileBytes[jobId];
    if (total == null || total <= 0) return null;
    final line = formatUploadTransferLine(
      progress: job.progress,
      totalBytes: total,
      bytesPerSecond: _rates[jobId]?.bytesPerSecond ?? 0,
    );
    return line.isEmpty ? null : line;
  }

  void _rememberFileSize(String jobId, int bytes) {
    _fileBytes[jobId] = bytes;
    _rates.remove(jobId);
  }

  void _observeProgress(String jobId, double progress) {
    final total = _fileBytes[jobId];
    if (total == null || total <= 0) return;
    _rates[jobId] = advanceUploadRate(
      previous: _rates[jobId],
      progress: progress,
      totalBytes: total,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  void _dropTransfer(String jobId) {
    _fileBytes.remove(jobId);
    _rates.remove(jobId);
  }

  bool _processing = false;

  @override
  Future<List<UploadJob>> build() async {
    final jobs = await DatabaseHelper.instance.getUploadJobs();
    // После перезапуска «uploading» в базе никто не выполняет: без сброса такие
    // задания занимают все слоты, и очередь не стартует.
    final restored = [for (final job in jobs) resetInterruptedJob(job)];
    for (var i = 0; i < jobs.length; i++) {
      if (!identical(jobs[i], restored[i])) {
        await DatabaseHelper.instance.updateUploadJob(restored[i]);
      }
    }
    return restored;
  }

  /// Подхватывает пути, которые каталог уже записал в базу.
  /// Повторно в базу не пишет: история и идущая передача не трогаются.
  void noteRelocatedPaths(Map<String, String> pathChanges) {
    final current = state.value;
    if (current == null || pathChanges.isEmpty) return;
    final next = relocateQueuedJobs(current, pathChanges);
    if (identical(next, current)) return;
    state = AsyncData(next);
  }

  /// Ставит файлы в очередь на [stockKey] и запускает загрузку.
  /// Возвращает, сколько добавлено и сколько отсеяно (уже в очереди /
  /// не проходят фильтр тегов стока), чтобы UI не сообщал о мнимом успехе.
  Future<({int added, int alreadyQueued, int filteredByTags})> enqueueFiles({
    required List<AppFile> files,
    required String stockKey,
    required UploadProtocol protocol,
  }) async {
    var alreadyQueued = 0;
    var filteredByTags = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final jobs = <UploadJob>[];
    final settings = ref.read(settingsProvider).value;
    final inQueue = {
      for (final job in state.value ?? const <UploadJob>[])
        if (_occupiesSlot(job)) uploadSlot(job.stockKey, job.fileId),
    };

    for (final file in files) {
      if (!file.workflowStatus.canBeQueuedForUpload) continue;
      // Повторный клик не должен ставить тот же файл в очередь второй раз.
      if (!inQueue.add(uploadSlot(stockKey, file.id))) {
        alreadyQueued++;
        continue;
      }

      // Сток может не принимать Editorial или AI-контент.
      if (settings != null &&
          !settings.stockAcceptsTags(stockKey, [
            ...file.tags,
            if (file.isEditorial) AppTags.editorial,
          ])) {
        filteredByTags++;
        continue;
      }

      jobs.add(
        UploadJob(
          id: const Uuid().v4(),
          fileId: file.id,
          filePath: file.path,
          filename: file.filename,
          stockKey: stockKey,
          protocol: protocol,
          createdAt: now,
          updatedAt: now,
        ),
      );
      if (file.workflowStatus != WorkflowStatus.uploaded) {
        final ready = file.copyWith(
          workflowStatus: WorkflowStatus.readyToUpload,
        );
        await ref.read(filesProvider.notifier).updateFile(ready);
      }
    }

    final result = (
      added: jobs.length,
      alreadyQueued: alreadyQueued,
      filteredByTags: filteredByTags,
    );
    if (jobs.isEmpty) return result;

    final current = state.value ?? [];
    state = AsyncData([...jobs, ...current]);
    for (final job in jobs) {
      await DatabaseHelper.instance.insertUploadJob(job);
    }
    unawaited(processQueue());
    return result;
  }

  Future<void> processQueue() async {
    if (_processing) return;
    _processing = true;

    try {
      final before = state.value ?? const <UploadJob>[];
      final cleaned = cancelSupersededPending(before);
      state = AsyncData(cleaned);
      for (var i = 0; i < before.length; i++) {
        if (!identical(before[i], cleaned[i])) {
          await DatabaseHelper.instance.updateUploadJob(cleaned[i]);
        }
      }

      final jobs = state.value ?? const <UploadJob>[];
      final starting = selectJobsToStart(jobs);
      if (starting.isEmpty) return;

      final now = DateTime.now().millisecondsSinceEpoch;
      final currentJobs = List<UploadJob>.of(jobs);
      final launched = <UploadJob>[];
      for (final next in starting) {
        final idx = currentJobs.indexWhere((j) => j.id == next.id);
        if (idx == -1) continue;
        // Выше стартовых 5 % — повтор той же задачи, цифру не сбрасываем.
        final resume = uploadShouldResume(next.progress);
        final uploadingJob = next.copyWith(
          status: UploadJobStatus.uploading,
          progress: resume ? next.progress : uploadResumeProgressFloor,
          errorMessage: null,
          updatedAt: now,
        );
        currentJobs[idx] = uploadingJob;
        launched.add(uploadingJob);
      }
      if (launched.isEmpty) return;
      state = AsyncData(currentJobs);
      for (final uploadingJob in launched) {
        unawaited(_runJob(uploadingJob));
      }
    } finally {
      _processing = false;
    }
  }

  Future<void> pauseJob(String jobId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _patchJob(
      jobId,
      (job) => job.copyWith(
        status: UploadJobStatus.paused,
        progress: progressWhenUploadStops(job),
        updatedAt: now,
      ),
    );
  }

  Future<void> resumeJob(String jobId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _patchJob(
      jobId,
      (job) => job.copyWith(
        status: UploadJobStatus.pending,
        progress: progressWhenUploadStops(job),
        updatedAt: now,
      ),
    );
    unawaited(processQueue());
  }

  Future<void> cancelJob(String jobId) async {
    await _patchJob(
      jobId,
      (job) => job.copyWith(
        status: UploadJobStatus.cancelled,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> retryJob(String jobId) async {
    await _patchJob(
      jobId,
      (job) => job.copyWith(
        status: UploadJobStatus.pending,
        progress: progressWhenUploadStops(job),
        errorMessage: null,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    unawaited(processQueue());
  }

  /// Убирает из списка отменённые и ошибочные задания. Успешные остаются:
  /// по ним приложение знает, что файл уже загружен на сток.
  Future<void> clearInactive() async {
    final jobs = state.value ?? [];
    state = AsyncData([
      for (final job in jobs)
        if (job.status != UploadJobStatus.cancelled &&
            job.status != UploadJobStatus.error)
          job,
    ]);
    await DatabaseHelper.instance.clearInactiveJobs();
  }

  /// Ставит ожидающие задания стока на паузу; уже идущие загрузки доходят.
  Future<void> pauseStock(String stockKey) =>
      _moveStockJobs(stockKey, UploadJobStatus.pending, UploadJobStatus.paused);

  Future<void> resumeStock(String stockKey) async {
    await _moveStockJobs(
      stockKey,
      UploadJobStatus.paused,
      UploadJobStatus.pending,
    );
    unawaited(processQueue());
  }

  Future<void> _moveStockJobs(
    String stockKey,
    UploadJobStatus from,
    UploadJobStatus to,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final before = state.value ?? const <UploadJob>[];
    final after = [
      for (final job in before)
        job.stockKey == stockKey && job.status == from
            ? job.copyWith(
              status: to,
              progress:
                  to == UploadJobStatus.pending
                      ? progressWhenUploadStops(job)
                      : job.progress,
              updatedAt: now,
            )
            : job,
    ];
    state = AsyncData(after);
    for (var i = 0; i < before.length; i++) {
      if (!identical(before[i], after[i])) {
        await DatabaseHelper.instance.updateUploadJob(after[i]);
      }
    }
  }

  Future<void> retryJobs(Iterable<String> jobIds) async {
    for (final id in jobIds.toList()) {
      await retryJob(id);
    }
  }

  Future<void> cancelAll() async {
    final jobs = state.value ?? [];
    for (final job in jobs.where(
      (j) =>
          j.status == UploadJobStatus.pending ||
          j.status == UploadJobStatus.uploading ||
          j.status == UploadJobStatus.paused,
    )) {
      await cancelJob(job.id);
    }
  }

  Future<void> _runJob(UploadJob uploading) async {
    // We already updated state synchronously in processQueue, persist it to DB.
    await DatabaseHelper.instance.updateUploadJob(uploading);

    final credentials = _resolveCredentials(uploading.stockKey);
    if (credentials == null || credentials.isEmpty) {
      await _failJob(
        uploading,
        'Missing credentials for ${uploading.stockKey}.',
      );
      return;
    }

    try {
      await _ensureMetadataOnDisk(uploading);
      var fileBytes = 0;
      try {
        fileBytes = await File(uploading.filePath).length();
      } catch (_) {
        fileBytes = 0;
      }
      if (_findById(uploading.id)?.status == UploadJobStatus.uploading) {
        _rememberFileSize(uploading.id, fileBytes);
        _refreshQueueUi();
      }
      final gateway = ref.read(stockUploadGatewayProvider);
      await for (final event in gateway.upload(
        job: uploading,
        credentials: credentials,
      )) {
        final current = _findById(uploading.id);
        if (current == null || current.status != UploadJobStatus.uploading) {
          return;
        }
        _observeProgress(uploading.id, event.progress);
        await _replace(
          current.copyWith(
            progress: event.progress,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }

      final completed = _findById(uploading.id);
      if (completed == null || completed.status != UploadJobStatus.uploading) {
        return;
      }
      final success = completed.copyWith(
        status: UploadJobStatus.success,
        progress: 1,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await _replace(success);
      await _markFileUploaded(success.fileId);
    } catch (e) {
      await _failJob(uploading, e.toString());
    } finally {
      // Regardless of success/failure, trigger processQueue to pick up any pending jobs
      unawaited(processQueue());
    }
  }

  Future<void> _ensureMetadataOnDisk(UploadJob uploading) async {
    if (AppConstants.isVideo(uploading.filePath)) return;
    if (!File(uploading.filePath).existsSync()) return;
    final files = ref.read(filesProvider).value ?? const <AppFile>[];
    final file =
        files.where((f) => f.id == uploading.fileId).firstOrNull ??
        files.where((f) => f.path == uploading.filePath).firstOrNull;
    if (file == null) return;
    final hasMeta =
        (file.metadataTitle?.trim().isNotEmpty ?? false) ||
        (file.metadataKeywords?.trim().isNotEmpty ?? false);
    if (!hasMeta) return;

    var shootDate =
        file.isEditorial && file.editorialDate != null
            ? DateTime.fromMillisecondsSinceEpoch(file.editorialDate!)
            : null;
    if (file.isEditorial && shootDate == null) {
      final exif = await MetadataService.readExifLocationAndDate(file.path);
      shootDate = exif.date;
    }

    final titleToWrite = metadataTitleForWrite(
      title: file.metadataTitle,
      isEditorial: file.isEditorial,
      city: file.editorialCity,
      country: file.editorialCountry,
      editorialDateMillis: shootDate?.millisecondsSinceEpoch,
    );
    await MetadataService.writeMetadata(
      filePath: file.path,
      title: titleToWrite,
      keywords: file.metadataKeywords?.trim() ?? '',
      description: file.metadataDescription?.trim(),
      city: file.isEditorial ? (file.editorialCity?.trim() ?? '') : null,
      country: file.isEditorial ? (file.editorialCountry?.trim() ?? '') : null,
      shootDate: shootDate,
    );
  }

  Future<void> _markFileUploaded(String fileId) async {
    final files = ref.read(filesProvider).value ?? [];
    final file = files.where((f) => f.id == fileId).firstOrNull;
    if (file == null) return;
    await ref
        .read(filesProvider.notifier)
        .updateFile(file.copyWith(workflowStatus: WorkflowStatus.uploaded));
  }

  Future<void> _failJob(UploadJob base, String message) async {
    final latest = _findById(base.id) ?? base;
    await _replace(
      latest.copyWith(
        status: UploadJobStatus.error,
        errorMessage: message,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  StockCredentials? _resolveCredentials(String stockKey) {
    final settings = ref.read(settingsProvider).value;
    if (settings == null) return null;
    switch (stockKey) {
      case 'adobe':
        return settings.adobeCredentials;
      case 'shutterstock':
        return settings.shutterstockCredentials;
      default:
        return null;
    }
  }

  Future<void> _patchJob(
    String jobId,
    UploadJob Function(UploadJob) patch,
  ) async {
    final target = _findById(jobId);
    if (target == null) return;
    await _replace(patch(target));
  }

  UploadJob? _findById(String id) {
    final jobs = state.value ?? [];
    for (final job in jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  Future<void> _replace(UploadJob updated) async {
    final jobs = state.value ?? [];
    UploadJob? previous;
    for (final item in jobs) {
      if (item.id == updated.id) {
        previous = item;
        break;
      }
    }
    state = AsyncData([
      for (final item in jobs)
        if (item.id == updated.id) updated else item,
    ]);
    if (updated.status != UploadJobStatus.uploading) _dropTransfer(updated.id);
    if (previous != null && !shouldPersistUploadJob(previous, updated)) return;
    await DatabaseHelper.instance.updateUploadJob(updated);
  }

  void _refreshQueueUi() {
    final jobs = state.value;
    if (jobs == null) return;
    state = AsyncData(List<UploadJob>.of(jobs));
  }
}

final uploadQueueProvider =
    AsyncNotifierProvider<UploadQueueNotifier, List<UploadJob>>(
      UploadQueueNotifier.new,
    );

extension _IterableFirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
