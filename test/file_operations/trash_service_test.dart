import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stock_flow/core/database/database_helper.dart';
import 'package:stock_flow/features/file_operations/data/file_lock_manager.dart';
import 'package:stock_flow/features/file_operations/domain/trash_exceptions.dart';
import 'package:stock_flow/features/file_operations/services/trash_service.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const channel = MethodChannel('stock_flow/trash');
  late Directory tempDir;
  late DatabaseHelper helper;
  late TrashService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sf_trash_');
    helper = DatabaseHelper.forTest(tempDir.path);
    service = TrashService(
      helper,
      FileLockManager(readUploadJobs: () async => const []),
      channel: channel,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await (await helper.database).close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<AppFile> sample() async {
    final path = p.join(tempDir.path, 'sunset.jpg');
    await File(path).writeAsString('pixels');
    final file = AppFile(
      id: 'file-1',
      path: path,
      filename: 'sunset.jpg',
      createdAt: 1,
    );
    await helper.insertFile(file);
    await helper.insertUploadJob(
      UploadJob(
        id: 'job-1',
        fileId: file.id,
        filePath: file.path,
        filename: file.filename,
        stockKey: 'adobe',
        protocol: UploadProtocol.sftp,
        status: UploadJobStatus.success,
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    return file;
  }

  test(
    'после корзины запись каталога исчезает, история и сам файл остаются',
    () async {
      final file = await sample();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'trashItem');
            expect(call.arguments['path'], file.path);
            return null;
          });

      await service.trash(file);

      expect(await helper.getAllFiles(), isEmpty);
      expect((await helper.getUploadJobs()).single.id, 'job-1');
      expect(await File(file.path).exists(), isTrue);
    },
  );

  test('отказ корзины не удаляет файл и запись каталога', () async {
    final file = await sample();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'trash_unavailable', message: 'no');
        });

    await expectLater(
      service.trash(file),
      throwsA(isA<TrashUnavailableException>()),
    );
    expect((await helper.getAllFiles()).single.id, file.id);
    expect(await File(file.path).readAsString(), 'pixels');
  });
}
