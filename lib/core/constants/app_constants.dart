import 'package:path/path.dart' as p;

enum NavigationTab { workspace, uploads, analytics, settings }

class AppConstants {
  static const List<String> imageExtensions = ['.jpg', '.jpeg', '.png'];
  static const List<String> videoExtensions = [
    '.mp4',
    '.mov',
    '.avi',
    '.mkv',
    '.m4v',
    '.mpg',
  ];

  /// Контейнеры, которые сток принимает в очередь.
  static const List<String> adobeVideoExtensions = ['.mov', '.mp4', '.mpg'];
  static const List<String> shutterstockVideoExtensions = ['.mov', '.mp4'];

  /// Лимиты метаданных стоков. Экспорт CSV (T8/T9) берёт те же константы.
  static const int adobeMaxFilenameLength = 30;
  static const int adobeMaxTitleLength = 70;
  static const int adobeMinKeywords = 5;
  static const int shutterstockMinKeywords = 7;
  static const int shutterstockMinDescriptionLength = 5;
  static const int shutterstockMaxDescriptionLength = 200;
  static const int maxKeywords = 50;

  /// Лимиты одного файла профильного CSV (T8): иначе делить на части.
  /// Adobe Stock: меньше 1 МБ (10^6 байт) и не больше 5000 строк данных.
  static const int csvMaxRowsPerFile = 5000;
  static const int csvMaxFileBytes = 1000 * 1000;

  /// Лимиты видео перед очередью (T14). Байты десятичные: 1 ГБ = 10^9.
  /// Adobe ≤ 3,9 ГБ, Shutterstock ≤ 10 ГБ, длительность 5–60 с включительно.
  static const int adobeMaxVideoBytes = 3900000000;
  static const int shutterstockMaxVideoBytes = 10000000000;
  static const double minVideoDurationSeconds = 5;
  static const double maxVideoDurationSeconds = 60;

  /// Кадры без предупреждения. Вертикальная ориентация — тот же размер.
  static const List<(int, int)> standardVideoResolutions = [
    (1920, 1080),
    (2048, 1080),
    (3840, 2160),
    (4096, 2160),
    (7680, 4320),
  ];

  /// 23.976 / 29.97 / 59.94 — номиналы NTSC; допуск покрывает 23.98 и 24000/1001.
  static const List<double> standardVideoFrameRates = [
    23.976,
    24,
    25,
    29.97,
    30,
    50,
    59.94,
    60,
  ];
  static const double videoFrameRateTolerance = 0.015;

  /// Подстроки кодека (без регистра): H.264, HEVC, ProRes, Photo-JPEG, MPEG-2.
  static const List<String> standardVideoCodecMarkers = [
    'h264',
    'h.264',
    'x264',
    'avc',
    'hevc',
    'h265',
    'h.265',
    'x265',
    'hvc1',
    'hev1',
    'prores',
    'apcn',
    'apch',
    'apcs',
    'apco',
    'ap4h',
    'ap4x',
    'mjpeg',
    'jpeg',
    'mpeg2',
    'mpeg-2',
  ];

  static bool isVideo(String path) {
    final ext = p.extension(path).toLowerCase();
    return videoExtensions.contains(ext);
  }

  static bool isImage(String path) {
    final ext = p.extension(path).toLowerCase();
    return imageExtensions.contains(ext);
  }
}
