import 'dart:math' as math;
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stock_flow/core/state/editorial_state_provider.dart';
import 'package:stock_flow/core/state/files_provider.dart';
import 'package:stock_flow/core/state/settings_provider.dart';
import 'package:stock_flow/core/state/upload_queue_provider.dart';
import 'package:stock_flow/core/theme/app_theme.dart';
import 'package:stock_flow/core/theme/design_tokens.dart';
import 'package:stock_flow/features/generation/presentation/widgets/generation_editor_panel.dart';
import 'package:stock_flow/features/generation/presentation/widgets/generation_editorial_section.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';

/// Выключенные пилюли больше не выглядят включёнными, а подписи разделяют
/// происхождение «Создано ИИ» и редакционный тип.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const saturatedPurple = Color(0xFF7C3AED);
  const saturatedAmber = Color(0xFFD97706);
  const caption =
      'Создано ИИ — происхождение файла, а не генерация названия и ключей.';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<ProviderContainer> pumpSection(
    WidgetTester tester, {
    required bool light,
  }) async {
    final container = ProviderContainer(
      overrides: [
        filesProvider.overrideWith(_MemoryFiles.new),
        settingsProvider.overrideWith(_MemorySettings.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: light ? AppTheme.lightTheme : AppTheme.darkTheme,
          home: const Scaffold(
            body: GenerationEditorialSection(
              isMulti: false,
              selectedPaths: <String>{},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  BoxDecoration pillDecoration(WidgetTester tester, ValueKey<String> key) {
    final surface = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byKey(key),
        matching: find.byType(AnimatedContainer),
      ),
    );
    return surface.decoration! as BoxDecoration;
  }

  testWidgets('выключенные метки нейтральны и читаются в обеих темах', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      for (final light in [false, true]) {
        await pumpSection(tester, light: light);
        final palette = light ? AppPalette.light : AppPalette.dark;

        expect(find.text('Создано ИИ'), findsOneWidget);
        expect(find.text('Эдиториал'), findsOneWidget);
        expect(find.text('AI'), findsNothing);

        final ai = pillDecoration(tester, const ValueKey('content-type-ai'));
        final editorial = pillDecoration(
          tester,
          const ValueKey('content-type-editorial'),
        );
        for (final decoration in [ai, editorial]) {
          expect(decoration.color, palette.surfaceRaised);
          expect(decoration.boxShadow, anyOf(isNull, isEmpty));
          final border = decoration.border! as Border;
          expect(border.top.color, palette.controlBorder);
          expect(border.top.color, isNot(saturatedPurple));
          expect(border.top.color, isNot(saturatedAmber));
        }

        final aiLabel = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('content-type-ai')),
            matching: find.text('Создано ИИ'),
          ),
        );
        expect(aiLabel.style!.color, palette.text);
        expect(
          contrastRatio(palette.text, palette.surfaceRaised),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('content-type-ai')),
            matching: find.byIcon(Icons.check),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('content-type-editorial')),
            matching: find.byIcon(Icons.check),
          ),
          findsNothing,
        );

        expect(
          tester.getSemantics(
            find.bySemanticsLabel('Создано ИИ, происхождение файла'),
          ),
          isSemantics(
            label: 'Создано ИИ, происхождение файла',
            isButton: true,
            hasToggledState: true,
            isToggled: false,
            isFocusable: true,
          ),
        );
        expect(
          tester.getSemantics(
            find.bySemanticsLabel('Эдиториал, тип материала'),
          ),
          isSemantics(
            label: 'Эдиториал, тип материала',
            isButton: true,
            hasToggledState: true,
            isToggled: false,
          ),
        );
      }
    } finally {
      handle.dispose();
    }
  });

  testWidgets('включение «Создано ИИ» ставит галочку и не трогает эдиториал', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      final container = await pumpSection(tester, light: false);

      await tester.tap(find.byKey(const ValueKey('content-type-ai')));
      await tester.pumpAndSettle();

      final state = container.read(editorialStateProvider);
      expect(state.isAI, isTrue);
      expect(state.isEditorial, isFalse);

      final decoration = pillDecoration(
        tester,
        const ValueKey('content-type-ai'),
      );
      expect(decoration.color, AppPalette.dark.selectionSurface);
      expect(
        contrastRatio(AppPalette.dark.text, AppPalette.dark.selectionSurface),
        greaterThanOrEqualTo(4.5),
      );
      final check = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('content-type-ai')),
          matching: find.byIcon(Icons.check),
        ),
      );
      expect(check.color, AppPalette.dark.text);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('content-type-editorial')),
          matching: find.byIcon(Icons.check),
        ),
        findsNothing,
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Создано ИИ, происхождение файла'),
        ),
        isSemantics(isToggled: true, isButton: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Эдиториал, тип материала')),
        isSemantics(isToggled: false),
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('метка получает клавиатурный фокус и переключается пробелом', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      final container = await pumpSection(tester, light: false);

      await tabTo(tester, 'Создано ИИ, происхождение файла');
      final border =
          pillDecoration(tester, const ValueKey('content-type-ai')).border!
              as Border;
      expect(border.top.width, AppStroke.focus);
      expect(border.top.color, AppPalette.dark.text);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();

      expect(container.read(editorialStateProvider).isAI, isTrue);
      expect(container.read(editorialStateProvider).isEditorial, isFalse);
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Создано ИИ, происхождение файла'),
        ),
        isSemantics(isToggled: true, isFocused: true),
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('в batch заголовок группы отделяет происхождение от эдиториала', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      tester.view.physicalSize = const Size(520, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final light in [false, true]) {
        await pumpPanel(tester, light: light);
        final palette = light ? AppPalette.light : AppPalette.dark;

        expect(find.text('Тип контента'), findsOneWidget);
        expect(find.text('Editorial'), findsNothing);
        expect(find.text('AI-тег'), findsNothing);
        expect(find.text('AI'), findsNothing);
        expect(find.text('Создано ИИ'), findsOneWidget);
        expect(find.text('Эдиториал'), findsWidgets);

        expect(
          contrastRatio(palette.textMuted, palette.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          tester.getSemantics(find.text('Тип контента')),
          isSemantics(label: 'Тип контента', isHeader: true),
        );

        final off = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.byKey(const ValueKey('editorial-false')),
            matching: find.byType(DecoratedBox),
          ),
        );
        final offDecoration = off.decoration as BoxDecoration;
        expect(offDecoration.color, Colors.transparent);
        expect((offDecoration.border! as Border).top.color, Colors.transparent);
        final offLabel = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('editorial-false')),
            matching: find.text('Выкл'),
          ),
        );
        expect(offLabel.style!.color, palette.text);
        expect(
          contrastRatio(palette.text, palette.field),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrastRatio(palette.text, palette.selectionSurface),
          greaterThanOrEqualTo(4.5),
        );

        expect(
          tester.getSemantics(
            find.bySemanticsLabel('Создано ИИ, происхождение файла: Не менять'),
          ),
          isSemantics(
            label: 'Создано ИИ, происхождение файла: Не менять',
            isButton: true,
            isSelected: true,
            isInMutuallyExclusiveGroup: true,
            isFocusable: true,
          ),
        );
        expect(
          tester.getSemantics(
            find.bySemanticsLabel('Эдиториал, тип материала: Выкл'),
          ),
          isSemantics(
            label: 'Эдиториал, тип материала: Выкл',
            isButton: true,
            isSelected: false,
            isInMutuallyExclusiveGroup: true,
          ),
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ai-keep')),
            matching: find.byIcon(Icons.check),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ai-true')),
            matching: find.byIcon(Icons.check),
          ),
          findsNothing,
        );

        if (light) continue;

        await tester.ensureVisible(find.byKey(const ValueKey('ai-true')));
        await tester.tap(find.byKey(const ValueKey('ai-true')));
        await tester.pumpAndSettle();

        expect(find.text('Дата съёмки'), findsNothing);
        expect(find.textContaining('Создано ИИ: включить'), findsOneWidget);
        expect(find.textContaining('Эдиториал: включить'), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ai-true')),
            matching: find.byIcon(Icons.check),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('editorial-keep')),
            matching: find.byIcon(Icons.check),
          ),
          findsOneWidget,
        );

        await tabTo(tester, 'Эдиториал, тип материала: Вкл');
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();

        expect(find.text('Дата съёмки'), findsOneWidget);
        expect(find.textContaining('Эдиториал: включить'), findsOneWidget);
        expect(find.textContaining('Создано ИИ: включить'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ai-true')),
            matching: find.byIcon(Icons.check),
          ),
          findsOneWidget,
        );
        expect(
          tester.getSemantics(
            find.bySemanticsLabel('Эдиториал, тип материала: Вкл'),
          ),
          isSemantics(isSelected: true, isFocused: true),
        );
      }

      await pumpPanel(tester, light: false, batch: false);
      expect(find.text(caption), findsOneWidget);
      final captionText = tester.widget<Text>(find.text(caption));
      expect(captionText.style!.color, AppPalette.dark.textMuted);
      expect(find.text('Создано ИИ'), findsOneWidget);
      expect(find.text('Эдиториал'), findsOneWidget);
    } finally {
      handle.dispose();
    }
  });
}

Future<void> tabTo(WidgetTester tester, String label) async {
  for (var i = 0; i < 40; i++) {
    final node = tester.getSemantics(find.bySemanticsLabel(label));
    if (node.flagsCollection.isFocused == Tristate.isTrue) return;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  fail('фокус не дошёл до «$label»');
}

Future<void> pumpPanel(
  WidgetTester tester, {
  required bool light,
  bool batch = true,
}) async {
  final title = TextEditingController();
  final description = TextEditingController();
  final keywords = TextEditingController();
  final hint = TextEditingController();
  addTearDown(title.dispose);
  addTearDown(description.dispose);
  addTearDown(keywords.dispose);
  addTearDown(hint.dispose);

  final container = ProviderContainer(
    overrides: [
      filesProvider.overrideWith(_MemoryFiles.new),
      settingsProvider.overrideWith(_MemorySettings.new),
      uploadQueueProvider.overrideWith(_MemoryQueue.new),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: light ? AppTheme.lightTheme : AppTheme.darkTheme,
        home: Scaffold(
          body: GenerationEditorPanel(
            key: ValueKey(light),
            selectedPaths:
                batch
                    ? const ['/tmp/a.png', '/tmp/b.png']
                    : const ['/tmp/a.png'],
            selectedFile: null,
            selectedLocalPath: null,
            hiddenSelectedCount: 0,
            titleController: title,
            descriptionController: description,
            keywordsController: keywords,
            metadataDirty: false,
            isBusy: false,
            isSaving: false,
            draftRevision: 0,
            batchInfo: BatchFieldInfo.empty,
            onClearSelection: () {},
            onSaveSingle: () {},
            onSingleChanged: () {},
            onApplyBatch: (_) {},
            onBatchDraftChanged: (_) {},
            aiHintController: hint,
            onGenerateAI: () {},
            onGenerateBatchAI: () {},
            onExportCsv: () {},
            onImportCsv: () {},
            onRunQc: () {},
            onQueue: () {},
            onSaveAllMetadata: () {},
            collapsed: false,
            onCollapsedChanged: (_) {},
            width: 400,
            onWidthChanged: (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

double contrastRatio(Color a, Color b) {
  final lighter = math.max(a.computeLuminance(), b.computeLuminance());
  final darker = math.min(a.computeLuminance(), b.computeLuminance());
  return (lighter + 0.05) / (darker + 0.05);
}

class _MemoryFiles extends FilesNotifier {
  @override
  Future<List<AppFile>> build() async => const [];
}

class _MemorySettings extends SettingsNotifier {
  @override
  Future<SettingsState> build() async => SettingsState();
}

class _MemoryQueue extends UploadQueueNotifier {
  @override
  Future<List<UploadJob>> build() async => const [];
}
