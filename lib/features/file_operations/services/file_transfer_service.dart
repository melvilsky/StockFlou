import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/database/database_helper.dart';
import '../../../models/app_file.dart';
import '../../../models/workflow_status.dart';
import '../data/file_lock_manager.dart';
import '../data/file_operations_journal.dart';
import '../domain/file_lock_models.dart';
import '../domain/file_names.dart';
import '../domain/file_operation_plan.dart';
import '../domain/trash_exceptions.dart';

typedef CrossVolumeCheck = Future<bool> Function(String source, String target);
typedef ByteCopy = Future<void> Function(String from, String to);

class FileTransferService {
  FileTransferService(
    this._helper,
    this._journal,
    this._locks, {
    CrossVolumeCheck? crossVolume,
    ByteCopy? copyBytes,
    Uuid? uuid,
  }) : _crossVolume = crossVolume ?? pathsAreCrossVolume,
       _copyImpl = copyBytes ?? copyFileBytes,
       _uuid = uuid ?? const Uuid();

  final DatabaseHelper _helper;
  final FileOperationsJournal _journal;
  final FileLockManager _locks;
  final CrossVolumeCheck _crossVolume;
  final ByteCopy _copyImpl;
  final Uuid _uuid;

  Future<AppFile> duplicate(AppFile file) async {
    final directory = p.dirname(file.path);
    final preferred = p.join(
      directory,
      '${fileStem(file.filename)} copy${fileExtension(file.filename)}',
    );
    final target = await _freePath(preferred);
    return copy(file: file, targetPath: target);
  }

  Future<AppFile> copy({
    required AppFile file,
    required String targetPath,
  }) async {
    await _requireUnlocked(file.path);
    await _requireFreeTarget(targetPath, exceptId: null);
    final parent = Directory(p.dirname(targetPath));
    if (!await parent.exists()) {
      throw StateError('Папка назначения не найдена');
    }
    await _copyBytes(file.path, targetPath);
    final copyFile = file.copyWith(
      id: _uuid.v4(),
      path: targetPath,
      filename: p.basename(targetPath),
      workflowStatus: WorkflowStatus.newFile,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _helper.insertFile(copyFile);
    return copyFile;
  }

  Future<String> move({
    required AppFile file,
    required String targetDirectory,
  }) async {
    await _requireUnlocked(file.path);
    final targetPath = p.join(targetDirectory, file.filename);
    if (targetPath == file.path) return file.path;
    await _requireFreeTarget(targetPath, exceptId: file.id);
    final parent = Directory(targetDirectory);
    if (!await parent.exists()) {
      throw StateError('Папка назначения не найдена');
    }
    final cross = await _crossVolume(file.path, targetPath);
    if (!cross) {
      await File(file.path).rename(targetPath);
      try {
        await _helper.relocateCatalogFile(
          id: file.id,
          path: targetPath,
          filename: file.filename,
        );
      } catch (error) {
        if (await File(targetPath).exists()) {
          await File(targetPath).rename(file.path);
        }
        rethrow;
      }
      return targetPath;
    }
    return _moveAcrossVolumes(file, targetPath);
  }

  Future<String> _moveAcrossVolumes(AppFile file, String targetPath) async {
    final plan = FileTransferPlan(
      sourcePath: file.path,
      targetPath: targetPath,
      crossVolume: true,
    );
    final entry = FileOperationJournalEntry(
      id: _uuid.v4(),
      operationType: FileOperationType.moveCrossVolume,
      sourcePath: file.path,
      targetPath: targetPath,
      appFileId: file.id,
      state: FileOperationJournalState.prepared,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _journal.insert(entry);
    await _journal.setState(entry.id, FileOperationJournalState.copying);
    await _copyBytes(file.path, plan.tempPath);
    await _requireSameBytes(file.path, plan.tempPath);
    await File(plan.tempPath).rename(targetPath);
    await _helper.relocateCatalogFile(
      id: file.id,
      path: targetPath,
      filename: p.basename(targetPath),
    );
    await _journal.setState(entry.id, FileOperationJournalState.verified);
    await File(file.path).delete();
    await _journal.setState(entry.id, FileOperationJournalState.sourceDeleted);
    await _journal.setState(entry.id, FileOperationJournalState.committed);
    return targetPath;
  }

  Future<void> _requireUnlocked(String path) async {
    final decision = await _locks.canOperateOnFile(path);
    if (!decision.allowed) throw FileOperationBlocked(decision.message);
  }

  Future<void> _requireFreeTarget(String targetPath, {String? exceptId}) async {
    if (await File(targetPath).exists()) {
      throw StateError('Файл уже существует: ${p.basename(targetPath)}');
    }
    final other = await _helper.getFileByPath(targetPath);
    if (other != null && other.id != exceptId) {
      throw StateError('Имя уже есть в каталоге: ${p.basename(targetPath)}');
    }
  }

  Future<String> _freePath(String preferred) async {
    if (!await File(preferred).exists() &&
        await _helper.getFileByPath(preferred) == null) {
      return preferred;
    }
    final directory = p.dirname(preferred);
    final name = p.basename(preferred);
    for (var index = 1; index < 1000; index++) {
      final candidate = p.join(directory, filenameWithSuffix(name, index));
      if (await File(candidate).exists()) continue;
      if (await _helper.getFileByPath(candidate) != null) continue;
      return candidate;
    }
    throw StateError('Не удалось подобрать свободное имя');
  }

  Future<void> _copyBytes(String from, String to) => _copyImpl(from, to);

  Future<void> _requireSameBytes(String source, String copy) async {
    final sourceFile = File(source);
    final copyFile = File(copy);
    final sourceLength = await sourceFile.length();
    if (sourceLength != await copyFile.length()) {
      throw StateError('Копия не совпала по размеру');
    }
    final sourceBytes = sourceFile.openRead();
    final copyBytes = copyFile.openRead();
    final sourceIterator = StreamIterator(sourceBytes);
    final copyIterator = StreamIterator(copyBytes);
    try {
      while (true) {
        final hasSource = await sourceIterator.moveNext();
        final hasCopy = await copyIterator.moveNext();
        if (hasSource != hasCopy) {
          throw StateError('Копия не совпала по содержимому');
        }
        if (!hasSource) return;
        final left = sourceIterator.current;
        final right = copyIterator.current;
        if (left.length != right.length) {
          throw StateError('Копия не совпала по содержимому');
        }
        for (var i = 0; i < left.length; i++) {
          if (left[i] != right[i]) {
            throw StateError('Копия не совпала по содержимому');
          }
        }
      }
    } finally {
      await sourceIterator.cancel();
      await copyIterator.cancel();
    }
  }
}

Future<void> copyFileBytes(String from, String to) async {
  final sink = File(to).openWrite();
  try {
    await sink.addStream(File(from).openRead());
  } finally {
    await sink.close();
  }
}

/// Разные номера устройства — разные тома. Если это не узнать, перенос
/// идёт двухфазно: так обрыв не удаляет исходник до проверки копии.
Future<bool> pathsAreCrossVolume(String source, String target) async {
  final sourceId = await _deviceId(p.dirname(source));
  final targetId = await _deviceId(p.dirname(target));
  if (sourceId == null || targetId == null) return true;
  return sourceId != targetId;
}

Future<String?> _deviceId(String directory) async {
  try {
    final args =
        Platform.isMacOS ? ['-f', '%d', directory] : ['-c', '%d', directory];
    final result = await Process.run('stat', args);
    if (result.exitCode != 0) return null;
    final id = result.stdout.toString().trim();
    return id.isEmpty ? null : id;
  } catch (_) {
    return null;
  }
}
