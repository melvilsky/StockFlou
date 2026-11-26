/// Почему файловую операцию нельзя начинать.
enum FileLockReason { metadataWrite, uploading }

/// Вид файловой операции. Журнал двухфазного переноса использует
/// [FileOperationType.moveCrossVolume].
enum FileOperationType { rename, move, copy, trash, moveCrossVolume }

extension FileOperationTypeX on FileOperationType {
  String get storageValue => switch (this) {
    FileOperationType.rename => 'rename',
    FileOperationType.move => 'move',
    FileOperationType.copy => 'copy',
    FileOperationType.trash => 'trash',
    FileOperationType.moveCrossVolume => 'move_cross_volume',
  };

  static FileOperationType parse(String value) {
    for (final type in FileOperationType.values) {
      if (type.storageValue == value) return type;
    }
    throw FormatException('Unknown file operation type: $value');
  }
}

/// Состояния двухфазного переноса между дисками:
/// prepared → copying → verified → source_deleted → committed.
enum FileOperationJournalState {
  prepared,
  copying,
  verified,
  sourceDeleted,
  committed,
}

extension FileOperationJournalStateX on FileOperationJournalState {
  String get storageValue => switch (this) {
    FileOperationJournalState.prepared => 'prepared',
    FileOperationJournalState.copying => 'copying',
    FileOperationJournalState.verified => 'verified',
    FileOperationJournalState.sourceDeleted => 'source_deleted',
    FileOperationJournalState.committed => 'committed',
  };

  static FileOperationJournalState parse(String value) {
    for (final state in FileOperationJournalState.values) {
      if (state.storageValue == value) return state;
    }
    throw FormatException('Unknown file operation state: $value');
  }
}

/// Ответ [FileLockManager]: операцию можно начинать или она заблокирована.
class FileLockDecision {
  final bool allowed;
  final FileLockReason? reason;
  final String message;

  const FileLockDecision.allowed()
    : allowed = true,
      reason = null,
      message = '';

  const FileLockDecision.blocked(this.reason, this.message) : allowed = false;
}

/// Строка журнала `file_operations_journal`.
class FileOperationJournalEntry {
  final String id;
  final FileOperationType operationType;
  final String sourcePath;
  final String targetPath;
  final String appFileId;
  final FileOperationJournalState state;
  final int updatedAt;

  const FileOperationJournalEntry({
    required this.id,
    required this.operationType,
    required this.sourcePath,
    required this.targetPath,
    required this.appFileId,
    required this.state,
    required this.updatedAt,
  });

  FileOperationJournalEntry copyWith({
    FileOperationJournalState? state,
    int? updatedAt,
  }) {
    return FileOperationJournalEntry(
      id: id,
      operationType: operationType,
      sourcePath: sourcePath,
      targetPath: targetPath,
      appFileId: appFileId,
      state: state ?? this.state,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object> toMap() {
    return {
      'id': id,
      'operation_type': operationType.storageValue,
      'source_path': sourcePath,
      'target_path': targetPath,
      'app_file_id': appFileId,
      'state': state.storageValue,
      'updated_at': updatedAt,
    };
  }

  factory FileOperationJournalEntry.fromMap(Map<String, Object?> map) {
    return FileOperationJournalEntry(
      id: map['id'] as String,
      operationType: FileOperationTypeX.parse(map['operation_type'] as String),
      sourcePath: map['source_path'] as String,
      targetPath: map['target_path'] as String,
      appFileId: map['app_file_id'] as String,
      state: FileOperationJournalStateX.parse(map['state'] as String),
      updatedAt: map['updated_at'] as int,
    );
  }
}
