import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/design_tokens.dart';
import '../services/relink_service.dart';

enum RelinkDialogChoice { confirm, pickAnother }

Future<RelinkDialogChoice?> showRelinkDialog(
  BuildContext context,
  RelinkComparison comparison,
) {
  return showDialog<RelinkDialogChoice>(
    context: context,
    builder: (context) {
      final saved = comparison.stored;
      final found = comparison.candidate;
      final dateOnly = _dateOnlyMismatch(comparison);
      final palette = AppPalette.of(context);
      return AlertDialog(
        title: const Text('Указать новое расположение'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _ReasonBanner(comparison: comparison),
                const SizedBox(height: 12),
                _PathBlock(label: 'Прежний путь', path: comparison.oldPath),
                const SizedBox(height: 12),
                _PathBlock(
                  label: 'Выбранный файл',
                  path: comparison.candidatePath,
                ),
                if (saved != null && found != null) ...[
                  const SizedBox(height: 12),
                  _FactorLine(
                    label: 'Расширение',
                    left: saved.extension,
                    right: found.extension,
                    matches: comparison.extensionMatches,
                  ),
                  _FactorLine(
                    label: 'Размер',
                    left: '${saved.size} байт',
                    right: '${found.size} байт',
                    matches: comparison.sizeMatches,
                  ),
                  _FactorLine(
                    label: 'Дата изменения',
                    left: _stamp(saved.modifiedAt),
                    right: _stamp(found.modifiedAt),
                    matches: comparison.dateMatches,
                    warn: dateOnly,
                  ),
                  _FactorLine(
                    label: 'Хеш первых 64 КБ',
                    left: _short(saved.hash),
                    right: _short(found.hash),
                    matches: comparison.hashMatches,
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена'),
          ),
          if (!comparison.matches)
            TextButton(
              onPressed:
                  () =>
                      Navigator.of(context).pop(RelinkDialogChoice.pickAnother),
              child: const Text('Выбрать другой файл'),
            ),
          if (comparison.matches)
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: palette.primary,
                foregroundColor: palette.onPrimary,
              ),
              onPressed:
                  () => Navigator.of(context).pop(RelinkDialogChoice.confirm),
              child: const Text('Восстановить связь'),
            ),
        ],
      );
    },
  );
}

class _ReasonBanner extends StatelessWidget {
  final RelinkComparison comparison;

  const _ReasonBanner({required this.comparison});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final matched = comparison.matches;
    final dateOnly = _dateOnlyMismatch(comparison);
    final tone =
        matched
            ? palette.success
            : dateOnly
            ? palette.warning
            : palette.error;
    final icon =
        matched
            ? Icons.check_circle_outline
            : dateOnly
            ? Icons.schedule
            : Icons.error_outline;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(AppRadius.control),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _reason(comparison),
              style: TextStyle(
                color: palette.text,
                fontSize: 13,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PathBlock extends StatelessWidget {
  final String label;
  final String path;

  const _PathBlock({required this.label, required this.path});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(color: palette.textMuted, fontSize: 12, height: 1.3),
        ),
        const SizedBox(height: 2),
        SelectableText(
          path,
          style: TextStyle(color: palette.text, fontSize: 13, height: 1.35),
        ),
      ],
    );
  }
}

class _FactorLine extends StatelessWidget {
  final String label;
  final String left;
  final String right;
  final bool? matches;
  final bool warn;

  const _FactorLine({
    required this.label,
    required this.left,
    required this.right,
    required this.matches,
    this.warn = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final mismatched = matches == false;
    final tone = warn ? palette.warning : palette.error;
    final child = Text(
      '$label: $left и $right — ${matches == true ? 'совпало' : 'не совпало'}',
      style: TextStyle(color: palette.text, fontSize: 13, height: 1.35),
    );
    if (!mismatched) {
      return Padding(padding: const EdgeInsets.only(top: 4), child: child);
    }
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      child: child,
    );
  }
}

/// Дата сама по себе не доказывает другой файл: перенос может её сдвинуть.
bool _dateOnlyMismatch(RelinkComparison comparison) {
  if (comparison.blocker != null || comparison.matches) return false;
  return comparison.dateMatches == false &&
      comparison.extensionMatches == true &&
      comparison.sizeMatches == true &&
      comparison.hashMatches == true;
}

String _reason(RelinkComparison comparison) {
  final blocker = comparison.blocker;
  if (blocker != null) return blocker;
  if (comparison.matches) {
    return 'Сигнатура совпала. Путь изменится только после подтверждения.';
  }
  if (_dateOnlyMismatch(comparison)) {
    return 'Отличается только дата изменения. Это не доказывает, что файл другой.';
  }
  return 'Это другой файл. Совпадение имени не подтверждает связь.';
}

String _stamp(int millis) {
  final date = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} '
      '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
}

String _short(String hash) => hash.length <= 12 ? hash : hash.substring(0, 12);
