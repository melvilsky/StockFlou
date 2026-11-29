import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/state/settings_provider.dart';
import 'package:stock_flow/core/state/files_provider.dart';
import 'package:stock_flow/core/state/upload_queue_provider.dart';
import 'package:stock_flow/core/theme/app_theme.dart';
import 'package:stock_flow/features/history/presentation/history_screen.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';
import 'package:stock_flow/models/workflow_status.dart';

import 'folders_projects_integration/integration_scenario_test.dart'
    show TestFilesNotifier;

class _EditorialOnlyAdobe extends SettingsNotifier {
  @override
  Future<SettingsState> build() async => SettingsState(
    stockTagFilters: {
      'adobe': {AppTags.editorial},
    },
  );
}

class _Queue extends UploadQueueNotifier {
  _Queue(this.jobs);
  final List<UploadJob> jobs;
  @override
  Future<List<UploadJob>> build() async => jobs;
}

void main() {
  UploadJob job(int n, UploadJobStatus status, {String? error}) => UploadJob(
    id: '$n',
    fileId: 'f$n',
    filePath: '/DSC_$n.jpg',
    filename: 'DSC_$n.jpg',
    stockKey: 'shutterstock',
    protocol: UploadProtocol.ftps,
    status: status,
    progress: 0.4,
    errorMessage: error,
    createdAt: n,
    updatedAt: n,
  );

  testWidgets('uploads page shows per-stock totals and grouped errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          filesProvider.overrideWith(() => TestFilesNotifier(const [])),
          uploadQueueProvider.overrideWith(
            () => _Queue([
              job(1, UploadJobStatus.success),
              job(2, UploadJobStatus.uploading),
              job(3, UploadJobStatus.pending),
              job(4, UploadJobStatus.error, error: 'Boom'),
              job(5, UploadJobStatus.error, error: 'Boom'),
              job(6, UploadJobStatus.cancelled),
            ]),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const HistoryScreen(embedded: true),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Загружено 1 из 3'), findsOneWidget);
    expect(find.text('Не загружено файлов: 2'), findsOneWidget);
    expect(find.text('Повторить все'), findsOneWidget);
    expect(find.text('Загружено файлов: 1'), findsOneWidget);
    // Отменённые и свёрнутые ошибки не занимают список.
    expect(find.text('DSC_6.jpg'), findsNothing);
    expect(find.text('DSC_4.jpg'), findsNothing);
    expect(find.text('DSC_3.jpg'), findsOneWidget);
  });

  testWidgets('без очереди кнопка не трогает библиотеку и подсказывает путь', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          filesProvider.overrideWith(
            () => TestFilesNotifier([
              AppFile(
                id: 'old',
                path: '/old.jpg',
                filename: 'old.jpg',
                workflowStatus: WorkflowStatus.uploaded,
                createdAt: 0,
              ),
            ]),
          ),
          uploadQueueProvider.overrideWith(() => _Queue(const [])),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const HistoryScreen(embedded: true),
        ),
      ),
    );
    await tester.pump();

    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Очередь пуста'),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
  });

  test('метки ограничивают стоки, а обычный файл идёт везде', () {
    final settings = SettingsState(
      stockTagFilters: {
        'adobe': {AppTags.editorial},
      },
    );
    expect(settings.stockAcceptsTags('adobe', const []), isTrue);
    expect(settings.stockAcceptsTags('adobe', const ['user']), isTrue);
    expect(
      settings.stockAcceptsTags('adobe', const [AppTags.editorial]),
      isTrue,
    );
    expect(
      settings.stockAcceptsTags('adobe', const [AppTags.aiGenerated]),
      isFalse,
    );
    // Без настройки: Shutterstock не берёт AI, Adobe берёт.
    final defaults = SettingsState();
    expect(
      defaults.stockAcceptsTags('shutterstock', const [AppTags.aiGenerated]),
      isFalse,
    );
    expect(
      defaults.stockAcceptsTags('shutterstock', const [AppTags.editorial]),
      isTrue,
    );
    expect(
      defaults.stockAcceptsTags('adobe', const [AppTags.aiGenerated]),
      isTrue,
    );
    // Пустой набор — сток принимает только обычные файлы.
    final plainOnly = SettingsState(stockTagFilters: {'adobe': {}});
    expect(
      plainOnly.stockAcceptsTags('adobe', const [AppTags.editorial]),
      isFalse,
    );
    expect(plainOnly.stockAcceptsTags('adobe', const []), isTrue);
  });

  test('enqueueFiles сообщает о файлах, отсеянных по меткам', () async {
    final container = ProviderContainer(
      overrides: [
        uploadQueueProvider.overrideWith(() => _Queue(const [])),
        settingsProvider.overrideWith(_EditorialOnlyAdobe.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(uploadQueueProvider.future);
    await container.read(settingsProvider.future);

    final result = await container
        .read(uploadQueueProvider.notifier)
        .enqueueFiles(
          files: [
            AppFile(
              id: 'v',
              path: '/v.mp4',
              filename: 'v.mp4',
              workflowStatus: WorkflowStatus.readyToUpload,
              createdAt: 0,
              tags: const [AppTags.aiGenerated],
            ),
          ],
          stockKey: 'adobe',
          protocol: UploadProtocol.sftp,
        );
    expect(result.added, 0);
    expect(result.filteredByTags, 1);
  });
}
