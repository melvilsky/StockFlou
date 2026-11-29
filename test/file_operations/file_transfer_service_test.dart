import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stock_flow/core/database/database_helper.dart';
import 'package:stock_flow/features/file_operations/data/file_lock_manager.dart';
import 'package:stock_flow/features/file_operations/data/file_operations_journal.dart';
import 'package:stock_flow/features/file_operations/services/crash_recovery_service.dart';
import 'package:stock_flow/features/file_operations/services/file_transfer_service.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';
import 'package:stock_flow/models/workflow_status.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory tempDir;
  late DatabaseHelper helper;
  late FileTransferService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sf_transfer_');
    helper = DatabaseHelper.forTest(tempDir.path);
    service = FileTransferService(
      helper,
      FileOperationsJournal(helper),
      FileLockManager(readUploadJobs: () async => const []),
      crossVolume: (_, __) async => false,
    );
  });

  tearDown(() async {
    await (await helper.database).close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<AppFile> sourceFile(String folderName) async {
    final folder = Directory(p.join(tempDir.path, folderName));
    await folder.create();
    final path = p.join(folder.path, 'sunset.jpg');
    await File(path).writeAsString('pixels');
    final file = AppFile(
      id: 'file-1',
      path: path,
      filename: 'sunset.jpg',
      metadataTitle: 'Dawn',
      createdAt: 10,
      workflowStatus: WorkflowStatus.readyToUpload,
    );
    await helper.insertFile(file);
    return file;
  }

  UploadJob job(AppFile file, UploadJobStatus status) {
    return UploadJob(
      id: 'job-$status',
      fileId: file.id,
      filePath: file.path,
      filename: file.filename,
      stockKey: 'adobe',
      protocol: UploadProtocol.sftp,
      status: status,
      createdAt: 1,
      updatedAt: 1,
    );
  }

  test('перенос в той же папке сохраняет id и историю успеха', () async {
    final source = await sourceFile('from');
    final targetDir = Directory(p.join(tempDir.path, 'to'));
    await targetDir.create();
    await helper.insertUploadJob(job(source, UploadJobStatus.pending));
    await helper.insertUploadJob(job(source, UploadJobStatus.success));
    final db = await helper.database;
    await db.insert('collections', {
      'id': 'col-1',
      'name': 'Series',
      'sort_order': 0,
      'created_at': 1,
      'updated_at': 1,
    });
    await db.insert('collection_items', {
      'collection_id': 'col-1',
      'app_file_id': source.id,
      'position': 0,
      'added_at': 1,
    });

    final target = await service.move(
      file: source,
      targetDirectory: targetDir.path,
    );

    expect(target, p.join(targetDir.path, 'sunset.jpg'));
    expect(await File(source.path).exists(), isFalse);
    expect(await File(target).readAsString(), 'pixels');
    final stored = (await helper.getAllFiles()).single;
    expect(stored.id, source.id);
    expect(stored.path, target);
    final jobs = await helper.getUploadJobs();
    expect(
      jobs
          .singleWhere((entry) => entry.status == UploadJobStatus.pending)
          .filePath,
      target,
    );
    expect(
      jobs
          .singleWhere((entry) => entry.status == UploadJobStatus.success)
          .filePath,
      source.path,
    );
    final members = await db.query('collection_items');
    expect(members.single['app_file_id'], source.id);
  });

  test('копия получает новый id и не наследует очередь и коллекцию', () async {
    final source = await sourceFile('from');
    await helper.insertUploadJob(job(source, UploadJobStatus.success));
    final db = await helper.database;
    await db.insert('collections', {
      'id': 'col-1',
      'name': 'Series',
      'sort_order': 0,
      'created_at': 1,
      'updated_at': 1,
    });
    await db.insert('collection_items', {
      'collection_id': 'col-1',
      'app_file_id': source.id,
      'position': 0,
      'added_at': 1,
    });

    final copy = await service.duplicate(source);

    expect(copy.id, isNot(source.id));
    expect(copy.metadataTitle, 'Dawn');
    expect(copy.workflowStatus, WorkflowStatus.newFile);
    expect(await File(source.path).readAsString(), 'pixels');
    expect(await File(copy.path).readAsString(), 'pixels');
    final jobs = await helper.getUploadJobs();
    expect(jobs, hasLength(1));
    expect(jobs.single.fileId, source.id);
    final members = await db.query(
      'collection_items',
      where: 'app_file_id = ?',
      whereArgs: [copy.id],
    );
    expect(members, isEmpty);
  });

  test(
    'перенос между томами удаляет исходник только после проверки копии',
    () async {
      final source = await sourceFile('from');
      final targetDir = Directory(p.join(tempDir.path, 'other-volume'));
      await targetDir.create();
      await helper.insertUploadJob(job(source, UploadJobStatus.paused));
      final cross = FileTransferService(
        helper,
        FileOperationsJournal(helper),
        FileLockManager(readUploadJobs: () async => const []),
        crossVolume: (_, __) async => true,
      );

      final target = await cross.move(
        file: source,
        targetDirectory: targetDir.path,
      );

      expect(await File(target).readAsString(), 'pixels');
      expect(await File(source.path).exists(), isFalse);
      expect((await helper.getAllFiles()).single.id, source.id);
      expect((await helper.getUploadJobs()).single.filePath, target);
      expect(await FileOperationsJournal(helper).unfinished(), isEmpty);
    },
  );

  test(
    'обрыв копирования оставляет исходник и убирает временный файл',
    () async {
      final source = await sourceFile('from');
      final targetDir = Directory(p.join(tempDir.path, 'other-volume'));
      await targetDir.create();
      final cross = FileTransferService(
        helper,
        FileOperationsJournal(helper),
        FileLockManager(readUploadJobs: () async => const []),
        crossVolume: (_, __) async => true,
        copyBytes: (from, to) async {
          await File(to).writeAsString('partial');
          throw const FileSystemException('disk gone');
        },
      );

      await expectLater(
        cross.move(file: source, targetDirectory: targetDir.path),
        throwsA(isA<FileSystemException>()),
      );
      final temp = File(
        '${p.join(targetDir.path, 'sunset.jpg')}.sf_transfer_tmp',
      );
      expect(await temp.exists(), isTrue);
      expect(await File(source.path).readAsString(), 'pixels');

      await CrashRecoveryService(helper).recover();

      expect(await temp.exists(), isFalse);
      expect(await File(source.path).readAsString(), 'pixels');
      expect((await helper.getAllFiles()).single.path, source.path);
      expect(await FileOperationsJournal(helper).unfinished(), isEmpty);
    },
  );
}
