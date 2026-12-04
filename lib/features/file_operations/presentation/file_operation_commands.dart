import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../../core/database/database_helper.dart';
import '../../../models/app_file.dart';
import '../data/file_lock_manager.dart';
import '../data/file_operations_journal.dart';
import '../domain/file_operation_plan.dart';
import '../domain/trash_exceptions.dart';
import '../services/file_transfer_service.dart';
import '../services/relink_service.dart';
import '../services/rename_service.dart';
import '../services/trash_service.dart';
import 'relink_dialog.dart';
import 'rename_dialog.dart';

class FileOpOutcome {
  final String message;
  final bool isError;
  final Map<String, String> pathChanges;
  final Set<String> removedPaths;

  const FileOpOutcome({
    required this.message,
    required this.isError,
    required this.pathChanges,
    required this.removedPaths,
  });
}

class FileOperationCommands {
  FileOperationCommands({
    DatabaseHelper? database,
    Future<String?> Function()? pickRelinkFile,
  }) : helper = database ?? DatabaseHelper.instance,
       _pickRelinkFile = pickRelinkFile {
    _locks = FileLockManager(readUploadJobs: helper.getUploadJobs);
    _rename = RenameService(helper, _locks);
    _transfer = FileTransferService(
      helper,
      FileOperationsJournal(helper),
      _locks,
    );
    _trash = TrashService(helper, _locks);
    _relink = RelinkService(helper, _locks);
  }

  final DatabaseHelper helper;
  final Future<String?> Function()? _pickRelinkFile;
  late final FileLockManager _locks;
  late final RenameService _rename;
  late final FileTransferService _transfer;
  late final TrashService _trash;
  late final RelinkService _relink;

  Future<FileOpOutcome?> rename(
    BuildContext context,
    List<AppFile> files,
  ) async {
    if (files.isEmpty) return null;
    final pattern = await showRenamePatternDialog(
      context,
      initialPattern: '{name}',
      fileCount: files.length,
    );
    if (pattern == null || pattern.trim().isEmpty || !context.mounted) {
      return null;
    }
    try {
      final planned = await _rename.plan(files, pattern.trim());
      var resolution = CollisionResolution.skip;
      final collisions = [
        for (final item in planned)
          if (item.collides) p.basename(item.targetPath),
      ];
      if (collisions.isNotEmpty) {
        if (!context.mounted) return null;
        final choice = await showRenameCollisionDialog(
          context,
          names: collisions,
        );
        if (choice == null || choice == CollisionResolution.cancelAll) {
          return const FileOpOutcome(
            message: 'Переименование отменено',
            isError: false,
            pathChanges: {},
            removedPaths: {},
          );
        }
        resolution = choice;
      }
      final result = await _rename.apply(files, planned, resolution);
      return FileOpOutcome(
        message: result.message ?? 'Готово',
        isError: false,
        pathChanges: result.pathChanges,
        removedPaths: const {},
      );
    } catch (error) {
      return _failed('Не удалось переименовать', error);
    }
  }

  Future<FileOpOutcome?> duplicate(List<AppFile> files) async {
    return _each(
      files,
      (file) async {
        await _transfer.duplicate(file);
        return file.path;
      },
      success: (count) => 'Создано копий: $count',
      failure: 'Не удалось дублировать',
    );
  }

  /// shortcut: папка вне рабочих областей не получает security-scoped bookmark,
  /// перенос в неё внутри песочницы macOS может завершиться ошибкой доступа.
  Future<FileOpOutcome?> move(BuildContext context, List<AppFile> files) async {
    if (files.isEmpty) return null;
    final directory = await getDirectoryPath(confirmButtonText: 'Переместить');
    if (directory == null) return null;
    return _each(
      files,
      (file) => _transfer.move(file: file, targetDirectory: directory),
      success: (count) => 'Перемещено: $count',
      failure: 'Не удалось переместить',
    );
  }

  Future<FileOpOutcome?> relink(BuildContext context, AppFile file) async {
    try {
      final decision = await _locks.canOperateOnFile(file.path);
      if (!decision.allowed) throw FileOperationBlocked(decision.message);
      while (context.mounted) {
        final picked =
            _pickRelinkFile != null
                ? await _pickRelinkFile()
                : (await openFile(confirmButtonText: 'Выбрать'))?.path;
        if (picked == null || !context.mounted) return null;
        final comparison = await _relink.inspect(
          file: file,
          candidatePath: picked,
        );
        if (!context.mounted) return null;
        final choice = await showRelinkDialog(context, comparison);
        if (choice == RelinkDialogChoice.pickAnother) continue;
        if (choice != RelinkDialogChoice.confirm || !comparison.matches) {
          return null;
        }
        if (!context.mounted) return null;
        final target = await _relink.apply(file, comparison);
        return FileOpOutcome(
          message: 'Связь восстановлена',
          isError: false,
          pathChanges: {file.path: target},
          removedPaths: const {},
        );
      }
      return null;
    } catch (error) {
      return _failed('Не удалось указать расположение', error);
    }
  }

  Future<FileOpOutcome?> trash(
    BuildContext context,
    List<AppFile> files,
  ) async {
    if (files.isEmpty) return null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (context) => AlertDialog(
            title: const Text('Переместить в корзину?'),
            content: Text(
              files.length == 1
                  ? files.single.filename
                  : 'Файлов: ${files.length}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('В корзину'),
              ),
            ],
          ),
    );
    if (confirmed != true) return null;
    final removed = <String>{};
    Object? error;
    for (final file in files) {
      try {
        await _trash.trash(file);
        removed.add(file.path);
      } catch (caught) {
        error = caught;
        break;
      }
    }
    if (error == null) {
      return FileOpOutcome(
        message: 'В корзине: ${removed.length}',
        isError: false,
        pathChanges: const {},
        removedPaths: removed,
      );
    }
    return FileOpOutcome(
      message: 'Не удалось переместить в корзину: $error',
      isError: true,
      pathChanges: const {},
      removedPaths: removed,
    );
  }

  Future<FileOpOutcome> _each(
    List<AppFile> files,
    Future<String> Function(AppFile file) action, {
    required String Function(int count) success,
    required String failure,
  }) async {
    final changes = <String, String>{};
    var done = 0;
    Object? error;
    for (final file in files) {
      try {
        final target = await action(file);
        done++;
        if (target != file.path) changes[file.path] = target;
      } catch (caught) {
        error = caught;
        break;
      }
    }
    if (error == null) {
      return FileOpOutcome(
        message: success(done),
        isError: false,
        pathChanges: changes,
        removedPaths: const {},
      );
    }
    final failed = _failed(failure, error);
    return FileOpOutcome(
      message:
          changes.isEmpty
              ? failed.message
              : '${failed.message}. Уже выполнено: ${changes.length}',
      isError: true,
      pathChanges: changes,
      removedPaths: const {},
    );
  }

  FileOpOutcome _failed(String action, Object error) {
    final text =
        error is FileOperationBlocked || error is TrashUnavailableException
            ? error.toString()
            : error is StateError && error.message != null
            ? '$action: ${error.message}'
            : '$action: $error';
    return FileOpOutcome(
      message: text,
      isError: true,
      pathChanges: const {},
      removedPaths: const {},
    );
  }
}
