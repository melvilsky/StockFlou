import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class FileFingerprint {
  const FileFingerprint(this.extension, this.size, this.modifiedAt, this.hash);

  final String extension;
  final int size;
  final int modifiedAt;
  final String hash;

  /// Допуск даты из спецификации: перенос может сдвинуть метку меньше чем на секунду.
  static const dateToleranceMillis = 1000;

  String encode() => jsonEncode([extension, size, modifiedAt, hash]);

  factory FileFingerprint.decode(String value) {
    final fields = jsonDecode(value) as List<dynamic>;
    return FileFingerprint(
      fields[0] as String,
      fields[1] as int,
      fields[2] as int,
      fields[3] as String,
    );
  }

  bool sameDate(FileFingerprint other) =>
      (modifiedAt - other.modifiedAt).abs() <= dateToleranceMillis;

  bool matches(FileFingerprint other) =>
      extension.toLowerCase() == other.extension.toLowerCase() &&
      size == other.size &&
      sameDate(other) &&
      hash == other.hash;

  static Future<FileFingerprint?> read(String path) async {
    try {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final file = File(path);
      final before = await file.stat();
      if (before.size <= 0) return null;
      final handle = await file.open();
      try {
        final count = math.min(before.size, 64 * 1024);
        final bytes = await handle.read(count);
        final after = await file.stat();
        if (bytes.length != count ||
            before.size != after.size ||
            before.modified != after.modified ||
            before.changed != after.changed) {
          return null;
        }
        return FileFingerprint(
          p.extension(path).toLowerCase(),
          before.size,
          before.modified.millisecondsSinceEpoch,
          sha256.convert(bytes).toString(),
        );
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      return null;
    }
  }
}
