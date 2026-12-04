import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/theme/app_theme.dart';
import 'package:stock_flow/features/generation/presentation/widgets/generation_widgets.dart';
import 'package:stock_flow/models/workflow_status.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpCard(
    WidgetTester tester, {
    required double width,
    required WorkflowStatus status,
    required bool accessible,
    String filename = 'photo.jpg',
    bool light = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: light ? AppTheme.lightTheme : AppTheme.darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 360,
              child: GenerationGridCard(
                imagePath: '/tmp/stockflow-card-layout.jpg',
                filename: filename,
                isSelected: false,
                isAccessible: accessible,
                workflowStatus: status,
                onTap: () {},
                onMenu: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpTile(
    WidgetTester tester, {
    required double width,
    required WorkflowStatus status,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: GenerationFileListTile(
                imagePath: '/tmp/stockflow-card-layout.jpg',
                filename:
                    'very-long-catalog-name-that-must-stay-in-the-row.jpg',
                isSelected: false,
                isAccessible: false,
                workflowStatus: status,
                onTap: () {},
                onMenu: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectStatusFits(WidgetTester tester, String label) {
    final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  }

  testWidgets('статус карточки не обрезается на ширине рабочего стола', (
    tester,
  ) async {
    await pumpCard(
      tester,
      width: 252,
      status: WorkflowStatus.metadataReady,
      accessible: false,
    );
    expectStatusFits(tester, 'Метаданные готовы');
    final status = tester.getRect(find.text('Метаданные готовы'));
    final meta = tester.getRect(find.text('—'));
    expect(status.overlaps(meta), isFalse);

    await pumpCard(
      tester,
      width: 252,
      status: WorkflowStatus.submitted,
      accessible: true,
    );
    expectStatusFits(tester, 'Отправлен на проверку');
  });

  testWidgets('узкая и недоступная карточка не переполняются', (tester) async {
    const name =
        'nedostupnyy-ochen-dlinnyy-fayl-kotoryy-dolzhen-sokratitsya.jpg';
    await pumpCard(
      tester,
      width: 168,
      status: WorkflowStatus.metadataReady,
      accessible: false,
      filename: name,
      light: true,
    );
    expectStatusFits(tester, 'Метаданные готовы');
    expect(find.text('Файл недоступен'), findsOneWidget);
    final filename = tester.renderObject<RenderParagraph>(find.text(name));
    expect(filename.didExceedMaxLines, isTrue);
    expect(filename.size.width, lessThanOrEqualTo(168));
    expect(tester.takeException(), isNull);
  });

  testWidgets('строка списка отдаёт ширину статусу', (tester) async {
    await pumpTile(tester, width: 340, status: WorkflowStatus.metadataReady);
    expectStatusFits(tester, 'Метаданные готовы');
    await pumpTile(tester, width: 760, status: WorkflowStatus.metadataReady);
    expectStatusFits(tester, 'Метаданные готовы');
  });

  test('меню отсутствующего файла оставляет связь и выделение', () {
    final missing = _labels(
      fileActionMenuItems(inCatalog: true, fileOnDisk: false, selected: false),
    );
    expect(missing, ['Выделить файл', 'Указать новое расположение']);

    final selected = _labels(
      fileActionMenuItems(inCatalog: true, fileOnDisk: false, selected: true),
    );
    expect(selected, ['Снять выделение с файла', 'Указать новое расположение']);

    final present = _labels(
      fileActionMenuItems(inCatalog: true, fileOnDisk: true, selected: false),
    );
    expect(present, [
      'Открыть полностью',
      'Выделить файл',
      'Переименовать',
      'Дублировать',
      'Переместить',
      'В корзину',
    ]);
  });

  testWidgets('меню открывается у кнопки и закрывается с клавиатуры', (
    tester,
  ) async {
    const size = Size(420, 320);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final node = FocusNode();
    addTearDown(node.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomRight,
            child: Builder(
              builder:
                  (context) => IconButton(
                    focusNode: node,
                    tooltip: 'Действия с файлом',
                    onPressed:
                        () => showAnchoredFileMenu<String>(
                          anchor: context,
                          items: fileActionMenuItems(
                            inCatalog: true,
                            fileOnDisk: false,
                            selected: false,
                          ),
                        ),
                    icon: const Icon(Icons.more_horiz),
                  ),
            ),
          ),
        ),
      ),
    );

    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Указать новое расположение'), findsOneWidget);
    expect(find.text('Переименовать'), findsNothing);
    expect(find.text('Открыть полностью'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Указать новое расположение'), findsNothing);

    await tester.tap(find.byTooltip('Действия с файлом'));
    await tester.pumpAndSettle();
    final button = tester.getRect(find.byType(IconButton));
    final menuItems = find.byType(PopupMenuItem<String>);
    final menu = tester
        .getRect(menuItems.first)
        .expandToInclude(tester.getRect(menuItems.last));
    expect(menu.left, greaterThanOrEqualTo(0));
    expect(menu.top, greaterThanOrEqualTo(0));
    expect(menu.right, lessThanOrEqualTo(size.width + 1));
    expect(menu.bottom, lessThanOrEqualTo(size.height + 1));
    expect(menu.right, closeTo(button.right, 10));
    expect(menu.bottom, greaterThanOrEqualTo(button.top));
    for (final barrier in tester.widgetList<ModalBarrier>(
      find.byType(ModalBarrier),
    )) {
      final color = barrier.color;
      if (color != null) expect(color.a, lessThan(0.05));
    }
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('Выделить файл'), findsNothing);
  });

  testWidgets('успех ограничен по ширине и контрастен в обеих темах', (
    tester,
  ) async {
    for (final light in [false, true]) {
      for (final screen in [const Size(1584, 900), const Size(360, 640)]) {
        tester.view.physicalSize = screen;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: light ? AppTheme.lightTheme : AppTheme.darkTheme,
            home: Scaffold(
              body: Builder(
                builder:
                    (context) => TextButton(
                      onPressed: () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          successSnackBar(
                            context,
                            'Связь восстановлена\nПуть обновлён',
                          ),
                        );
                      },
                      child: const Text('показать'),
                    ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('показать'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 750));
        final bar = tester.widget<SnackBar>(find.byType(SnackBar));
        final text = tester.widget<Text>(
          find.textContaining('Связь восстановлена'),
        );
        final paintedBar = find.descendant(
          of: find.byType(SnackBar),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Material && widget.color == bar.backgroundColor,
          ),
        );
        final width = tester.getSize(paintedBar).width;
        expect(width, lessThanOrEqualTo(420));
        expect(width, lessThanOrEqualTo(screen.width - 31));
        expect(width, greaterThan(200));
        expect(
          tester.getSize(find.textContaining('Связь восстановлена')).height,
          greaterThan(24),
        );
        expect(
          _contrast(text.style!.color!, bar.backgroundColor!),
          greaterThanOrEqualTo(4.5),
        );
        ScaffoldMessenger.of(
          tester.element(find.byType(Scaffold)),
        ).hideCurrentSnackBar();
        await tester.pump(const Duration(milliseconds: 750));
      }
    }
  });
}

List<String> _labels(List<PopupMenuEntry<String>> items) {
  return [
    for (final item in items)
      if (item is PopupMenuItem<String> && item.child is Text)
        (item.child! as Text).data!,
  ];
}

double _contrast(Color foreground, Color background) {
  final lighter = foreground.computeLuminance();
  final darker = background.computeLuminance();
  final hi = lighter > darker ? lighter : darker;
  final lo = lighter > darker ? darker : lighter;
  return (hi + 0.05) / (lo + 0.05);
}
