import 'dart:convert';

/// Имя без последнего расширения. `.gitignore` и `sunset` остаются как есть.
String fileStem(String filename) {
  final extension = fileExtension(filename);
  if (extension.isEmpty) return filename;
  return filename.substring(0, filename.length - extension.length);
}

/// Последнее расширение вместе с точкой. Пустая строка, если его нет.
String fileExtension(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot <= 0) return '';
  return filename.substring(dot);
}

/// `sunset.jpg` + 1 → `sunset (1).jpg`.
String filenameWithSuffix(String filename, int index) {
  return '${fileStem(filename)} ($index)${fileExtension(filename)}';
}

/// Имя одного файла, без пути. macOS не принимает `:`, `/` и нулевой байт.
bool isSafeFilename(String name) {
  if (name.isEmpty || name == '.' || name == '..') return false;
  if (name.contains('/') || name.contains(':') || name.contains('\x00')) {
    return false;
  }
  return utf8.encode(name).length <= 255;
}
