import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stock_flow/core/database/database_helper.dart';
import 'package:stock_flow/features/file_operations/data/file_lock_manager.dart';
import 'package:stock_flow/features/file_operations/domain/file_operation_plan.dart';
import 'package:stock_flow/features/file_operations/domain/rename_template.dart';
import 'package:stock_flow/features/file_operations/domain/trash_exceptions.dart';
import 'package:stock_flow/features/file_operations/services/rename_service.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory tempDir;
  late DatabaseHelper helper;
  late List<UploadJob> jobs;
  late RenameService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sf_rename_');
    helper = DatabaseHelper.forTest(tempDir.path);
    jobs = [];
    service = RenameService(
      helper,
      FileLockManager(readUploadJobs: () async => jobs),
    );
  });

  tearDown(() async {
    await (await helper.database).close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  AppFile file(String name, {String? id, String? title}) {
    final path = p.join(tempDir.path, name);
    return AppFile(
      id: id ?? name,
      path: path,
      filename: name,
      metadataTitle: title,
      createdAt: 1,
    );
  }

  Future<void> write(AppFile item, String text) async {
    await File(item.path).writeAsString(text);
    await helper.insertFile(item);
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

  test('шаблон сохраняет расширение, счётчик и дату', () {
    final name = applyRenameTemplate(
      pattern: '{name}_{counter}_{date}',
      originalFilename: 'sunset.jpg',
      counter: 2,
      date: DateTime(2026, 3, 4),
    );
    expect(name, 'sunset_2_20260304.jpg');
  });

  test('двоеточие в имени отклоняется до переименования', () async {
    final item = file('sunset.jpg');
    await write(item, 'pixels');
    expect(() => service.plan([item], 'a:b'), throwsA(isA<FormatException>()));
    expect(await File(item.path).readAsString(), 'pixels');
  });

  test(
    'переименование сохраняет id и обновляет только ожидающие задания',
    () async {
      final item = file('sunset.jpg', title: 'Dawn');
      await write(item, 'pixels');
      await helper.insertUploadJob(job(item, UploadJobStatus.pending));
      await helper.insertUploadJob(job(item, UploadJobStatus.success));

      final planned = await service.plan(
        [item],
        '{name}_edit',
        date: DateTime(2026, 1, 2),
      );
      final result = await service.apply(
        [item],
        planned,
        CollisionResolution.skip,
      );

      final renamed = p.join(tempDir.path, 'sunset_edit.jpg');
      expect(result.pathChanges[item.path], renamed);
      expect(await File(renamed).readAsString(), 'pixels');
      expect(await File(item.path).exists(), isFalse);
      final stored = await helper.getAllFiles();
      expect(stored.single.id, item.id);
      expect(stored.single.path, renamed);
      expect(stored.single.metadataTitle, 'Dawn');
      final storedJobs = await helper.getUploadJobs();
      final pending = storedJobs.singleWhere(
        (entry) => entry.status == UploadJobStatus.pending,
      );
      final success = storedJobs.singleWhere(
        (entry) => entry.status == UploadJobStatus.success,
      );
      expect(pending.filePath, renamed);
      expect(success.filePath, item.path);
    },
  );

  test('коллизия не перезаписывает файл, суффикс даёт свободное имя', () async {
    final first = file('a.jpg', id: 'a');
    final second = file('b.jpg', id: 'b');
    await write(first, 'one');
    await write(second, 'two');

    final planned = await service.plan([first, second], 'same');
    expect(planned.every((item) => item.collides), isTrue);

    final cancelled = await service.apply(
      [first, second],
      planned,
      CollisionResolution.cancelAll,
    );
    expect(cancelled.cancelled, isTrue);
    expect(await File(first.path).readAsString(), 'one');

    final applied = await service.apply(
      [first, second],
      planned,
      CollisionResolution.autoSuffix,
    );
    expect(
      applied.pathChanges.values,
      contains(p.join(tempDir.path, 'same (1).jpg')),
    );
    expect(
      applied.pathChanges.values,
      contains(p.join(tempDir.path, 'same (2).jpg')),
    );
    expect(await File(p.join(tempDir.path, 'same.jpg')).exists(), isFalse);
  });

  test('занятый загрузкой файл не переименовывается', () async {
    final item = file('sunset.jpg');
    await write(item, 'pixels');
    jobs = [job(item, UploadJobStatus.uploading)];
    final planned = await service.plan([item], '{name}_next');
    expect(
      () => service.apply([item], planned, CollisionResolution.skip),
      throwsA(isA<FileOperationBlocked>()),
    );
    expect(await File(item.path).exists(), isTrue);
    expect((await helper.getAllFiles()).single.path, item.path);
  });
}
