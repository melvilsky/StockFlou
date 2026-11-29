import 'file_names.dart';

/// Шаблон нового имени без расширения: `{name}`, `{counter}`, `{date}`.
/// Расширение исходного файла дописывается отдельно и не меняется.
String applyRenameTemplate({
  required String pattern,
  required String originalFilename,
  required int counter,
  required DateTime date,
}) {
  final stem = fileStem(originalFilename);
  final extension = fileExtension(originalFilename);
  final dateText =
      '${date.year.toString().padLeft(4, '0')}'
      '${date.month.toString().padLeft(2, '0')}'
      '${date.day.toString().padLeft(2, '0')}';
  final body = pattern.replaceAllMapped(RegExp(r'\{(name|counter|date)\}'), (
    match,
  ) {
    return switch (match.group(1)) {
      'name' => stem,
      'counter' => '$counter',
      'date' => dateText,
      _ => match.group(0)!,
    };
  });
  final filename = '$body$extension';
  if (!isSafeFilename(filename)) {
    throw FormatException('Недопустимое имя файла: $filename');
  }
  return filename;
}
