import 'dart:io';

import 'package:fc_native_video_thumbnail/fc_native_video_thumbnail.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pool/pool.dart';
import 'package:uuid/uuid.dart';

/// Кадры-превью видео для сетки: JPEG во временной папке, по одному на путь.
///
/// shortcut: кэш живёт до перезапуска и не замечает замену файла на месте;
/// ключевать по mtime/размеру, если это станет мешать.
class VideoThumbnailCache {
  static const _size = 512;

  static final Map<String, Future<String?>> _cache = {};
  static final _plugin = FcNativeVideoThumbnail();
  // Декодер 4K-видео тяжёлый: не больше двух кадров одновременно.
  static final _pool = Pool(2);
  static Future<Directory>? _dir;

  /// Путь к JPEG-кадру или null, если кадр получить не удалось.
  static Future<String?> load(String videoPath) => _cache.putIfAbsent(
    videoPath,
    () => _pool.withResource(() => _make(videoPath)),
  );

  static Future<Directory> _prepareDir() async {
    final dir = Directory(
      p.join((await getTemporaryDirectory()).path, 'stock_flow_video_thumbs'),
    );
    // Кадры прошлых запусков не переиспользуются, поэтому удаляются.
    if (await dir.exists()) await dir.delete(recursive: true);
    return dir.create(recursive: true);
  }

  static Future<String?> _make(String videoPath) async {
    try {
      final dir = await (_dir ??= _prepareDir());
      final dest = p.join(dir.path, '${const Uuid().v4()}.jpg');
      final ok = await _plugin.getVideoThumbnail(
        srcFile: videoPath,
        destFile: dest,
        width: _size,
        height: _size,
        format: 'jpeg',
        quality: 80,
      );
      return ok && await File(dest).exists() ? dest : null;
    } catch (_) {
      return null;
    }
  }
}
