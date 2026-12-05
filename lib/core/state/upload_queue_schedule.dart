import '../../models/upload_job.dart';
import '../constants/app_constants.dart';

/// Всего одновременно не больше трёх загрузок. Из них видео — не больше одного:
/// большой файл не должен делить канал ещё с двумя роликами.
const maxConcurrentUploads = 3;
const maxConcurrentVideos = 1;

/// Прогресс в SQLite пишется этим шагом, а не на каждый пакет.
const uploadProgressPersistStep = 0.05;

int uploadProgressPersistBucket(double progress) {
  final milli = (progress.clamp(0.0, 1.0) * 1000).round();
  return milli ~/ (uploadProgressPersistStep * 1000).round();
}

/// В базу — при смене статуса или когда прогресс перешёл следующий шаг (5 %).
/// Состояние для UI обновляется на каждое событие отдельно.
bool shouldPersistUploadJob(UploadJob previous, UploadJob next) {
  if (previous.status != next.status) return true;
  return uploadProgressPersistBucket(previous.progress) !=
      uploadProgressPersistBucket(next.progress);
}

/// Очередь ставит это на новый старт. Выше — передача уже шла, это повтор
/// той же задачи, а не новая загрузка файла с тем же именем.
/// С шагом записи прогресса в базу совпадает только число.
const uploadResumeProgressFloor = 0.05;

/// Повтор той же задачи. Ровно [uploadResumeProgressFloor] — ещё старт.
bool uploadShouldResume(double progress) =>
    progress > uploadResumeProgressFloor + 1e-9;

/// Пауза, повтор и восстановление оставляют прогресс у обоих протоколов:
/// по нему шлюз отличает докачку от новой загрузки.
double progressWhenUploadStops(UploadJob job) => job.progress;

/// Подпись в строке очереди. Пусто для фото и для статусов, где передача
/// не прервана паузой или ошибкой. Оба протокола докачивают видео.
String? videoRestartNote(UploadJob job) {
  if (!AppConstants.isVideo(job.filePath)) return null;
  return switch (job.status) {
    UploadJobStatus.paused => 'с места обрыва',
    UploadJobStatus.error => 'повтор с места',
    _ => null,
  };
}

/// Подсказка кнопки в строке очереди.
/// Видео обоих протоколов докачивается с места обрыва.
String uploadActionTooltip(UploadJob job) {
  final video = AppConstants.isVideo(job.filePath);
  return switch (job.status) {
    UploadJobStatus.uploading =>
      video ? 'Пауза — докачка с места обрыва' : 'Пауза',
    UploadJobStatus.paused =>
      video ? 'Продолжить с места обрыва' : 'Продолжить',
    UploadJobStatus.error => video ? 'Повторить с места обрыва' : 'Повторить',
    UploadJobStatus.pending => 'Убрать из очереди',
    _ => '',
  };
}

/// Окно, за которое считается скорость. Более частые события прогресса
/// только двигают долю файла, не дёргая оценку.
const uploadRateWindowMs = 1000;

class UploadRateSample {
  final int totalBytes;
  final double progress;
  final int atMs;
  final double bytesPerSecond;

  const UploadRateSample({
    required this.totalBytes,
    required this.progress,
    required this.atMs,
    required this.bytesPerSecond,
  });
}

/// Скорость по изменению прогресса. В базу не пишется.
/// Откат прогресса (пауза и старт заново) обнуляет оценку.
UploadRateSample advanceUploadRate({
  UploadRateSample? previous,
  required double progress,
  required int totalBytes,
  required int nowMs,
}) {
  final clamped = progress.clamp(0.0, 1.0);
  if (previous == null ||
      previous.totalBytes != totalBytes ||
      clamped + 1e-6 < previous.progress) {
    return UploadRateSample(
      totalBytes: totalBytes,
      progress: clamped,
      atMs: nowMs,
      bytesPerSecond: 0,
    );
  }
  final dt = nowMs - previous.atMs;
  if (dt < uploadRateWindowMs) {
    return UploadRateSample(
      totalBytes: totalBytes,
      progress: clamped,
      atMs: previous.atMs,
      bytesPerSecond: previous.bytesPerSecond,
    );
  }
  final instant = (clamped - previous.progress) * totalBytes * 1000 / dt;
  final speed =
      previous.bytesPerSecond <= 0
          ? instant
          : previous.bytesPerSecond * 0.6 + instant * 0.4;
  return UploadRateSample(
    totalBytes: totalBytes,
    progress: clamped,
    atMs: nowMs,
    bytesPerSecond: speed < 0 ? 0 : speed,
  );
}

int uploadSentBytes(double progress, int totalBytes) {
  if (totalBytes <= 0) return 0;
  final sent = (progress.clamp(0.0, 1.0) * totalBytes).round();
  return sent > totalBytes ? totalBytes : sent;
}

/// «340 / 1200 МБ · 8,4 МБ/с · осталось 1 мин 42 с». Пусто, если размер неизвестен.
String formatUploadTransferLine({
  required double progress,
  required int totalBytes,
  required double bytesPerSecond,
}) {
  if (totalBytes <= 0) return '';
  final sent = uploadSentBytes(progress, totalBytes);
  final sizes = '${_formatMb(sent)} / ${_formatMb(totalBytes)} МБ';
  if (bytesPerSecond < 1 || progress >= 1) return sizes;
  final speed = _formatSpeed(bytesPerSecond);
  final seconds = ((totalBytes - sent) / bytesPerSecond).round();
  if (seconds <= 0) return '$sizes · $speed';
  return '$sizes · $speed · ${_formatRemaining(seconds)}';
}

String _formatMb(int bytes) {
  final mb = bytes / (1024 * 1024);
  if (mb >= 10) return mb.round().toString();
  final text = mb.toStringAsFixed(1).replaceAll('.', ',');
  return text.endsWith(',0') ? text.substring(0, text.length - 2) : text;
}

String _formatSpeed(double bytesPerSecond) {
  final mb = bytesPerSecond / (1024 * 1024);
  return '${mb.toStringAsFixed(1).replaceAll('.', ',')} МБ/с';
}

String _formatRemaining(int seconds) {
  if (seconds < 60) return 'осталось $seconds с';
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final rest = seconds % 60;
  if (hours > 0) {
    return minutes == 0
        ? 'осталось $hours ч'
        : 'осталось $hours ч $minutes мин';
  }
  if (minutes < 10 && rest > 0) return 'осталось $minutes мин $rest с';
  return 'осталось $minutes мин';
}

/// Какие ожидающие задания стартовать сейчас.
/// Свободный слот видео забирает первое ожидающее видео, остаток — фото.
/// Иначе три фото в начале списка не пустят ролик, и лимит «1 видео + до 2 фото»
/// не выполнится.
List<UploadJob> selectJobsToStart(List<UploadJob> jobs) {
  var uploading = 0;
  var uploadingVideos = 0;
  for (final job in jobs) {
    if (job.status != UploadJobStatus.uploading) continue;
    uploading++;
    if (AppConstants.isVideo(job.filePath)) uploadingVideos++;
  }
  var slots = maxConcurrentUploads - uploading;
  if (slots <= 0) return const [];

  final pending = [
    for (final job in jobs)
      if (job.status == UploadJobStatus.pending) job,
  ];
  final selected = <UploadJob>[];
  if (uploadingVideos < maxConcurrentVideos) {
    for (final job in pending) {
      if (!AppConstants.isVideo(job.filePath)) continue;
      selected.add(job);
      slots--;
      break;
    }
  }
  for (final job in pending) {
    if (slots <= 0) break;
    if (AppConstants.isVideo(job.filePath)) continue;
    selected.add(job);
    slots--;
  }
  return selected;
}
