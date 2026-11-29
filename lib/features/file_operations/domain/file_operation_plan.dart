/// Куда переносится один файл и нужен ли двухфазный перенос между томами.
class FileTransferPlan {
  final String sourcePath;
  final String targetPath;
  final bool crossVolume;

  const FileTransferPlan({
    required this.sourcePath,
    required this.targetPath,
    required this.crossVolume,
  });

  String get tempPath => '$targetPath.sf_transfer_tmp';
}

enum CollisionResolution { skip, autoSuffix, cancelAll }

class PlannedRename {
  final String fileId;
  final String sourcePath;
  final String targetPath;
  final bool collides;

  const PlannedRename({
    required this.fileId,
    required this.sourcePath,
    required this.targetPath,
    required this.collides,
  });
}

class RenameApplyResult {
  final bool cancelled;
  final String? message;
  final Map<String, String> pathChanges;

  const RenameApplyResult({
    required this.cancelled,
    required this.pathChanges,
    this.message,
  });

  bool get changed => pathChanges.isNotEmpty;
}
