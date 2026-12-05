import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stock_flow/core/state/files_provider.dart';
import 'package:stock_flow/core/state/workspaces_provider.dart';
import 'package:stock_flow/features/generation/presentation/generation_screen.dart';
import 'package:stock_flow/features/generation/presentation/widgets/generation_editor_panel.dart';
import 'package:stock_flow/features/organization/application/organization_providers.dart';
import 'package:stock_flow/features/organization_search/application/organization_search_providers.dart';
import 'package:stock_flow/models/app_file.dart';

import '../folders_projects_acceptance/grid_search_link_acceptance_test.dart'
    show pumpWithRealIo;
import '../folders_projects_integration/integration_scenario_test.dart'
    show TestFilesNotifier, TestWorkspacesNotifier;
import '../organization_presentation/test_helpers.dart';

void main() {
  late Directory temp;
  late String folder;
  late List<AppFile> catalog;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final raw = Directory.systemTemp.createTempSync('sf_categories_');
    temp = Directory(raw.resolveSymbolicLinksSync());
    folder = (Directory('${temp.path}/photos')..createSync()).path;
    final png = img.encodePng(img.Image(width: 1, height: 1));
    catalog = [
      AppFile(
        id: 'a',
        path: '$folder/a.png',
        filename: 'a.png',
        metadataTitle: 'Title A',
        adobeCategory: 12,
        shutterstockCategories: const ['Nature', 'People'],
        createdAt: 1,
      ),
      AppFile(
        id: 'b',
        path: '$folder/b.png',
        filename: 'b.png',
        metadataTitle: 'Title B',
        adobeCategory: 3,
        shutterstockCategories: const ['Science'],
        createdAt: 2,
      ),
    ];
    for (final file in catalog) {
      File(file.path).writeAsBytesSync(png);
    }
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  Future<ProviderContainer> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer(
      overrides: [
        filesProvider.overrideWith(() => TestFilesNotifier(List.of(catalog))),
        catalogFilesLoaderProvider.overrideWithValue(() async => catalog),
        workspacesProvider.overrideWith(
          () => TestWorkspacesNotifier([WorkspaceEntry(path: folder)]),
        ),
        organizationRepositoryProvider.overrideWithValue(
          FakeOrganizationRepository(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.macOS),
          home: Scaffold(
            body: GenerationScreen(
              writeMetadata:
                  ({
                    required String filePath,
                    required String title,
                    required String keywords,
                    String? description,
                  }) async => true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    container
        .read(organizationSearchSettingsProvider.notifier)
        .setScope(SearchScope.folder(folderPath: folder));
    await pumpWithRealIo(tester);
    return container;
  }

  Finder titleField() => find
      .descendant(
        of: find.byType(GenerationEditorPanel),
        matching: find.byType(TextField),
      )
      .at(0);

  Future<void> pick(WidgetTester tester, Key field, String label) async {
    final target = find.byKey(field);
    await tester.ensureVisible(target);
    await tester.tap(
      find.descendant(of: target, matching: find.byType(Text)).first,
    );
    await tester.pumpAndSettle();
    final list = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(Scrollable),
    );
    await tester.dragUntilVisible(find.text(label), list, const Offset(0, -80));
    final item = find.text(label).last;
    final itemRect = tester.getRect(item);
    final viewRect = tester.getRect(list);
    final dx = (itemRect.left + 16).clamp(
      viewRect.left + 8,
      viewRect.right - 8,
    );
    final dy = (itemRect.top + 8).clamp(viewRect.top + 8, viewRect.bottom - 8);
    await tester.tapAt(Offset(dx.toDouble(), dy.toDouble()));
    await tester.pumpAndSettle();
  }

  Future<void> expandCategories(WidgetTester tester) async {
    final toggle = find.byKey(const Key('stock-categories-toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
  }

  Future<void> tapLabeled(WidgetTester tester, String label) async {
    final button = find.widgetWithText(FilledButton, label);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    for (var attempt = 0; attempt < 40; attempt++) {
      await pumpWithRealIo(tester);
      if (find.text('Применение…').evaluate().isEmpty && attempt >= 1) break;
    }
  }

  testWidgets('открытый файл показывает категории и сохраняет правку', (
    tester,
  ) async {
    final container = await pumpScreen(tester);
    await tester.tap(find.text('a.png'));
    await tester.pumpAndSettle();
    await expandCategories(tester);

    expect(find.text('Lifestyle'), findsOneWidget);
    expect(find.text('Nature'), findsOneWidget);
    expect(find.text('People'), findsOneWidget);

    await pick(tester, const Key('adobe-category-field'), 'Не выбрано');
    await pick(
      tester,
      const Key('shutterstock-category-slot-1'),
      'Transportation',
    );
    await tapLabeled(tester, 'Сохранить изменения');

    final saved = container
        .read(filesProvider)
        .value!
        .singleWhere((file) => file.id == 'a');
    expect(saved.adobeCategory, isNull);
    expect(saved.shutterstockCategories, ['Nature', 'Transportation']);
    expect(
      container
          .read(filesProvider)
          .value!
          .singleWhere((file) => file.id == 'b')
          .adobeCategory,
      3,
    );
  });

  testWidgets('пакетно не трогает категории, пока поле не меняли', (
    tester,
  ) async {
    File('$folder/a.png').copySync('$folder/new.png');
    final container = await pumpScreen(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Выделить всё'));
    await tester.pumpAndSettle();

    await tester.enterText(titleField(), 'Общий заголовок');
    await tester.pumpAndSettle();
    await tapLabeled(tester, 'Применить к 3 файлам');

    final files = container.read(filesProvider).value!;
    final a = files.singleWhere((file) => file.id == 'a');
    final b = files.singleWhere((file) => file.id == 'b');
    final created = files.singleWhere((file) => file.filename == 'new.png');
    expect(a.metadataTitle, 'Общий заголовок');
    expect(b.metadataTitle, 'Общий заголовок');
    expect(a.adobeCategory, 12);
    expect(b.adobeCategory, 3);
    expect(a.shutterstockCategories, ['Nature', 'People']);
    expect(b.shutterstockCategories, ['Science']);
    expect(created.adobeCategory, isNull);
    expect(created.shutterstockCategories, isEmpty);
  });

  testWidgets('очистка Adobe в пакете не стирает Shutterstock', (tester) async {
    catalog[1] = catalog[1].copyWith(adobeCategory: 12);
    final container = await pumpScreen(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Выделить всё'));
    await tester.pumpAndSettle();
    await expandCategories(tester);

    expect(find.text('Lifestyle'), findsOneWidget);
    expect(find.text('Разные значения'), findsWidgets);

    await pick(tester, const Key('adobe-category-field'), 'Не выбрано');
    await tapLabeled(tester, 'Применить к 2 файлам');

    final files = container.read(filesProvider).value!;
    expect(files.singleWhere((file) => file.id == 'a').adobeCategory, isNull);
    expect(files.singleWhere((file) => file.id == 'b').adobeCategory, isNull);
    expect(files.singleWhere((file) => file.id == 'a').shutterstockCategories, [
      'Nature',
      'People',
    ]);
    expect(files.singleWhere((file) => file.id == 'b').shutterstockCategories, [
      'Science',
    ]);
  });

  testWidgets('файл вне базы сохраняет выбранные категории', (tester) async {
    File('$folder/a.png').copySync('$folder/new.png');
    final container = await pumpScreen(tester);

    await tester.tap(find.text('new.png'));
    await tester.pumpAndSettle();
    await expandCategories(tester);
    expect(find.text('Не выбрано'), findsWidgets);

    await pick(tester, const Key('adobe-category-field'), 'Drinks');
    await pick(
      tester,
      const Key('shutterstock-category-slot-0'),
      'Animals/Wildlife',
    );
    await tapLabeled(tester, 'Сохранить изменения');

    final created = container
        .read(filesProvider)
        .value!
        .singleWhere((file) => file.filename == 'new.png');
    expect(created.adobeCategory, 4);
    expect(created.shutterstockCategories, ['Animals/Wildlife']);
  });

  testWidgets('пакет на файл вне базы не подставляет чужие категории', (
    tester,
  ) async {
    File('$folder/a.png').copySync('$folder/new.png');
    final container = await pumpScreen(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Выделить всё'));
    await tester.pumpAndSettle();

    await tester.enterText(titleField(), 'Общий заголовок');
    await tester.pumpAndSettle();
    await expandCategories(tester);
    await pick(tester, const Key('adobe-category-field'), 'Drinks');
    await tapLabeled(tester, 'Применить к 3 файлам');

    final files = container.read(filesProvider).value!;
    final created = files.singleWhere((file) => file.filename == 'new.png');
    expect(created.metadataTitle, 'Общий заголовок');
    expect(created.adobeCategory, 4);
    expect(created.shutterstockCategories, isEmpty);
    expect(files.singleWhere((file) => file.id == 'a').adobeCategory, 4);
    expect(files.singleWhere((file) => file.id == 'a').shutterstockCategories, [
      'Nature',
      'People',
    ]);
    expect(files.singleWhere((file) => file.id == 'b').adobeCategory, 4);
    expect(files.singleWhere((file) => file.id == 'b').shutterstockCategories, [
      'Science',
    ]);
  });
}
