import 'package:flutter/material.dart';

import '../domain/file_operation_plan.dart';

Future<String?> showRenamePatternDialog(
  BuildContext context, {
  required String initialPattern,
  required int fileCount,
}) {
  final controller = TextEditingController(text: initialPattern);
  return showDialog<String>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: Text(
          fileCount == 1 ? 'Переименовать' : 'Переименовать $fileCount файлов',
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Имя',
            helperText: '{name} {counter} {date}. Расширение сохранится.',
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Дальше'),
          ),
        ],
      );
    },
  );
}

Future<CollisionResolution?> showRenameCollisionDialog(
  BuildContext context, {
  required List<String> names,
}) {
  return showDialog<CollisionResolution>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: const Text('Такие имена уже есть'),
        content: Text(names.join('\n')),
        actions: [
          TextButton(
            onPressed:
                () => Navigator.of(context).pop(CollisionResolution.cancelAll),
            child: const Text('Отменить всё'),
          ),
          TextButton(
            onPressed:
                () => Navigator.of(context).pop(CollisionResolution.skip),
            child: const Text('Пропустить'),
          ),
          TextButton(
            onPressed:
                () => Navigator.of(context).pop(CollisionResolution.autoSuffix),
            child: const Text('Добавить (1)'),
          ),
        ],
      );
    },
  );
}
