import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stock_flow/core/database/database_helper.dart';
import 'package:stock_flow/core/services/metadata_service.dart';
import 'package:stock_flow/core/state/upload_queue_provider.dart';
import 'package:stock_flow/core/theme/app_theme.dart';
import 'package:stock_flow/features/file_operations/data/file_lock_manager.dart';
import 'package:stock_flow/features/file_operations/domain/file_fingerprint.dart';
import 'package:stock_flow/features/file_operations/domain/trash_exceptions.dart';
import 'package:stock_flow/features/file_operations/presentation/relink_dialog.dart';
import 'package:stock_flow/features/file_operations/services/relink_service.dart';
import 'package:stock_flow/features/organization/data/db_organization_repository.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';
import 'package:stock_flow/models/workflow_status.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory tempDir;
  late DatabaseHelper helper;
  late List<UploadJob> jobs;
  late RelinkService service;

  setUp(() async {
    MetadataService.fingerprintRefresh = null;
    tempDir = await Directory.systemTemp.createTemp('sf_relink_');
    helper = DatabaseHelper.forTest(tempDir.path);
    jobs = [];
    service = RelinkService(
      helper,
      FileLockManager(readUploadJobs: () async => jobs),
    );
  });

  tearDown(() async {
    MetadataService.fingerprintRefresh = null;
    await (await helper.database).close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<AppFile> catalogFile(String name, List<int> bytes) async {
    final item = AppFile(
      id: name,
      path: p.join(tempDir.path, name),
      filename: name,
      metadataTitle: 'Dawn',
      metadataDescription: 'desc',
      metadataKeywords: 'sea, dawn',
      isEditorial: true,
      editorialCity: 'Riga',
      editorialDate: 100,
      workflowStatus: WorkflowStatus.readyToUpload,
      createdAt: 42,
      tags: const ['travel'],
    );
    await File(item.path).writeAsBytes(bytes);
    await helper.insertFile(item);
    return item;
  }

  Future<String> moveTo(AppFile item, String filename) async {
    final directory = Directory(p.join(tempDir.path, 'album'));
    await directory.create(recursive: true);
    final target = p.join(directory.path, filename);
    await File(item.path).rename(target);
    return target;
  }

  UploadJob job(AppFile item, UploadJobStatus status) {
    return UploadJob(
      id: '${item.id}-$status',
      fileId: item.id,
      filePath: item.path,
      filename: item.filename,
      stockKey: 'adobe',
      protocol: UploadProtocol.sftp,
      status: status,
      createdAt: 1,
      updatedAt: 1,
    );
  }

  Future<AppFile> stored(String id) async {
    final rows = await helper.getAllFiles();
    return rows.singleWhere((row) => row.id == id);
  }

  test(
    'сигнатура смотрит на расширение, размер, секунду даты и первые 64 КБ',
    () async {
      final saved = FileFingerprint('.jpg', 4, 5000, 'abc');
      expect(saved.matches(FileFingerprint('.JPG', 4, 6000, 'abc')), isTrue);
      expect(saved.matches(FileFingerprint('.jpg', 4, 6001, 'abc')), isFalse);
      expect(saved.matches(FileFingerprint('.jpg', 5, 5000, 'abc')), isFalse);
      expect(saved.matches(FileFingerprint('.png', 4, 5000, 'abc')), isFalse);
      expect(saved.matches(FileFingerprint('.jpg', 4, 5000, 'zzz')), isFalse);

      final upper = File(p.join(tempDir.path, 'Photo.JPG'));
      await upper.writeAsBytes([1, 2, 3, 4]);
      expect((await FileFingerprint.read(upper.path))!.extension, '.jpg');
      await File(p.join(tempDir.path, 'empty.jpg')).writeAsBytes([]);
      expect(
        await FileFingerprint.read(p.join(tempDir.path, 'empty.jpg')),
        isNull,
      );

      final prefix = List<int>.filled(64 * 1024, 7);
      final stamp = DateTime.now().subtract(const Duration(minutes: 5));
      final first = File(p.join(tempDir.path, 'a.bin'));
      final second = File(p.join(tempDir.path, 'b.bin'));
      await first.writeAsBytes([...prefix, 1, 1, 1]);
      await second.writeAsBytes([...prefix, 2, 2, 2]);
      await first.setLastModified(stamp);
      await second.setLastModified(stamp);
      final left = await FileFingerprint.read(first.path);
      final right = await FileFingerprint.read(second.path);
      expect(left, isNotNull);
      expect(left!.matches(right!), isTrue);
      await second.writeAsBytes([
        ...prefix.sublist(0, prefix.length - 1),
        9,
        2,
        2,
        2,
      ]);
      await second.setLastModified(stamp);
      expect(left.matches((await FileFingerprint.read(second.path))!), isFalse);
    },
  );

  test(
    'одинаковое имя не подтверждает связь, другая сигнатура сохраняет запись',
    () async {
      final bytes = List<int>.filled(48, 3);
      final item = await catalogFile('sunset.jpg', bytes);
      final org = OrganizationRepository(() => helper.database);
      final collection = await org.createCollection('Поездка');
      await org.addFileToCollection(collection.id, item.id);
      await org.addToSelection(item.id);
      for (final status in UploadJobStatus.values) {
        if (status == UploadJobStatus.uploading) continue;
        await helper.insertUploadJob(job(item, status));
      }

      final moved = await moveTo(item, 'sunset copy.jpg');
      final stamp = (await File(moved).stat()).modified;
      final decoyPath = p.join(p.dirname(moved), 'sunset.jpg');
      await File(decoyPath).writeAsBytes(List<int>.filled(48, 8));
      await File(decoyPath).setLastModified(stamp);

      final decoy = await service.inspect(file: item, candidatePath: decoyPath);
      expect(decoy.extensionMatches, isTrue);
      expect(decoy.sizeMatches, isTrue);
      expect(decoy.dateMatches, isTrue);
      expect(decoy.hashMatches, isFalse);
      expect(decoy.matches, isFalse);
      expect(() => service.apply(item, decoy), throwsA(isA<StateError>()));
      expect((await stored(item.id)).path, item.path);

      final comparison = await service.inspect(
        file: item,
        candidatePath: moved,
      );
      expect(comparison.matches, isTrue);
      final target = await service.apply(item, comparison);
      expect(target, moved);

      final row = await stored(item.id);
      expect(row.id, item.id);
      expect(row.path, moved);
      expect(row.filename, 'sunset copy.jpg');
      expect(row.metadataTitle, 'Dawn');
      expect(row.metadataKeywords, 'sea, dawn');
      expect(row.isEditorial, isTrue);
      expect(row.editorialCity, 'Riga');
      expect(row.editorialDate, 100);
      expect(row.workflowStatus, WorkflowStatus.readyToUpload);
      expect(row.createdAt, 42);
      expect(row.tags, ['travel']);
      expect(await org.getFileIdsInCollection(collection.id), [item.id]);
      expect(await org.getSelectionFileIds(), [item.id]);
      expect(await File(moved).readAsBytes(), bytes);
      expect(await File(item.path).exists(), isFalse);
      expect(
        await helper.getFileFingerprint(item.id, moved),
        (await FileFingerprint.read(moved))!.encode(),
      );

      final storedJobs = await helper.getUploadJobs();
      for (final status in [UploadJobStatus.pending, UploadJobStatus.paused]) {
        final updated = storedJobs.singleWhere(
          (entry) => entry.status == status,
        );
        expect(updated.filePath, moved);
        expect(updated.filename, 'sunset copy.jpg');
        expect(updated.fileId, item.id);
      }
      for (final status in [
        UploadJobStatus.success,
        UploadJobStatus.error,
        UploadJobStatus.cancelled,
      ]) {
        final kept = storedJobs.singleWhere((entry) => entry.status == status);
        expect(kept.filePath, item.path);
        expect(kept.filename, item.filename);
      }

      final memory = [
        for (final status in UploadJobStatus.values) job(item, status),
      ];
      final queued = relocateQueuedJobs(memory, {
        item.path: moved,
      }, updatedAt: 9);
      expect(
        queued
            .singleWhere((entry) => entry.status == UploadJobStatus.pending)
            .filePath,
        moved,
      );
      expect(
        queued
            .singleWhere((entry) => entry.status == UploadJobStatus.success)
            .filePath,
        item.path,
      );
    },
  );

  test('занятый путь не перехватывается, даже если байты совпали', () async {
    final bytes = List<int>.filled(24, 5);
    final item = await catalogFile('sunset.jpg', bytes);
    await helper.insertUploadJob(job(item, UploadJobStatus.pending));
    await helper.insertUploadJob(job(item, UploadJobStatus.success));
    final moved = await moveTo(item, 'sunset.jpg');
    await helper.insertFile(
      AppFile(id: 'other', path: moved, filename: 'sunset.jpg', createdAt: 7),
    );

    final comparison = await service.inspect(file: item, candidatePath: moved);
    expect(comparison.hashMatches, isTrue);
    expect(comparison.matches, isFalse);
    expect(comparison.blocker, contains('другой записью'));
    expect(() => service.apply(item, comparison), throwsA(isA<StateError>()));
    expect((await stored(item.id)).path, item.path);
    expect((await stored('other')).path, moved);
    final pending = (await helper.getUploadJobs()).singleWhere(
      (entry) => entry.status == UploadJobStatus.pending,
    );
    final success = (await helper.getUploadJobs()).singleWhere(
      (entry) => entry.status == UploadJobStatus.success,
    );
    expect(pending.filePath, item.path);
    expect(success.filePath, item.path);
  });

  test(
    'повторная привязка переносит очередь ещё раз и не трогает историю',
    () async {
      final bytes = List<int>.filled(16, 4);
      final item = await catalogFile('sunset.jpg', bytes);
      final org = OrganizationRepository(() => helper.database);
      final collection = await org.createCollection('Поездка');
      await org.addFileToCollection(collection.id, item.id);
      await org.addToSelection(item.id);
      await helper.insertUploadJob(job(item, UploadJobStatus.pending));
      await helper.insertUploadJob(job(item, UploadJobStatus.paused));
      await helper.insertUploadJob(job(item, UploadJobStatus.success));
      await helper.insertUploadJob(job(item, UploadJobStatus.error));

      final firstPath = await moveTo(item, 'first.jpg');
      final first = await service.inspect(file: item, candidatePath: firstPath);
      expect(await service.apply(item, first), firstPath);
      expect(() => service.apply(item, first), throwsA(isA<StateError>()));
      expect((await stored(item.id)).path, firstPath);

      final current = await stored(item.id);
      final secondPath = p.join(tempDir.path, 'second.jpg');
      await File(firstPath).rename(secondPath);
      final second = await service.inspect(
        file: current,
        candidatePath: secondPath,
      );
      expect(second.matches, isTrue);
      expect(await service.apply(current, second), secondPath);

      final row = await stored(item.id);
      expect(row.id, item.id);
      expect(row.path, secondPath);
      expect(row.filename, 'second.jpg');
      expect(row.metadataTitle, 'Dawn');
      expect(row.tags, ['travel']);
      expect(await org.getFileIdsInCollection(collection.id), [item.id]);
      expect(await org.getSelectionFileIds(), [item.id]);
      final storedJobs = await helper.getUploadJobs();
      expect(
        storedJobs
            .singleWhere((entry) => entry.status == UploadJobStatus.pending)
            .filePath,
        secondPath,
      );
      expect(
        storedJobs
            .singleWhere((entry) => entry.status == UploadJobStatus.paused)
            .filename,
        'second.jpg',
      );
      expect(
        storedJobs
            .singleWhere((entry) => entry.status == UploadJobStatus.success)
            .filePath,
        item.path,
      );
      expect(
        storedJobs
            .singleWhere((entry) => entry.status == UploadJobStatus.error)
            .filename,
        item.filename,
      );

      final once = relocateQueuedJobs(
        [
          job(item, UploadJobStatus.pending),
          job(item, UploadJobStatus.success),
        ],
        {item.path: firstPath},
        updatedAt: 4,
      );
      final twice = relocateQueuedJobs(once, {
        firstPath: secondPath,
      }, updatedAt: 5);
      expect(twice.first.filePath, secondPath);
      expect(twice.first.filename, 'second.jpg');
      expect(twice.last.filePath, item.path);
    },
  );

  test(
    'старая запись без сигнатуры не связывается, пока файл снова не прочитан',
    () async {
      final item = await catalogFile('sunset.jpg', [9, 9, 9, 9]);
      final db = await helper.database;
      await db.rawUpdate('UPDATE files SET fingerprint = NULL WHERE id = ?', [
        item.id,
      ]);
      final moved = await moveTo(item, 'moved.jpg');
      final missing = await service.inspect(file: item, candidatePath: moved);
      expect(missing.matches, isFalse);
      expect(missing.blocker, missingFileSignatureMessage);
      expect(() => service.apply(item, missing), throwsA(isA<StateError>()));
      expect(
        () => helper.relocateCatalogFile(
          id: item.id,
          path: moved,
          filename: 'moved.jpg',
          expectedPath: item.path,
          expectedFingerprint: null,
        ),
        throwsA(isA<StateError>()),
      );
      expect((await stored(item.id)).path, item.path);
      await helper.rememberMissingFingerprints();
      expect(await helper.getFileFingerprint(item.id, item.path), isNull);

      await File(moved).rename(item.path);
      await helper.rememberMissingFingerprints();
      expect(await helper.getFileFingerprint(item.id, item.path), isNotNull);
      final again = await moveTo(item, 'ready.jpg');
      final comparison = await service.inspect(
        file: item,
        candidatePath: again,
      );
      expect(comparison.matches, isTrue);
      expect(await service.apply(item, comparison), again);
      expect((await stored(item.id)).id, item.id);
    },
  );

  test(
    'после записи метаданных новая сигнатура находит перенесённый файл',
    () async {
      final item = await catalogFile('sunset.jpg', List<int>.filled(20, 1));
      final before = await helper.getFileFingerprint(item.id, item.path);
      var calls = 0;
      MetadataService.fingerprintRefresh = (path) async {
        calls++;
        await helper.rememberFileFingerprint(path);
      };
      final failed = await MetadataService.writeMetadataDetailed(
        filePath: item.path,
        title: 't',
        keywords: 'k',
        runProcess: (_, _) async => ProcessResult(0, 1, '', 'no'),
      );
      expect(failed.success, isFalse);
      expect(calls, 0);
      expect(await helper.getFileFingerprint(item.id, item.path), before);

      await File(item.path).writeAsBytes(List<int>.filled(20, 2));
      final written = await MetadataService.writeMetadataDetailed(
        filePath: item.path,
        title: 't',
        keywords: 'k',
        runProcess: (_, _) async => ProcessResult(0, 0, '', ''),
      );
      expect(written.success, isTrue);
      expect(calls, 1);
      expect(
        await helper.getFileFingerprint(item.id, item.path),
        isNot(before),
      );
      final moved = await moveTo(item, 'rewritten.jpg');
      final comparison = await service.inspect(
        file: item,
        candidatePath: moved,
      );
      expect(comparison.matches, isTrue);
    },
  );

  test('загрузка и запись метаданных блокируют привязку', () async {
    final item = await catalogFile('sunset.jpg', [1, 2, 3, 4, 5]);
    final moved = await moveTo(item, 'moved.jpg');
    final comparison = await service.inspect(file: item, candidatePath: moved);
    expect(comparison.matches, isTrue);

    jobs = [job(item, UploadJobStatus.uploading)];
    expect(
      () => service.apply(item, comparison),
      throwsA(isA<FileOperationBlocked>()),
    );
    expect((await stored(item.id)).path, item.path);
    jobs = [];

    final activeJob = job(item, UploadJobStatus.uploading);
    await helper.insertUploadJob(activeJob);
    await expectLater(service.apply(item, comparison), throwsStateError);
    expect((await stored(item.id)).path, item.path);
    await helper.updateUploadJob(
      activeJob.copyWith(status: UploadJobStatus.cancelled),
    );

    final gate = Completer<ProcessResult>();
    final pending = MetadataService.writeMetadataDetailed(
      filePath: item.path,
      title: 't',
      keywords: 'k',
      runProcess: (_, _) => gate.future,
    );
    await Future<void>.delayed(Duration.zero);
    try {
      expect(MetadataService.isWriting(item.path), isTrue);
      expect(
        () => service.apply(item, comparison),
        throwsA(isA<FileOperationBlocked>()),
      );
      expect((await stored(item.id)).path, item.path);
    } finally {
      if (!gate.isCompleted) gate.complete(ProcessResult(0, 0, '', ''));
      await pending;
    }
  });

  testWidgets('карточка ждёт подтверждения и отклоняет файл с тем же именем', (
    tester,
  ) async {
    const saved = FileFingerprint('.jpg', 16, 5000, 'abc');
    RelinkComparison compare(FileFingerprint candidate) => RelinkComparison(
      oldPath: '/original/sunset.jpg',
      candidatePath: '/moved/sunset.jpg',
      stored: saved,
      candidate: candidate,
      storedEncoded: saved.encode(),
    );
    var comparison = compare(const FileFingerprint('.jpg', 16, 5000, 'xyz'));
    RelinkDialogChoice? confirmed;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: Builder(
            builder:
                (context) => TextButton(
                  onPressed: () async {
                    confirmed = await showRelinkDialog(context, comparison);
                  },
                  child: const Text('relink'),
                ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('relink'));
    await tester.pumpAndSettle();
    expect(find.text('Указать новое расположение'), findsOneWidget);
    expect(find.text('Прежний путь'), findsOneWidget);
    expect(find.textContaining('/original/sunset.jpg'), findsOneWidget);
    expect(find.textContaining('Расширение'), findsOneWidget);
    expect(find.textContaining('Размер'), findsOneWidget);
    expect(find.textContaining('Дата изменения'), findsOneWidget);
    expect(find.textContaining('Хеш первых 64 КБ'), findsOneWidget);
    expect(find.textContaining('Заголовок'), findsNothing);
    expect(find.textContaining('Это другой файл'), findsOneWidget);
    expect(
      tester.getTopLeft(find.textContaining('Это другой файл')).dy,
      lessThan(tester.getTopLeft(find.text('Прежний путь')).dy),
    );
    expect(
      find.ancestor(
        of: find.textContaining('Хеш первых 64 КБ'),
        matching: find.byWidgetPredicate(
          (widget) => _tinted(widget, AppPalette.dark.error),
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('Выбрать другой файл'), findsOneWidget);
    expect(find.text('Восстановить связь'), findsNothing);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(confirmed, isNull);

    comparison = compare(saved);
    await tester.tap(find.text('relink'));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(FilledButton, 'Восстановить связь'),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextButton, 'Отмена'), findsOneWidget);
    expect(find.text('Выбрать другой файл'), findsNothing);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(confirmed, isNull);

    await tester.tap(find.text('relink'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Восстановить связь'));
    await tester.pumpAndSettle();
    expect(confirmed, RelinkDialogChoice.confirm);

    comparison = compare(const FileFingerprint('.jpg', 16, 9000, 'abc'));
    await tester.tap(find.text('relink'));
    await tester.pumpAndSettle();
    expect(find.textContaining('не доказывает'), findsOneWidget);
    expect(find.textContaining('Это другой файл'), findsNothing);
    expect(
      find.ancestor(
        of: find.textContaining('Дата изменения'),
        matching: find.byWidgetPredicate(
          (widget) => _tinted(widget, AppPalette.dark.warning),
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('Выбрать другой файл'), findsOneWidget);
    await tester.tap(find.text('Выбрать другой файл'));
    await tester.pumpAndSettle();
    expect(confirmed, RelinkDialogChoice.pickAnother);

    comparison = RelinkComparison(
      oldPath: '/original/sunset.jpg',
      candidatePath: '/moved/empty.jpg',
      stored: saved,
      candidate: null,
      storedEncoded: saved.encode(),
      blocker: 'Не удалось прочитать выбранный файл.',
    );
    await tester.tap(find.text('relink'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Не удалось прочитать выбранный файл'),
      findsOneWidget,
    );
    expect(find.text('Выбрать другой файл'), findsOneWidget);
    expect(find.text('Восстановить связь'), findsNothing);
    expect(find.textContaining('Хеш первых 64 КБ'), findsNothing);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(confirmed, isNull);
  });
}

bool _tinted(Widget widget, Color tone) {
  final decoration = widget is Container ? widget.decoration : null;
  return decoration is BoxDecoration &&
      decoration.color == tone.withValues(alpha: 0.16);
}
