import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stock_flow/core/database/database_helper.dart';
import 'package:stock_flow/models/app_file.dart';

void main() {
  sqfliteFfiInit();
  final databaseFactory = databaseFactoryFfi;

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sf_categories_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  AppFile sample({
    int? adobeCategory,
    List<String> shutterstockCategories = const [],
  }) {
    return AppFile(
      id: 'file-1',
      path: '/media/clip.mov',
      filename: 'clip.mov',
      metadataTitle: 'Harbor',
      createdAt: 1700000000,
      tags: const ['ai_generated'],
      adobeCategory: adobeCategory,
      shutterstockCategories: shutterstockCategories,
    );
  }

  test('Adobe category is 1–21 and Shutterstock video list allows at most two', () {
    expect(
      () => sample(adobeCategory: 0),
      throwsArgumentError,
    );
    expect(
      () => sample(adobeCategory: 22),
      throwsArgumentError,
    );
    expect(
      () => sample(shutterstockCategories: const ['Arts']),
      throwsArgumentError,
    );
    expect(
      () => sample(shutterstockCategories: const ['People', 'People']),
      throwsArgumentError,
    );
    expect(
      () => sample(
        shutterstockCategories: const ['People', 'Nature', 'Science'],
      ),
      throwsArgumentError,
    );

    final file = sample(
      adobeCategory: 11,
      shutterstockCategories: const ['People', 'Nature'],
    );
    final cleared = file.copyWith(
      adobeCategory: null,
      shutterstockCategories: const [],
    );
    expect(cleared.adobeCategory, isNull);
    expect(cleared.shutterstockCategories, isEmpty);
    expect(file.adobeCategory, 11);

    final map = file.toMap();
    expect(map['adobe_category'], 11);
    expect(map['shutterstock_categories'], 'People,Nature');

    final restored = AppFile.fromMap({
      ...map,
      'shutterstock_categories': 'People, Nature',
    });
    expect(restored.shutterstockCategories, ['People', 'Nature']);

    final legacy = AppFile.fromMap({
      'id': 'old',
      'path': '/media/old.mov',
      'filename': 'old.mov',
      'created_at': 1,
    });
    expect(legacy.adobeCategory, isNull);
    expect(legacy.shutterstockCategories, isEmpty);
  });

  test('Fresh database stores and reloads stock categories', () async {
    final helper = DatabaseHelper.forTest(tempDir.path);
    final file = sample(
      adobeCategory: 21,
      shutterstockCategories: const ['Transportation', 'Holidays'],
    );

    await helper.insertFile(file);
    final stored = await helper.getFileByPath(file.path);
    expect(stored?.adobeCategory, 21);
    expect(stored?.shutterstockCategories, ['Transportation', 'Holidays']);

    await helper.updateFile(
      file.copyWith(adobeCategory: null, shutterstockCategories: const ['People']),
    );
    final updated = (await helper.getAllFiles()).single;
    expect(updated.adobeCategory, isNull);
    expect(updated.shutterstockCategories, ['People']);
    expect(updated.metadataTitle, 'Harbor');
    expect(updated.tags, ['ai_generated']);

    await (await helper.database).close();
  });

  test('Upgrade from v9 keeps rows and leaves categories empty', () async {
    final dbPath = p.join(tempDir.path, 'stock_flow_state.db');
    final v9 = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 9,
        onCreate: (db, version) async {
          await db.execute('''
CREATE TABLE files (
  id TEXT PRIMARY KEY,
  path TEXT NOT NULL,
  filename TEXT NOT NULL,
  metadata_title TEXT,
  metadata_description TEXT,
  metadata_keywords TEXT,
  is_editorial INTEGER NOT NULL DEFAULT 0,
  editorial_city TEXT,
  editorial_country TEXT,
  editorial_date INTEGER,
  workflow_status TEXT NOT NULL DEFAULT 'new',
  created_at INTEGER NOT NULL,
  tags TEXT NOT NULL DEFAULT '',
  fingerprint TEXT
)
''');
        },
      ),
    );
    await v9.insert('files', {
      'id': 'file-1',
      'path': '/media/clip.mov',
      'filename': 'clip.mov',
      'metadata_title': 'Harbor',
      'is_editorial': 0,
      'workflow_status': 'new',
      'created_at': 1700000000,
      'tags': 'ai_generated',
    });
    await v9.close();

    final helper = DatabaseHelper.forTest(tempDir.path);
    final db = await helper.database;

    final version =
        (await db.rawQuery('PRAGMA user_version')).first.values.first;
    expect(version, DatabaseHelper.databaseVersion);

    final columns = await db.rawQuery('PRAGMA table_info(files)');
    final names = columns.map((row) => row['name']).toSet();
    expect(names, containsAll(['adobe_category', 'shutterstock_categories']));

    final files = await helper.getAllFiles();
    expect(files, hasLength(1));
    expect(files.single.metadataTitle, 'Harbor');
    expect(files.single.tags, ['ai_generated']);
    expect(files.single.adobeCategory, isNull);
    expect(files.single.shutterstockCategories, isEmpty);

    expect(await File('$dbPath.bak-v9').exists(), isTrue);

    await helper.updateFile(
      files.single.copyWith(
        adobeCategory: 3,
        shutterstockCategories: const ['Business/Finance'],
      ),
    );
    final reloaded = await helper.getFileByPath('/media/clip.mov');
    expect(reloaded?.adobeCategory, 3);
    expect(reloaded?.shutterstockCategories, ['Business/Finance']);

    await db.close();
  });
}
