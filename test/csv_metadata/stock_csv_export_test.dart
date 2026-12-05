import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/services/csv_metadata_service.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/upload_job.dart';

AppFile _file({
  String filename = 'clip.mp4',
  String title = 'Title',
  String description = 'Описание ролика',
  String? keywords,
  int keywordCount = 7,
  bool isEditorial = false,
}) {
  return AppFile(
    id: filename,
    path: '/videos/$filename',
    filename: filename,
    metadataTitle: title,
    metadataDescription: description,
    metadataKeywords:
        keywords ?? List.generate(keywordCount, (i) => 'k$i').join(','),
    isEditorial: isEditorial,
    createdAt: 1,
  );
}

String _adobeCsv(int extraChars) {
  return const ListToCsvConverter().convert([
    CsvMetadataService.adobeColumns,
    ['a.mp4', 't', 'a,b,c,d,e${'x' * extraChars}', '', ''],
  ]);
}

void main() {
  group('Adobe Stock CSV', () {
    test('escapes commas, quotes and newlines without changing the text', () {
      final title = 'Say "Hello",\nworld';
      final doc = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        _file(title: title, keywords: ' one, two ,three,four, five '),
      ]);

      expect(doc.errors, isEmpty);
      expect(doc.parts, hasLength(1));
      expect(doc.parts.single, contains('"Say ""Hello"",'));
      expect(doc.parts.single, contains('\nworld"'));
      expect(
        doc.parts.single,
        const ListToCsvConverter().convert([
          CsvMetadataService.adobeColumns,
          ['clip.mp4', title, 'one,two,three,four,five', '', ''],
        ]),
      );

      final row = CsvMetadataService.parseCsv(doc.parts.single).single;
      expect(row['Title'], title);
      expect(row['Keywords'], 'one,two,three,four,five');
      expect(row['Category'], isEmpty);
      expect(row['Releases'], isEmpty);
    });

    test('writes the Adobe category number when the file has one', () {
      final doc = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        _file(keywordCount: 5).copyWith(adobeCategory: 12),
      ]);

      expect(doc.errors, isEmpty);
      expect(
        CsvMetadataService.parseCsv(doc.parts.single).single['Category'],
        '12',
      );
    });

    test('rejects rows outside filename, title and keyword limits', () {
      final okName = '${'a' * 26}.mp4';
      final longName = '${'b' * 27}.mp4';
      final doc = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        _file(filename: okName, title: 't' * 70, keywordCount: 5),
        _file(filename: 'fifty.mp4', keywordCount: 50),
        _file(filename: longName, title: 'ok'),
        _file(filename: 'long-title.mp4', title: 'LONG${'t' * 70}'),
        _file(filename: 'few.mp4', keywordCount: 4),
        _file(filename: 'many.mp4', keywordCount: 51),
        _file(filename: ''),
      ]);

      expect(doc.parts, hasLength(1));
      final rows = CsvMetadataService.parseCsv(doc.parts.single);
      expect(rows.map((row) => row['Filename']), [okName, 'fifty.mp4']);
      expect(rows.first['Title'], 't' * 70);
      expect(doc.parts.single.contains('LONG'), isFalse);
      expect(doc.parts.single.contains(longName), isFalse);

      final skipped = {for (final error in doc.errors) error.filename};
      expect(skipped, {longName, 'long-title.mp4', 'few.mp4', 'many.mp4', ''});
      expect(
        doc.errors.firstWhere((error) => error.filename == longName).message,
        contains('30'),
      );
      expect(
        doc.errors.firstWhere((error) => error.filename == 'few.mp4').message,
        contains('5–50'),
      );
    });

    test('splits after 5000 data rows and keeps each part within 1 MB', () {
      final files = [
        for (var i = 0; i < 5001; i++)
          _file(
            filename: 'c${i.toString().padLeft(4, '0')}.mp4',
            keywordCount: 5,
          ),
      ];
      final doc = CsvMetadataService.exportStockCsv(
        StockCsvProfile.adobe,
        files,
      );

      expect(doc.errors, isEmpty);
      expect(doc.parts, hasLength(2));
      expect(CsvMetadataService.parseCsv(doc.parts[0]), hasLength(5000));
      expect(CsvMetadataService.parseCsv(doc.parts[1]), hasLength(1));
      for (final part in doc.parts) {
        expect(
          utf8.encode(part).length,
          lessThanOrEqualTo(CsvMetadataService.maxStockCsvBytes),
        );
      }
    });

    test('a single oversized row is an error and two large rows split', () {
      final base = utf8.encode(_adobeCsv(0)).length;
      final fit = CsvMetadataService.maxStockCsvBytes - base;
      final fitting = _file(
        filename: 'a.mp4',
        title: 't',
        keywords: 'a,b,c,d,e${'x' * fit}',
        keywordCount: 5,
      );
      final oversized = _file(
        filename: 'big.mp4',
        title: 't',
        keywords: 'a,b,c,d,e${'x' * (fit + 1)}',
        keywordCount: 5,
      );

      final one = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        fitting,
      ]);
      expect(one.errors, isEmpty);
      expect(
        utf8.encode(one.parts.single).length,
        CsvMetadataService.maxStockCsvBytes,
      );

      final tooBig = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        oversized,
      ]);
      expect(tooBig.parts, isEmpty);
      expect(tooBig.errors.single.message, contains('1 МБ'));

      final split = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        fitting,
        _file(filename: 'b.mp4', title: 't', keywords: 'a,b,c,d,e${'x' * fit}'),
      ]);
      expect(split.errors, isEmpty);
      expect(split.parts, hasLength(2));
      for (final part in split.parts) {
        expect(
          utf8.encode(part).length,
          lessThanOrEqualTo(CsvMetadataService.maxStockCsvBytes),
        );
      }
    });
  });

  group('Shutterstock CSV', () {
    test('writes portal columns, editorial yes/no and fixed illustration', () {
      final description = 'd' * 200;
      final doc = CsvMetadataService.exportStockCsv(
        StockCsvProfile.shutterstock,
        [
          _file(
            description: '  $description  ',
            keywordCount: 7,
            isEditorial: true,
          ),
          _file(
            filename: 'plain.mp4',
            description: 'abcde',
            keywordCount: 50,
            isEditorial: false,
          ).copyWith(shutterstockCategories: ['Nature', 'People']),
        ],
      );

      expect(doc.errors, isEmpty);
      final rows = CsvMetadataService.parseCsv(doc.parts.single);
      expect(rows[0]['Description'], description);
      expect(rows[0]['Editorial'], 'yes');
      expect(rows[0]['Illustration'], 'no');
      expect(rows[0]['Mature Content'], 'no');
      expect(rows[0]['Categories'], isEmpty);
      expect(rows[1]['Editorial'], 'no');
      expect(rows[1]['Categories'], 'Nature,People');
      expect(rows[1]['Keywords']!.split(','), hasLength(50));
    });

    test(
      'rejects description and keyword counts outside  the portal range',
      () {
        final longName = '${'n' * 36}.mp4';
        final doc = CsvMetadataService.exportStockCsv(
          StockCsvProfile.shutterstock,
          [
            _file(filename: longName, description: 'd' * 5, keywordCount: 7),
            _file(filename: 'short.mp4', description: 'abcd', keywordCount: 7),
            _file(
              filename: 'huge.mp4',
              description: 'd' * 201,
              keywordCount: 7,
            ),
            _file(filename: 'keys.mp4', description: 'abcde', keywordCount: 6),
            _file(
              filename: 'too-many.mp4',
              description: 'abcde',
              keywordCount: 51,
            ),
          ],
        );

        final rows = CsvMetadataService.parseCsv(doc.parts.single);
        expect(rows.single['Filename'], longName);
        expect(doc.errors.map((error) => error.filename), [
          'short.mp4',
          'huge.mp4',
          'keys.mp4',
          'too-many.mp4',
        ]);
        expect(doc.parts.single.contains('abcd'), isFalse);
      },
    );
  });

  group('files on disk', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('stock-csv');
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test('writes UTF-8 parts next to the chosen path', () async {
      final doc = CsvMetadataService.exportStockCsv(StockCsvProfile.adobe, [
        for (var i = 0; i < 5001; i++)
          _file(
            filename: 'c${i.toString().padLeft(4, '0')}.mp4',
            title: 'Заголовок',
            keywordCount: 5,
          ),
      ]);
      final target = '${directory.path}${Platform.pathSeparator}adobe.csv';
      final paths = await CsvMetadataService.writeStockCsv(doc, target);

      expect(paths, [
        target,
        '${directory.path}${Platform.pathSeparator}adobe-2.csv',
      ]);
      expect(
        CsvMetadataService.stockCsvPartPaths(target, 3)[2],
        endsWith('adobe-3.csv'),
      );

      final bytes = await File(paths.first).readAsBytes();
      expect(bytes.length < 3 || bytes[0] != 0xEF, isTrue);
      expect(utf8.decode(bytes), contains('Заголовок'));
      expect(await File(paths[1]).readAsString(), doc.parts[1]);
    });
  });

  test('uploaded batch keeps successful videos of the chosen stock', () {
    UploadJob job({
      required String id,
      required String fileId,
      required String filename,
      required String stockKey,
      required UploadJobStatus status,
      int updatedAt = 0,
    }) {
      return UploadJob(
        id: id,
        fileId: fileId,
        filePath: '/videos/$filename',
        filename: filename,
        stockKey: stockKey,
        protocol: UploadProtocol.sftp,
        status: status,
        createdAt: updatedAt,
        updatedAt: updatedAt,
      );
    }

    final catalog = [
      _file(filename: 'one.mp4', title: 'Первый'),
      _file(filename: 'two.mp4', title: 'Второй'),
      _file(filename: 'photo.jpg', title: 'Фото'),
    ];
    final files = CsvMetadataService.filesForSuccessfulStockVideos(
      stockKey: 'adobe',
      catalog: catalog,
      jobs: [
        job(
          id: '1',
          fileId: 'one.mp4',
          filename: 'one.mp4',
          stockKey: 'adobe',
          status: UploadJobStatus.success,
          updatedAt: 2,
        ),
        job(
          id: '1b',
          fileId: 'one.mp4',
          filename: 'one.mp4',
          stockKey: 'adobe',
          status: UploadJobStatus.success,
          updatedAt: 3,
        ),
        job(
          id: '2',
          fileId: 'two.mp4',
          filename: 'two.mp4',
          stockKey: 'adobe',
          status: UploadJobStatus.pending,
          updatedAt: 1,
        ),
        job(
          id: '3',
          fileId: 'photo.jpg',
          filename: 'photo.jpg',
          stockKey: 'adobe',
          status: UploadJobStatus.success,
          updatedAt: 4,
        ),
        job(
          id: '4',
          fileId: 'ss.mp4',
          filename: 'ss.mp4',
          stockKey: 'shutterstock',
          status: UploadJobStatus.success,
          updatedAt: 5,
        ),
        job(
          id: '5',
          fileId: 'missing.mov',
          filename: 'missing.mov',
          stockKey: 'adobe',
          status: UploadJobStatus.success,
          updatedAt: 1,
        ),
      ],
    );

    expect(files.map((file) => file.filename), ['missing.mov', 'one.mp4']);
    expect(files[1].metadataTitle, 'Первый');
    expect(files.first.metadataTitle, isNull);
  });
}
