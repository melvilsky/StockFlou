import 'dart:io';

import '../../../core/database/database_helper.dart';
import '../data/file_operations_journal.dart';
import '../domain/file_lock_models.dart';
import '../domain/file_operation_plan.dart';

/// Доделывает или откатывает незавершённый перенос между томами.
/// Исходный файл удаляется только после состояния verified.
class CrashRecoveryService {
  CrashRecoveryService(DatabaseHelper helper)
    : _journal = FileOperationsJournal(helper);

  final FileOperationsJournal _journal;

  Future<void> recover() async {
    final pending = await _journal.unfinished();
    for (final entry in pending) {
      if (entry.operationType != FileOperationType.moveCrossVolume) continue;
      final temp =
          FileTransferPlan(
            sourcePath: entry.sourcePath,
            targetPath: entry.targetPath,
            crossVolume: true,
          ).tempPath;
      switch (entry.state) {
        case FileOperationJournalState.prepared:
        case FileOperationJournalState.copying:
          final partial = File(temp);
          if (await partial.exists()) await partial.delete();
          await _journal.remove(entry.id);
        case FileOperationJournalState.verified:
        case FileOperationJournalState.sourceDeleted:
          final source = File(entry.sourcePath);
          if (await source.exists()) await source.delete();
          await _journal.setState(
            entry.id,
            FileOperationJournalState.committed,
          );
        case FileOperationJournalState.committed:
          break;
      }
    }
  }
}
