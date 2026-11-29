import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../core/database/database_helper.dart';
import '../domain/file_lock_models.dart';

/// Журнал намерения файловой операции. Каждая смена состояния пишется
/// отдельным запросом, чтобы обрыв процесса оставлял последнюю фиксацию,
/// а не повреждал таблицу каталога.
class FileOperationsJournal {
  FileOperationsJournal(this._helper);

  final DatabaseHelper _helper;

  Future<void> insert(FileOperationJournalEntry entry) async {
    final db = await _helper.database;
    await db.insert(
      'file_operations_journal',
      entry.toMap(),
      conflictAlgorithm: ConflictAlgorithm.abort,
    );
  }

  Future<void> setState(String id, FileOperationJournalState state) async {
    final db = await _helper.database;
    final updated = await db.update(
      'file_operations_journal',
      {
        'state': state.storageValue,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    if (updated == 0) {
      throw StateError('File operation journal entry not found: $id');
    }
  }

  Future<void> remove(String id) async {
    final db = await _helper.database;
    await db.delete(
      'file_operations_journal',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<FileOperationJournalEntry?> get(String id) async {
    final db = await _helper.database;
    final rows = await db.query(
      'file_operations_journal',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return FileOperationJournalEntry.fromMap(rows.first);
  }

  /// Записи, которые ещё не дошли до [FileOperationJournalState.committed].
  Future<List<FileOperationJournalEntry>> unfinished() async {
    final db = await _helper.database;
    final rows = await db.query(
      'file_operations_journal',
      where: 'state != ?',
      whereArgs: [FileOperationJournalState.committed.storageValue],
      orderBy: 'updated_at ASC',
    );
    return rows.map(FileOperationJournalEntry.fromMap).toList();
  }
}
