import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/database/database_helper.dart';
import '../../../models/app_file.dart';
import '../data/file_lock_manager.dart';
import '../domain/file_names.dart';
import '../domain/file_operation_plan.dart';
import '../domain/rename_template.dart';
import '../domain/trash_exceptions.dart';

class RenameService {
  RenameService(this._helper, this._locks);

  final DatabaseHelper _helper;
  final FileLockManager _locks;

  Future<List<PlannedRename>> plan(
    List<AppFile> files,
    String pattern, {
    DateTime? date,
  }) async {
    final stamp = date ?? DateTime.now();
    final proposed = <PlannedRename>[];
    final counts = <String, int>{};
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final filename = applyRenameTemplate(
        pattern: pattern,
        originalFilename: file.filename,
        counter: i + 1,
        date: stamp,
      );
      final target = p.join(p.dirname(file.path), filename);
      counts[target] = (counts[target] ?? 0) + 1;
      proposed.add(
        PlannedRename(
          fileId: file.id,
          sourcePath: file.path,
          targetPath: target,
          collides: false,
        ),
      );
    }

    final resolved = <PlannedRename>[];
    for (final item in proposed) {
      final collides =
          counts[item.targetPath]! > 1 || await _takenByOther(item);
      resolved.add(
        PlannedRename(
          fileId: item.fileId,
          sourcePath: item.sourcePath,
          targetPath: item.targetPath,
          collides: collides,
        ),
      );
    }
    return resolved;
  }

  Future<RenameApplyResult> apply(
    List<AppFile> files,
    List<PlannedRename> planned,
    CollisionResolution resolution,
  ) async {
    if (planned.any((item) => item.collides) &&
        resolution == CollisionResolution.cancelAll) {
      return const RenameApplyResult(
        cancelled: true,
        pathChanges: {},
        message: 'Переименование отменено',
      );
    }

    final byId = {for (final file in files) file.id: file};
    final reserved = <String>{};
    final actions = <_RenameAction>[];
    for (final item in planned) {
      final file = byId[item.fileId];
      if (file == null) continue;
      if (item.targetPath == item.sourcePath) continue;
      if (item.collides && resolution == CollisionResolution.skip) continue;
      var target = item.targetPath;
      if (item.collides) {
        target = await _freePath(
          p.dirname(target),
          p.basename(target),
          reserved,
        );
      }
      reserved.add(target);
      actions.add(_RenameAction(file, target));
    }

    for (final action in actions) {
      final decision = await _locks.canOperateOnFile(action.file.path);
      if (!decision.allowed) {
        throw FileOperationBlocked(decision.message);
      }
    }

    final changes = <String, String>{};
    final parked = <_RenameAction>[];
    try {
      for (final action in actions) {
        final temp = _tempPath(action.file);
        await File(action.file.path).rename(temp);
        await _helper.relocateCatalogFile(
          id: action.file.id,
          path: temp,
          filename: p.basename(temp),
        );
        parked.add(action);
      }
      for (final action in parked) {
        final temp = _tempPath(action.file);
        await File(temp).rename(action.target);
        await _helper.relocateCatalogFile(
          id: action.file.id,
          path: action.target,
          filename: p.basename(action.target),
        );
        changes[action.file.path] = action.target;
      }
    } catch (error) {
      for (final action in parked.reversed) {
        if (changes.containsKey(action.file.path)) continue;
        final temp = _tempPath(action.file);
        final current =
            await File(temp).exists()
                ? temp
                : (await File(action.target).exists() ? action.target : null);
        if (current == null) continue;
        try {
          await File(current).rename(action.file.path);
          await _helper.relocateCatalogFile(
            id: action.file.id,
            path: action.file.path,
            filename: action.file.filename,
          );
        } catch (_) {}
      }
      rethrow;
    }

    return RenameApplyResult(
      cancelled: false,
      pathChanges: changes,
      message:
          changes.isEmpty
              ? 'Имена не изменились'
              : 'Переименовано: ${changes.length}',
    );
  }

  Future<bool> _takenByOther(PlannedRename item) async {
    if (item.targetPath == item.sourcePath) return false;
    if (await File(item.targetPath).exists()) return true;
    final other = await _helper.getFileByPath(item.targetPath);
    return other != null && other.id != item.fileId;
  }

  Future<String> _freePath(
    String directory,
    String filename,
    Set<String> reserved,
  ) async {
    for (var index = 1; index < 1000; index++) {
      final candidate = p.join(directory, filenameWithSuffix(filename, index));
      if (reserved.contains(candidate)) continue;
      if (await File(candidate).exists()) continue;
      final other = await _helper.getFileByPath(candidate);
      if (other != null) continue;
      return candidate;
    }
    throw StateError('Не удалось подобрать свободное имя для $filename');
  }

  String _tempPath(AppFile file) {
    return p.join(
      p.dirname(file.path),
      '.sf_rename_${file.id}${fileExtension(file.filename)}',
    );
  }
}

class _RenameAction {
  final AppFile file;
  final String target;

  _RenameAction(this.file, this.target);
}
