import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stock_flow/core/state/workspaces_provider.dart';
import 'package:stock_flow/core/theme/app_theme.dart';
import 'package:stock_flow/core/theme/design_tokens.dart';
import 'package:stock_flow/core/widgets/app_top_bar.dart';
import 'package:stock_flow/features/generation/presentation/widgets/generation_scope_bar.dart';
import 'package:stock_flow/features/organization/application/organization_providers.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/workflow_status.dart';

import '../organization_presentation/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  for (final light in [false, true]) {
    final palette = light ? AppPalette.light : AppPalette.dark;
    final themeName = light ? 'светлая' : 'тёмная';

    testWidgets(
      'поиск: одна рамка, плейсхолдер внутри неё, фокус снаружи ($themeName)',
      (tester) async {
        await _pumpTopBar(tester, light: light);

        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('Поиск по файлам и метаданным'), findsOneWidget);
        _expectSearchChrome(tester, focused: false, palette: palette);

        final focusNode =
            tester.widget<TextField>(find.byType(TextField)).focusNode!;
        focusNode.requestFocus();
        // Уведомление о фокусе приходит микротаской, рамка появляется следующим кадром.
        Container? focusedFrame;
        for (var i = 0; i < 15; i++) {
          await tester.pump();
          if (!focusNode.hasFocus) continue;
          final frame = _searchFrame(tester);
          if (frame.foregroundDecoration != null) {
            focusedFrame = frame;
            break;
          }
        }
        expect(focusNode.hasFocus, isTrue);
        expect(focusedFrame, isNotNull);

        _expectSearchChrome(tester, focused: true, palette: palette);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('сегмент «К загрузке» показывает счётчик ready_to_upload', (
    tester,
  ) async {
    ScopeStatusSegment? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: GenerationScopeBar(
            breadcrumb: const ['Photos'],
            breadcrumbTooltip: 'Photos',
            allCount: 4,
            newCount: 3,
            readyCount: 0,
            segment: ScopeStatusSegment.all,
            onSegmentChanged: (value) => selected = value,
            selectedCount: 0,
            isGridView: true,
            onViewModeChanged: (_) {},
            sortMode: GridSortMode.date,
            onSortChanged: (_) {},
            filterType: 'all',
            onFilterTypeChanged: (_) {},
            visibleCount: 4,
            onSelectAll: () {},
          ),
        ),
      ),
    );

    expect(find.text('К загрузке'), findsOneWidget);
    expect(find.text('Готово'), findsNothing);
    expect(find.text('0'), findsOneWidget);
    final semantics = tester.widget<Semantics>(
      find.byWidgetPredicate((widget) {
        return widget is Semantics &&
            widget.properties.label == 'К загрузке, файлов: 0';
      }),
    );
    expect(semantics.properties.button, isTrue);
    expect(semantics.properties.selected, isFalse);
    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.bySemanticsLabel('К загрузке, файлов: 0')),
      isSemantics(
        label: 'К загрузке, файлов: 0',
        isButton: true,
        tooltip: 'Готово к загрузке: статус «ready_to_upload»',
      ),
    );
    handle.dispose();
    expect(
      tester
          .widgetList<Tooltip>(find.byType(Tooltip))
          .map((tip) => tip.message),
      contains('Готово к загрузке: статус «ready_to_upload»'),
    );

    await tester.tap(find.text('К загрузке'));
    await tester.pump();
    expect(selected, ScopeStatusSegment.readyToUpload);
    expect(tester.takeException(), isNull);
  });

  test('«К загрузке» считает только ready_to_upload', () {
    AppFile file(WorkflowStatus status) {
      return AppFile(
        id: status.name,
        path: '/tmp/${status.name}.png',
        filename: '${status.name}.png',
        createdAt: 1,
        workflowStatus: status,
      );
    }

    final segment = ScopeStatusSegment.readyToUpload;
    expect(segment.label, 'К загрузке');
    expect(segment.matches(file(WorkflowStatus.readyToUpload)), isTrue);
    expect(segment.matches(file(WorkflowStatus.metadataReady)), isFalse);
    expect(segment.matches(file(WorkflowStatus.newFile)), isFalse);
    expect(segment.matches(file(WorkflowStatus.uploaded)), isFalse);
    expect(
      ScopeStatusSegment.newFiles.matches(file(WorkflowStatus.metadataReady)),
      isFalse,
    );
    expect(
      ScopeStatusSegment.all.matches(file(WorkflowStatus.metadataReady)),
      isTrue,
    );
  });
}

Future<void> _pumpTopBar(WidgetTester tester, {required bool light}) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      workspacesProvider.overrideWith(() => WorkspacesNotifier(isMacOS: false)),
      organizationRepositoryProvider.overrideWithValue(
        FakeOrganizationRepository(),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.runAsync(() async {
    container.read(workspacesProvider);
    await container.read(workspacesProvider.notifier).initialization;
    await container.read(workspacesProvider.notifier).availabilityCheckFuture;
  });

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: light ? AppTheme.lightTheme : AppTheme.darkTheme,
        home: Scaffold(
          body: AppTopBar(
            activeTab: ShellTab.files,
            onTabSelected: (_) {},
            onOpenSettings: (_) {},
            onOpenAnalytics: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectSearchChrome(
  WidgetTester tester, {
  required bool focused,
  required AppPalette palette,
}) {
  final decorator = tester.widget<InputDecorator>(
    find.descendant(
      of: find.byType(TextField),
      matching: find.byType(InputDecorator),
    ),
  );
  final decoration = decorator.decoration;
  expect(decoration.isCollapsed, isTrue);
  expect(decoration.filled, isFalse);
  expect(decoration.contentPadding, EdgeInsets.zero);
  for (final border in [
    decoration.border,
    decoration.enabledBorder,
    decoration.focusedBorder,
    decoration.disabledBorder,
    decoration.errorBorder,
    decoration.focusedErrorBorder,
  ]) {
    expect(border, InputBorder.none);
  }

  final frame = _searchFrame(tester);
  final resting = _strokeOf(frame.decoration, reason: 'внешняя рамка поиска');
  expect(resting.width, AppStroke.normal);
  expect(resting.color, palette.border);

  if (focused) {
    final focus = _strokeOf(
      frame.foregroundDecoration,
      reason: 'обводка клавиатурного фокуса',
    );
    expect(focus.width, AppStroke.focus);
    expect(focus.color, palette.selection);
  } else {
    expect(frame.foregroundDecoration, isNull);
  }

  final frameRect = tester.getRect(find.byWidget(frame));
  final hintRect = tester.getRect(find.text('Поиск по файлам и метаданным'));
  expect(hintRect.top, greaterThanOrEqualTo(frameRect.top + AppStroke.focus));
  expect(
    hintRect.bottom,
    lessThanOrEqualTo(frameRect.bottom - AppStroke.focus),
  );
  expect((hintRect.center.dy - frameRect.center.dy).abs(), lessThan(4));
  expect(hintRect.left, greaterThan(frameRect.left + AppStroke.focus));
  expect(hintRect.right, lessThan(frameRect.right - AppStroke.focus));
}

Container _searchFrame(WidgetTester tester) {
  final frames = tester.widgetList<Container>(
    find.ancestor(
      of: find.byType(TextField),
      matching: find.byWidgetPredicate((widget) {
        if (widget is! Container) return false;
        final decoration = widget.decoration;
        if (decoration is! BoxDecoration || decoration.border is! Border) {
          return false;
        }
        final border = decoration.border! as Border;
        // Нижняя граница всей панели есть только снизу. Рамка поиска замкнутая.
        return border.top.width > 0 &&
            border.bottom.width > 0 &&
            border.left.width > 0 &&
            border.right.width > 0;
      }),
    ),
  );
  expect(frames, isNotEmpty);
  return frames.first;
}

BorderSide _strokeOf(Decoration? decoration, {required String reason}) {
  expect(decoration, isA<BoxDecoration>(), reason: reason);
  final border = (decoration as BoxDecoration?)?.border;
  expect(border, isA<Border>(), reason: reason);
  return (border as Border).top;
}
