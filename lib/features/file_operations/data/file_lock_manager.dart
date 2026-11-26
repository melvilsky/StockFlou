import '../../../core/database/database_helper.dart';
import '../../../core/services/metadata_service.dart';
import '../../../models/upload_job.dart';
import '../domain/file_lock_models.dart';

typedef UploadJobsReader = Future<List<UploadJob>> Function();

/// Запрещает переименование, перенос и удаление, пока файл пишется ExifTool
/// или уходит на сток.
///
/// Запись метаданных учитывается только в этом процессе: вызывающий код
/// оборачивает запись в [beginMetadataWrite] и [endMetadataWrite].
/// Передача на сток читается из очереди (`UploadJobStatus.uploading`).
class FileLockManager {
  FileLockManager({UploadJobsReader? readUploadJobs})
    : _readUploadJobs =
          readUploadJobs ?? (() => DatabaseHelper.instance.getUploadJobs());

  final UploadJobsReader _readUploadJobs;
  final Map<String, int> _metadataWrites = {};

  void beginMetadataWrite(String path) {
    final key = _normalize(path);
    _metadataWrites[key] = (_metadataWrites[key] ?? 0) + 1;
  }

  void endMetadataWrite(String path) {
    final key = _normalize(path);
    final next = (_metadataWrites[key] ?? 0) - 1;
    if (next <= 0) {
      _metadataWrites.remove(key);
    } else {
      _metadataWrites[key] = next;
    }
  }

  Future<FileLockDecision> canOperateOnFile(String path) async {
    return _decide(_normalize(path), await _readUploadJobs());
  }

  /// false, если внутри [dirPath] есть хотя бы один заблокированный файл.
  Future<FileLockDecision> canOperateOnDirectory(String dirPath) async {
    final jobs = await _readUploadJobs();
    final candidates = <String>{
      for (final path in _metadataWrites.keys)
        if (_isInside(path, dirPath)) path,
      for (final path in MetadataService.activeWritePaths())
        if (_isInside(path, dirPath)) path,
      for (final job in jobs)
        if (job.status == UploadJobStatus.uploading &&
            _isInside(job.filePath, dirPath))
          _normalize(job.filePath),
    };
    if (candidates.isEmpty) return const FileLockDecision.allowed();

    final ordered = candidates.toList()..sort();
    final decision = _decide(ordered.first, jobs);
    return FileLockDecision.blocked(
      decision.reason,
      'Операция с папкой невозможна. ${decision.message}',
    );
  }

  FileLockDecision _decide(String path, List<UploadJob> jobs) {
    if (_metadataWrites.containsKey(path) || MetadataService.isWriting(path)) {
      return _blocked(path, FileLockReason.metadataWrite);
    }
    for (final job in jobs) {
      if (job.status == UploadJobStatus.uploading &&
          _normalize(job.filePath) == path) {
        return _blocked(path, FileLockReason.uploading, stockKey: job.stockKey);
      }
    }
    return const FileLockDecision.allowed();
  }

  FileLockDecision _blocked(
    String path,
    FileLockReason reason, {
    String? stockKey,
  }) {
    final name = _basename(path);
    final message = switch (reason) {
      FileLockReason.metadataWrite =>
        'Файл $name занят: выполняется запись метаданных. Дождитесь завершения.',
      FileLockReason.uploading =>
        'Файл $name занят: выполняется передача на ${_stockLabel(stockKey)}. '
            'Дождитесь завершения или приостановите загрузку.',
    };
    return FileLockDecision.blocked(reason, message);
  }
}

String _stockLabel(String? stockKey) {
  switch (stockKey) {
    case 'adobe':
      return 'Adobe Stock';
    case 'shutterstock':
      return 'Shutterstock';
    case null:
    case '':
      return 'сток';
    default:
      return stockKey;
  }
}

String _normalize(String path) {
  if (path.isEmpty) return '';
  if (RegExp(r'^/+$').hasMatch(path)) return '/';
  return path.replaceAll(RegExp(r'/+$'), '');
}

String _basename(String path) {
  final normalized = _normalize(path);
  final index = normalized.lastIndexOf('/');
  if (index < 0 || index == normalized.length - 1) return normalized;
  return normalized.substring(index + 1);
}

bool _isInside(String filePath, String dirPath) {
  final file = _normalize(filePath);
  final dir = _normalize(dirPath);
  if (file.isEmpty || dir.isEmpty || file == dir) return false;
  if (dir == '/') return file.startsWith('/');
  return file.startsWith('$dir/');
}
