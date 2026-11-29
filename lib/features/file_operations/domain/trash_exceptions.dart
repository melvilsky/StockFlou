class TrashUnavailableException implements Exception {
  final String message;

  const TrashUnavailableException([
    this.message =
        'Системная корзина недоступна для данного носителя. Файл не был удалён.',
  ]);

  @override
  String toString() => message;
}

class FileOperationBlocked implements Exception {
  final String message;

  const FileOperationBlocked(this.message);

  @override
  String toString() => message;
}
