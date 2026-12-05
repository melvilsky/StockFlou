import 'package:path/path.dart' as p;

import '../../models/app_file.dart';
import '../../models/qc_report.dart';
import '../../models/video_tech_info.dart';
import '../constants/app_constants.dart';

class QcChecker {
  QcReport validateFile(
    AppFile file,
    String stockKey, {
    VideoTechInfo? videoTech,
  }) {
    final issues = <QcIssue>[];
    _checkContainer(file, stockKey, issues);
    _checkVideoTech(file, stockKey, videoTech, issues);
    _checkFilename(file, stockKey, issues);
    _checkTitle(file, stockKey, issues);
    _checkDescription(file, stockKey, issues);
    _checkKeywords(file, stockKey, issues);
    return QcReport(fileId: file.id, issues: issues);
  }

  void _checkContainer(AppFile file, String stockKey, List<QcIssue> issues) {
    final ext = _extension(file);
    if (AppConstants.imageExtensions.contains(ext)) return;
    if (!AppConstants.videoExtensions.contains(ext)) return;

    final allowed = switch (stockKey) {
      'adobe' => AppConstants.adobeVideoExtensions,
      'shutterstock' => AppConstants.shutterstockVideoExtensions,
      _ => null,
    };
    if (allowed == null || allowed.contains(ext)) return;

    final stockName = stockKey == 'adobe' ? 'Adobe Stock' : 'Shutterstock';
    issues.add(
      QcIssue(
        isError: true,
        message:
            'Container $ext is not accepted by $stockName '
            '(allowed: ${allowed.join(', ')})',
        field: 'Container',
      ),
    );
  }

  void _checkFilename(AppFile file, String stockKey, List<QcIssue> issues) {
    if (stockKey != 'adobe') return;
    final length = file.filename.length;
    if (length <= AppConstants.adobeMaxFilenameLength) return;
    issues.add(
      QcIssue(
        isError: true,
        message:
            'Filename must be at most ${AppConstants.adobeMaxFilenameLength} '
            'characters (found $length)',
        field: 'Filename',
      ),
    );
  }

  void _checkTitle(AppFile file, String stockKey, List<QcIssue> issues) {
    final title = file.metadataTitle?.trim() ?? '';
    if (title.isEmpty) {
      issues.add(
        const QcIssue(
          isError: true,
          message: 'Title is missing or empty',
          field: 'Title',
        ),
      );
      return;
    }
    if (stockKey == 'adobe' &&
        title.length > AppConstants.adobeMaxTitleLength) {
      issues.add(
        QcIssue(
          isError: true,
          message:
              'Title must be at most ${AppConstants.adobeMaxTitleLength} '
              'characters (found ${title.length})',
          field: 'Title',
        ),
      );
    }
  }

  void _checkDescription(AppFile file, String stockKey, List<QcIssue> issues) {
    final description = file.metadataDescription?.trim() ?? '';
    if (description.isEmpty) {
      issues.add(
        const QcIssue(
          isError: true,
          message: 'Description is missing or empty',
          field: 'Description',
        ),
      );
      return;
    }
    if (stockKey != 'shutterstock') return;
    final min = AppConstants.shutterstockMinDescriptionLength;
    final max = AppConstants.shutterstockMaxDescriptionLength;
    if (description.length < min || description.length > max) {
      issues.add(
        QcIssue(
          isError: true,
          message:
              'Description must be $min–$max characters '
              '(found ${description.length})',
          field: 'Description',
        ),
      );
    }
  }

  void _checkKeywords(AppFile file, String stockKey, List<QcIssue> issues) {
    final keywords =
        (file.metadataKeywords ?? '')
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
    final minKeywords = switch (stockKey) {
      'shutterstock' => AppConstants.shutterstockMinKeywords,
      _ => AppConstants.adobeMinKeywords,
    };
    if (keywords.length < minKeywords) {
      issues.add(
        QcIssue(
          isError: true,
          message:
              'At least $minKeywords keywords are required (found ${keywords.length})',
          field: 'Keywords',
        ),
      );
    } else if (keywords.length > AppConstants.maxKeywords) {
      issues.add(
        QcIssue(
          isError: false,
          message:
              'More than ${AppConstants.maxKeywords} keywords might be rejected '
              'by some agencies (found ${keywords.length})',
          field: 'Keywords',
        ),
      );
    }

    final uniqueKeywords = keywords.map((k) => k.toLowerCase().trim()).toSet();
    if (uniqueKeywords.length < keywords.length) {
      issues.add(
        const QcIssue(
          isError: false,
          message: 'Contains duplicate keywords',
          field: 'Keywords',
        ),
      );
    }
  }

  void _checkVideoTech(
    AppFile file,
    String stockKey,
    VideoTechInfo? tech,
    List<QcIssue> issues,
  ) {
    if (!AppConstants.videoExtensions.contains(_extension(file))) return;
    if (tech == null) {
      issues.add(
        const QcIssue(
          isError: false,
          message:
              'Video technical parameters were not read; '
              'size and duration were not checked',
          field: 'Video',
        ),
      );
      return;
    }
    _checkVideoSize(stockKey, tech, issues);
    _checkVideoDuration(tech, issues);
    _checkVideoResolution(tech, issues);
    _checkVideoFrameRate(tech, issues);
    _checkVideoCodec(tech, issues);
    _checkVideoAudio(tech, issues);
  }

  void _checkVideoSize(
    String stockKey,
    VideoTechInfo tech,
    List<QcIssue> issues,
  ) {
    final maxBytes = switch (stockKey) {
      'adobe' => AppConstants.adobeMaxVideoBytes,
      'shutterstock' => AppConstants.shutterstockMaxVideoBytes,
      _ => null,
    };
    if (maxBytes == null) return;
    final size = tech.fileSizeBytes;
    if (size == null) {
      issues.add(
        const QcIssue(
          isError: false,
          message: 'File size could not be read',
          field: 'File size',
        ),
      );
      return;
    }
    if (size <= maxBytes) return;
    final stockName = stockKey == 'adobe' ? 'Adobe Stock' : 'Shutterstock';
    issues.add(
      QcIssue(
        isError: true,
        message:
            'File exceeds $maxBytes bytes allowed for $stockName (found $size)',
        field: 'File size',
      ),
    );
  }

  void _checkVideoDuration(VideoTechInfo tech, List<QcIssue> issues) {
    final duration = tech.durationSeconds;
    if (duration == null) {
      issues.add(
        const QcIssue(
          isError: false,
          message: 'Duration could not be read',
          field: 'Duration',
        ),
      );
      return;
    }
    final min = AppConstants.minVideoDurationSeconds;
    final max = AppConstants.maxVideoDurationSeconds;
    if (duration >= min && duration <= max) return;
    issues.add(
      QcIssue(
        isError: true,
        message: 'Duration must be $min–$max s (found $duration)',
        field: 'Duration',
      ),
    );
  }

  void _checkVideoResolution(VideoTechInfo tech, List<QcIssue> issues) {
    final width = tech.width;
    final height = tech.height;
    if (width == null || height == null) {
      issues.add(
        const QcIssue(
          isError: false,
          message: 'Resolution could not be read',
          field: 'Resolution',
        ),
      );
      return;
    }
    if (_isStandardResolution(width, height)) return;
    issues.add(
      QcIssue(
        isError: false,
        message: 'Non-standard resolution ${width}x$height',
        field: 'Resolution',
      ),
    );
  }

  void _checkVideoFrameRate(VideoTechInfo tech, List<QcIssue> issues) {
    final fps = tech.fps;
    if (fps == null) {
      issues.add(
        const QcIssue(
          isError: false,
          message: 'Frame rate could not be read',
          field: 'Frame rate',
        ),
      );
      return;
    }
    if (_isStandardFrameRate(fps)) return;
    issues.add(
      QcIssue(
        isError: false,
        message: 'Non-standard frame rate $fps fps',
        field: 'Frame rate',
      ),
    );
  }

  void _checkVideoCodec(VideoTechInfo tech, List<QcIssue> issues) {
    final codec = tech.codec;
    if (codec == null) {
      issues.add(
        const QcIssue(
          isError: false,
          message: 'Codec could not be read',
          field: 'Codec',
        ),
      );
      return;
    }
    if (_isStandardCodec(codec)) return;
    issues.add(
      QcIssue(
        isError: false,
        message: 'Non-standard codec $codec',
        field: 'Codec',
      ),
    );
  }

  void _checkVideoAudio(VideoTechInfo tech, List<QcIssue> issues) {
    if (!tech.hasAudio) return;
    issues.add(
      const QcIssue(
        isError: false,
        message: 'Audio track is present and may be rejected',
        field: 'Audio',
      ),
    );
  }

  bool _isStandardResolution(int width, int height) {
    for (final size in AppConstants.standardVideoResolutions) {
      final matches =
          (width == size.$1 && height == size.$2) ||
          (width == size.$2 && height == size.$1);
      if (matches) return true;
    }
    return false;
  }

  bool _isStandardFrameRate(double fps) {
    final tolerance = AppConstants.videoFrameRateTolerance;
    for (final rate in AppConstants.standardVideoFrameRates) {
      if ((fps - rate).abs() <= tolerance) return true;
    }
    return false;
  }

  bool _isStandardCodec(String codec) {
    final normalized = codec.toLowerCase();
    for (final marker in AppConstants.standardVideoCodecMarkers) {
      if (normalized.contains(marker)) return true;
    }
    return false;
  }

  String _extension(AppFile file) {
    final fromPath = p.extension(file.path).toLowerCase();
    if (fromPath.isNotEmpty) return fromPath;
    return p.extension(file.filename).toLowerCase();
  }
}
