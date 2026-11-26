import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stock_flow/core/database/database_helper.dart';
import 'package:stock_flow/core/services/metadata_service.dart';
import 'package:stock_flow/features/file_operations/data/file_lock_manager.dart';
import 'package:stock_flow/features/file_operations/data/file_operations_journal.dart';
import 'package:stock_flow/features/file_operations/domain/file_lock_models.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('FileLockManager', () {
    late List<UploadJob> jobs;
    late FileLockManager locks;

    setUp(() {
      jobs = [];
      locks = FileLockManager(readUploadJobs: () async => jobs);
    });

    UploadJob job(
      String path,
      UploadJobStatus status, {
      String stock = 'adobe',
    }) {
      return UploadJob(
        id: 'job-$path-$status',
        fileId: 'file-1',
        filePath: path,
        filename: 'sunset.jpg',
        stockKey: stock,
        protocol: UploadProtocol.sftp,
        status: status,
        createdAt: 1,
        updatedAt: 1,
      );
    }

    test('свободный файл можно менять', () async {
      final decision = await locks.canOperateOnFile(
        '/Volumes/Archive/sunset.jpg',
      );
      expect(decision.allowed, isTrue);
      expect(decision.reason, isNull);
    });

    test(
      'запись метаданных блокирует файл и снимается после завершения',
      () async {
        const path = '/Volumes/Archive/sunset.jpg';
        locks.beginMetadataWrite(path);
        locks.beginMetadataWrite('$path/');

        final blocked = await locks.canOperateOnFile(path);
        expect(blocked.allowed, isFalse);
        expect(blocked.reason, FileLockReason.metadataWrite);
        expect(blocked.message, contains('sunset.jpg'));
        expect(blocked.message, contains('запись метаданных'));

        locks.endMetadataWrite(path);
        expect((await locks.canOperateOnFile(path)).allowed, isFalse);

        locks.endMetadataWrite(path);
        expect((await locks.canOperateOnFile(path)).allowed, isTrue);
      },
    );

    test(
      'идёт передача на сток — файл заблокирован, ожидание не блокирует',
      () async {
        const path = '/Volumes/Archive/sunset.jpg';
        jobs = [
          job(path, UploadJobStatus.pending),
          job(path, UploadJobStatus.uploading),
        ];

        final blocked = await locks.canOperateOnFile(path);
        expect(blocked.allowed, isFalse);
        expect(blocked.reason, FileLockReason.uploading);
        expect(blocked.message, contains('Adobe Stock'));

        jobs = [job(path, UploadJobStatus.paused, stock: 'shutterstock')];
        expect((await locks.canOperateOnFile(path)).allowed, isTrue);
      },
    );

    test('живая запись ExifTool блокирует файл до возврата процесса', () async {
      const path = '/Volumes/Archive/sunset.jpg';
      final started = Completer<void>();
      final release = Completer<void>();
      final pending = MetadataService.writeMetadataDetailed(
        filePath: path,
        title: 'Title',
        keywords: 'sun',
        runProcess: (executable, arguments) async {
          started.complete();
          await release.future;
          return ProcessResult(0, 0, '', '');
        },
      );
      try {
        await started.future;

        final blocked = await locks.canOperateOnFile(path);
        expect(blocked.allowed, isFalse);
        expect(blocked.reason, FileLockReason.metadataWrite);

        final folder = await locks.canOperateOnDirectory('/Volumes/Archive');
        expect(folder.allowed, isFalse);
      } finally {
        if (!release.isCompleted) release.complete();
        await pending;
      }
      expect((await locks.canOperateOnFile(path)).allowed, isTrue);
      expect(MetadataService.isWriting(path), isFalse);
    });

    test('запись метаданных важнее одновременно идущей загрузки', () async {
      const path = '/Volumes/Archive/sunset.jpg';
      jobs = [job(path, UploadJobStatus.uploading)];
      locks.beginMetadataWrite(path);

      final decision = await locks.canOperateOnFile(path);
      expect(decision.reason, FileLockReason.metadataWrite);
    });

    test('папка блокируется, если заблокирован вложенный файл', () async {
      const nested = '/Volumes/Archive/series/day/sunset.jpg';
      locks.beginMetadataWrite(nested);

      final series = await locks.canOperateOnDirectory(
        '/Volumes/Archive/series/',
      );
      expect(series.allowed, isFalse);
      expect(series.reason, FileLockReason.metadataWrite);
      expect(series.message, contains('sunset.jpg'));

      final other = await locks.canOperateOnDirectory('/Volumes/Archive/other');
      expect(other.allowed, isTrue);

      final day = await locks.canOperateOnDirectory(
        '/Volumes/Archive/series/day',
      );
      expect(day.allowed, isFalse);
    });

    test('загрузка файла внутри папки блокирует всю папку', () async {
      const path = '/Volumes/Archive/series/sunset.jpg';
      jobs = [job(path, UploadJobStatus.uploading, stock: 'shutterstock')];

      final decision = await locks.canOperateOnDirectory(
        '/Volumes/Archive/series',
      );
      expect(decision.allowed, isFalse);
      expect(decision.reason, FileLockReason.uploading);
      expect(decision.message, contains('Shutterstock'));
    });
  });

  group('FileOperationsJournal', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sf_file_ops_journal_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'этапы переноса сохраняются после закрытия базы, каталог цел',
      () async {
        final helper = DatabaseHelper.forTest(tempDir.path);
        await helper.insertFile(
          AppFile(
            id: 'file-1',
            path: '/Volumes/Archive/sunset.jpg',
            filename: 'sunset.jpg',
            createdAt: 10,
          ),
        );
        final journal = FileOperationsJournal(helper);
        const entry = FileOperationJournalEntry(
          id: 'op-1',
          operationType: FileOperationType.moveCrossVolume,
          sourcePath: '/Volumes/Archive/sunset.jpg',
          targetPath: '/Volumes/Backup/sunset.jpg',
          appFileId: 'file-1',
          state: FileOperationJournalState.prepared,
          updatedAt: 10,
        );
        await journal.insert(entry);
        await journal.setState(entry.id, FileOperationJournalState.copying);

        final db = await helper.database;
        await db.close();

        final reopened = DatabaseHelper.forTest(tempDir.path);
        final restored = await FileOperationsJournal(reopened).get(entry.id);
        expect(restored, isNotNull);
        expect(restored!.state, FileOperationJournalState.copying);
        expect(restored.operationType, FileOperationType.moveCrossVolume);
        expect(restored.appFileId, 'file-1');

        final files = await reopened.getAllFiles();
        expect(files, hasLength(1));
        expect(files.single.filename, 'sunset.jpg');

        final integrity = await (await reopened.database).rawQuery(
          'PRAGMA integrity_check',
        );
        expect(integrity.first.values.first, 'ok');

        final live = FileOperationsJournal(reopened);
        await live.setState(entry.id, FileOperationJournalState.verified);
        await live.setState(entry.id, FileOperationJournalState.sourceDeleted);
        await live.setState(entry.id, FileOperationJournalState.committed);
        expect(await live.unfinished(), isEmpty);
        expect(
          (await live.get(entry.id))!.state,
          FileOperationJournalState.committed,
        );

        await (await reopened.database).close();
      },
    );

    test('смена состояния отсутствующей записи не создаёт строку', () async {
      final helper = DatabaseHelper.forTest(tempDir.path);
      final journal = FileOperationsJournal(helper);
      await expectLater(
        journal.setState('missing', FileOperationJournalState.copying),
        throwsA(isA<StateError>()),
      );
      expect(await journal.unfinished(), isEmpty);
      await (await helper.database).close();
    });
  });
}
