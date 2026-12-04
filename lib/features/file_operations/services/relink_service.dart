import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/database/database_helper.dart';
import '../../../models/app_file.dart';
import '../data/file_lock_manager.dart';
import '../domain/file_fingerprint.dart';
import '../domain/trash_exceptions.dart';

const missingFileSignatureMessage =
    'Для этой записи нет сохранённой сигнатуры. Одинакового имени недостаточно.';

class RelinkComparison {
  final String oldPath;
  final String candidatePath;
  final FileFingerprint? stored;
  final FileFingerprint? candidate;
  final String? storedEncoded;
  final String? blocker;

  const RelinkComparison({
    required this.oldPath,
    required this.candidatePath,
    required this.stored,
    required this.candidate,
    required this.storedEncoded,
    this.blocker,
  });

  bool? get extensionMatches => _factor(
    (saved, found) =>
        saved.extension.toLowerCase() == found.extension.toLowerCase(),
  );

  bool? get sizeMatches => _factor((saved, found) => saved.size == found.size);

  bool? get dateMatches =>
      _factor((saved, found) => saved.sameDate(found));

  bool? get hashMatches => _factor((saved, found) => saved.hash == found.hash);

  bool get matches =>
      blocker == null &&
      stored != null &&
      candidate != null &&
      stored!.matches(candidate!);

  bool? _factor(bool Function(FileFingerprint saved, FileFingerprint found) test) {
    final saved = stored;
    final found = candidate;
    if (saved == null || found == null) return null;
    return test(saved, found);
  }
}

class RelinkService {
  RelinkService(this._helper, this._locks);

  final DatabaseHelper _helper;
  final FileLockManager _locks;

  Future<RelinkComparison> inspect({
    required AppFile file,
    required String candidatePath,
  }) async {
    if (await File(file.path).exists()) {
      return _blocked(
        file,
        candidatePath,
        'Файл всё ещё находится по прежнему пути.',
      );
    }
    if (candidatePath == file.path) {
      return _blocked(
        file,
        candidatePath,
        'Выбран прежний путь, файла там нет.',
      );
    }

    final storedEncoded = await _helper.getFileFingerprint(file.id, file.path);
    FileFingerprint? stored;
    String? blocker;
    if (storedEncoded == null || storedEncoded.isEmpty) {
      blocker = missingFileSignatureMessage;
    } else {
      try {
        stored = FileFingerprint.decode(storedEncoded);
      } catch (_) {
        blocker = 'Сохранённая сигнатура повреждена. Связь не изменена.';
      }
    }

    final candidate = await FileFingerprint.read(candidatePath);
    if (candidate == null) {
      blocker ??= 'Не удалось прочитать выбранный файл.';
    }

    final other = await _helper.getFileByPath(candidatePath);
    if (other != null && other.id != file.id) {
      blocker ??= 'Этот файл уже связан с другой записью каталога.';
    }

    return RelinkComparison(
      oldPath: file.path,
      candidatePath: candidatePath,
      stored: stored,
      candidate: candidate,
      storedEncoded: storedEncoded,
      blocker: blocker,
    );
  }

  Future<String> apply(AppFile file, RelinkComparison comparison) async {
    if (!comparison.matches ||
        comparison.stored == null ||
        comparison.storedEncoded == null) {
      throw StateError(
        comparison.blocker ?? 'Сигнатура не совпала. Связь не изменена.',
      );
    }
    final decision = await _locks.canOperateOnFile(file.path);
    if (!decision.allowed) throw FileOperationBlocked(decision.message);

    final current = await _helper.getFileFingerprint(file.id, file.path);
    if (current != comparison.storedEncoded) {
      throw StateError('Запись каталога изменилась. Выберите файл заново.');
    }
    final fresh = await FileFingerprint.read(comparison.candidatePath);
    if (fresh == null || !comparison.stored!.matches(fresh)) {
      throw StateError('Выбранный файл изменился. Выберите его заново.');
    }
    final other = await _helper.getFileByPath(comparison.candidatePath);
    if (other != null && other.id != file.id) {
      throw StateError('Этот файл уже связан с другой записью каталога.');
    }

    final filename = p.basename(comparison.candidatePath);
    await _helper.relocateCatalogFile(
      id: file.id,
      path: comparison.candidatePath,
      filename: filename,
      expectedPath: file.path,
      expectedFingerprint: comparison.storedEncoded,
      newFingerprint: fresh.encode(),
    );
    return comparison.candidatePath;
  }

  RelinkComparison _blocked(AppFile file, String candidatePath, String blocker) {
    return RelinkComparison(
      oldPath: file.path,
      candidatePath: candidatePath,
      stored: null,
      candidate: null,
      storedEncoded: null,
      blocker: blocker,
    );
  }
}
