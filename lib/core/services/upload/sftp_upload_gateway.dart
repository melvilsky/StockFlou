import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../../../models/stock_credentials.dart';
import '../../../models/upload_job.dart';
import '../../state/upload_queue_schedule.dart';
import 'stock_upload_gateway.dart';

/// Блок для [SftpFile.writeBytes].
///
/// dartssh2 режет буфер на пакеты по 16 КБ и отправляет пачку сразу, а ответ
/// ждёт один раз. Отдельный await на каждый пакет давал ~65 тыс. RTT на 1 ГиБ.
const sftpWriteBlockSize = 256 * 1024;

/// Сколько блоков держать в полёте.
///
/// 4 × 256 КБ = 1 МБ и до 64 пакетов по 16 КБ — тот же потолок, что у
/// конвейера dartssh2. Смещения не пересекаются: AWS Transfer пишет по offset.
/// shortcut: на живом AWS Transfer не проверялось, урезать глубину, если сессия рвётся.
const sftpPipelineDepth = 4;

/// Доля шкалы 0.2…0.99, после которой отдаём [UploadProgressEvent]. Как в FTPS.
const sftpProgressStep = 0.02;

/// Если за это время прогресс сдвинулся меньше чем на [sftpProgressStep],
/// событие всё равно уходит — иначе на медленном канале шкала замирает.
const sftpProgressMinInterval = Duration(seconds: 1);

/// create + write + truncate: новая загрузка и чужой хвост не оставляют старые байты.
final sftpUploadOpenMode =
    SftpFileOpenMode.create |
    SftpFileOpenMode.write |
    SftpFileOpenMode.truncate;

/// create + write, без truncate и append: докачка пишет по смещению.
final sftpResumeOpenMode = SftpFileOpenMode.create | SftpFileOpenMode.write;

class SftpOpenPlan {
  final int offset;
  final SftpFileOpenMode mode;

  const SftpOpenPlan({required this.offset, required this.mode});
}

/// [resume] — повтор после обрыва: писать с размера удалённого файла.
/// Полная новая загрузка, пустой или отсутствующий файл, а также удалённый
/// файл длиннее локального — truncate и смещение 0.
///
/// shortcut: при равном размере байты не сверяются, повтор считается дописанным.
SftpOpenPlan sftpOpenPlan({
  required bool resume,
  required int localSize,
  int? remoteSize,
}) {
  if (localSize <= 0) {
    throw ArgumentError.value(localSize, 'localSize', 'must be positive');
  }
  if (remoteSize != null && remoteSize < 0) {
    throw ArgumentError.value(remoteSize, 'remoteSize', 'must be >= 0');
  }
  if (resume &&
      remoteSize != null &&
      remoteSize > 0 &&
      remoteSize <= localSize) {
    return SftpOpenPlan(offset: remoteSize, mode: sftpResumeOpenMode);
  }
  return SftpOpenPlan(offset: 0, mode: sftpUploadOpenMode);
}

/// null — файла нет или сервер не прислал размер. Иные ошибки SFTP пробрасываются.
///
/// shortcut: часть серверов отвечает failure, а не noSuchFile; такой повтор
/// падает, а не перезаписывает файл вслепую.
Future<int?> sftpRemoteFileSize(SftpClient sftp, String path) async {
  try {
    return (await sftp.stat(path)).size;
  } on SftpStatusError catch (error) {
    if (error.code == SftpStatusCode.noSuchFile) return null;
    rethrow;
  }
}

typedef SftpBlockWriter = Future<void> Function(Uint8List data, int offset);

/// Сколько последовательных окон RTT нужно, чтобы отправить [fileSize].
///
/// Пакеты одного блока уходят вместе (одно окно), соседние блоки перекрываются
/// на [pipelineDepth].
int sftpSequentialRoundTrips(
  int fileSize, {
  int blockSize = sftpWriteBlockSize,
  int pipelineDepth = sftpPipelineDepth,
}) {
  if (fileSize <= 0 || blockSize <= 0 || pipelineDepth <= 0) return 0;
  final blocks = (fileSize + blockSize - 1) ~/ blockSize;
  return (blocks + pipelineDepth - 1) ~/ pipelineDepth;
}

/// Прогресс передачи данных: 0.2 в начале, 0.99 когда файл дописан.
double sftpDataProgress(int bytesAcked, int fileSize) {
  if (fileSize <= 0 || bytesAcked >= fileSize) return 0.99;
  if (bytesAcked <= 0) return 0.2;
  return 0.2 + 0.79 * (bytesAcked / fileSize);
}

bool shouldEmitSftpUploadProgress({
  required double progress,
  required double lastReported,
  required bool complete,
  Duration? sinceLastEmit,
}) {
  if (complete) return true;
  if (progress - lastReported + 1e-9 >= sftpProgressStep) return true;
  return sinceLastEmit != null &&
      sinceLastEmit >= sftpProgressMinInterval &&
      progress > lastReported;
}

/// Режет [source] на блоки и пишет их по абсолютному смещению.
///
/// [source] — байты начиная с [startOffset]: этот префикс уже на сервере.
/// В полёте не больше [pipelineDepth] блоков. Наружу — число байт,
/// подтверждённых без дыр с начала файла, даже если ответы пришли не по порядку.
///
/// shortcut: докачка с точного размера stat, без отката на границу блока.
Stream<int> sftpPipelineAcks({
  required Stream<List<int>> source,
  required int fileSize,
  required SftpBlockWriter writeBlock,
  int blockSize = sftpWriteBlockSize,
  int pipelineDepth = sftpPipelineDepth,
  int startOffset = 0,
}) async* {
  if (blockSize <= 0) {
    throw ArgumentError.value(blockSize, 'blockSize', 'must be positive');
  }
  if (pipelineDepth <= 0) {
    throw ArgumentError.value(
      pipelineDepth,
      'pipelineDepth',
      'must be positive',
    );
  }
  if (startOffset < 0 || startOffset > fileSize) {
    throw ArgumentError.value(
      startOffset,
      'startOffset',
      'must be within the file',
    );
  }

  final inFlight = <Future<void>>[];
  final ackedLengths = <int, int>{};
  final pending = BytesBuilder(copy: false);
  var readOffset = startOffset;
  var contiguous = startOffset;
  Object? failure;
  StackTrace? failureStack;

  void enqueue(Uint8List block) {
    final offset = readOffset;
    readOffset += block.length;
    inFlight.add(() async {
      try {
        await writeBlock(block, offset);
        ackedLengths[offset] = block.length;
      } catch (error, stack) {
        failure ??= error;
        failureStack ??= stack;
      }
    }());
  }

  Future<int?> settleOldest() async {
    final before = contiguous;
    await inFlight.removeAt(0);
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack ?? StackTrace.empty);
    }
    while (ackedLengths.containsKey(contiguous)) {
      contiguous += ackedLengths.remove(contiguous)!;
    }
    return contiguous == before ? null : contiguous;
  }

  await for (final chunk in source) {
    if (chunk.isEmpty) continue;
    pending.add(chunk);
    while (pending.length >= blockSize) {
      final bytes = pending.takeBytes();
      enqueue(Uint8List.fromList(Uint8List.sublistView(bytes, 0, blockSize)));
      if (bytes.length > blockSize) {
        pending.add(Uint8List.sublistView(bytes, blockSize));
      }
      while (inFlight.length >= pipelineDepth) {
        final advanced = await settleOldest();
        if (advanced != null) yield advanced;
      }
    }
  }

  if (pending.isNotEmpty) {
    enqueue(pending.takeBytes());
  }
  while (inFlight.isNotEmpty) {
    final advanced = await settleOldest();
    if (advanced != null) yield advanced;
  }
  if (readOffset != fileSize) {
    throw Exception(
      'SFTP upload size mismatch: sent $readOffset of $fileSize bytes.',
    );
  }
}

class SftpUploadGateway implements StockUploadGateway {
  const SftpUploadGateway();

  @override
  Stream<UploadProgressEvent> upload({
    required UploadJob job,
    required StockCredentials credentials,
  }) async* {
    final host = StockCredentials.sanitizeHost(credentials.hostname);
    if (host.isEmpty) {
      throw Exception('Host is empty for ${job.stockKey}.');
    }
    if (credentials.username.trim().isEmpty) {
      throw Exception('Username is empty for ${job.stockKey}.');
    }

    final file = File(job.filePath);
    if (!await file.exists()) {
      throw Exception('File not found: ${job.filePath}');
    }
    final fileSize = await file.length();
    if (fileSize == 0) {
      throw Exception('File is empty: ${job.filePath}');
    }

    // Прогресс выше стартовых 5 % — повтор. Ниже по шкале не опускаемся,
    // иначе обрыв на рукопожатии сотрёт сигнал и следующая попытка затрёт файл.
    final resume = uploadShouldResume(job.progress);
    double shown(double progress) =>
        resume && progress < job.progress ? job.progress : progress;

    yield UploadProgressEvent(shown(0.01), message: 'Connecting to SFTP...');

    SSHClient? client;
    SftpFile? remoteFile;
    try {
      final socket = await SSHSocket.connect(
        host,
        22,
        timeout: const Duration(seconds: 10),
      );

      client = SSHClient(
        socket,
        username: credentials.username.trim(),
        onPasswordRequest: () => credentials.password.trim(),
      );

      yield UploadProgressEvent(shown(0.05), message: 'Authenticating...');
      await client.authenticated;
      yield UploadProgressEvent(
        shown(0.1),
        message: 'Authenticated. Opening SFTP...',
      );

      final sftp = await client.sftp();
      yield UploadProgressEvent(
        shown(0.15),
        message: 'SFTP session established.',
      );

      final remoteSize =
          resume ? await sftpRemoteFileSize(sftp, job.filename) : null;
      final plan = sftpOpenPlan(
        resume: resume,
        localSize: fileSize,
        remoteSize: remoteSize,
      );
      final opened = await sftp.open(job.filename, mode: plan.mode);
      remoteFile = opened;
      final uploadProgress = shown(sftpDataProgress(plan.offset, fileSize));
      yield UploadProgressEvent(
        uploadProgress,
        message: plan.offset > 0 ? 'Resuming upload...' : 'Uploading...',
      );

      var lastReported = uploadProgress;
      var lastEmitAt = DateTime.now();
      await for (final acked in sftpPipelineAcks(
        source: file.openRead(plan.offset),
        fileSize: fileSize,
        startOffset: plan.offset,
        writeBlock: (data, offset) => opened.writeBytes(data, offset: offset),
      )) {
        final progress = shown(sftpDataProgress(acked, fileSize));
        final now = DateTime.now();
        if (!shouldEmitSftpUploadProgress(
          progress: progress,
          lastReported: lastReported,
          complete: acked >= fileSize,
          sinceLastEmit: now.difference(lastEmitAt),
        )) {
          continue;
        }
        lastReported = progress;
        lastEmitAt = now;
        yield UploadProgressEvent(progress);
      }

      await opened.close();
      remoteFile = null;
      yield const UploadProgressEvent(1.0, message: 'Upload complete.');
    } finally {
      try {
        await remoteFile?.close();
      } catch (_) {}
      client?.close();
    }
  }
}
