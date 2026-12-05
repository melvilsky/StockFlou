import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/services/metadata_service.dart';
import 'package:stock_flow/models/video_tech_info.dart';

class _FakeRunner {
  _FakeRunner(this._response);

  final Future<ProcessResult> Function(String executable, List<String> args)
  _response;

  final List<List<String>> capturedArgs = [];
  var calls = 0;

  Future<ProcessResult> call(String executable, List<String> arguments) async {
    calls++;
    capturedArgs.add(List<String>.of(arguments));
    return _response(executable, arguments);
  }

  List<String> get lastArgs => capturedArgs.last;
}

ProcessResult _ok(String stdout) => ProcessResult(1, 0, stdout, '');

ProcessResult _fail(int exitCode, String stderr) =>
    ProcessResult(1, exitCode, '', stderr);

String _fixture(String name) =>
    File('test/metadata_service/fixtures/$name').readAsStringSync();

void main() {
  group('VideoTechInfo.fromExiftool', () {
    test('parses the exiftool audio fixture', () {
      final info = _parseFixture('exiftool_video_audio.json');

      expect(info.fileSizeBytes, 6840);
      expect(info.durationSeconds, 1);
      expect(info.width, 64);
      expect(info.height, 64);
      expect(info.fps, 25);
      expect(info.codec, 'Lavc63.1.102 libx264');
      expect(info.hasAudio, isTrue);
    });

    test('parses the exiftool silent fixture', () {
      final info = _parseFixture('exiftool_video_silent.json');

      expect(info.fileSizeBytes, 2848);
      expect(info.durationSeconds, closeTo(1.5015, 0.0000001));
      expect(info.width, 320);
      expect(info.height, 180);
      expect(info.fps, closeTo(29.97002997003, 0.0000000001));
      expect(info.codec, 'Lavc63.1.102 libx264');
      expect(info.hasAudio, isFalse);
    });

    test('accepts timecode, unit suffix, ratio fps and fallbacks', () {
      final info = VideoTechInfo.fromExiftool({
        'FileSize': '2048',
        'MediaDuration': '0:00:15.04',
        'SourceImageWidth': 1920,
        'SourceImageHeight': '1080',
        'AvgFrameRate': '30000/1001',
        'CompressorName': 'none',
        'CompressorID': 'hvc1',
        'AudioChannels': 0,
        'AudioFormat': 'none',
        'AudioSampleRate': 0,
      });

      expect(info.fileSizeBytes, 2048);
      expect(info.durationSeconds, closeTo(15.04, 0.0000001));
      expect(info.width, 1920);
      expect(info.height, 1080);
      expect(info.fps, closeTo(30000 / 1001, 0.0000001));
      expect(info.codec, 'hvc1');
      expect(info.hasAudio, isFalse);
    });

    test('ignores human file size and reads a sample rate as audio', () {
      final info = VideoTechInfo.fromExiftool({
        'FileSize': '2.8 kB',
        'Duration': '1.50 s',
        'ImageWidth': 0,
        'VideoFrameRate': 0,
        'AvgFrameRate': '24 fps',
        'AudioSampleRate': 48000,
      });

      expect(info.fileSizeBytes, isNull);
      expect(info.durationSeconds, 1.5);
      expect(info.width, isNull);
      expect(info.fps, 24);
      expect(info.codec, isNull);
      expect(info.hasAudio, isTrue);
    });

    test('reads an hour-long timecode', () {
      final info = VideoTechInfo.fromExiftool({'Duration': '1:02:03'});

      expect(info.durationSeconds, 3723);
    });
  });

  group('readVideoTechInfo', () {
    test(
      'sends a read-only numeric exiftool command and parses the fixture',
      () async {
        final runner = _FakeRunner(
          (executable, args) async =>
              _ok(_fixture('exiftool_video_audio.json')),
        );

        final info = await MetadataService.readVideoTechInfo(
          filePath: '/dir/clip.mp4',
          runProcess: runner.call,
        );

        expect(info, isNotNull);
        expect(info!.fileSizeBytes, 6840);
        expect(info.hasAudio, isTrue);
        final args = runner.lastArgs;
        expect(args.first, '-json');
        expect(args, contains('-n'));
        expect(args, contains('-Duration'));
        expect(args, contains('-CompressorID'));
        expect(args, isNot(contains('-overwrite_original')));
        expect(args.where((arg) => arg.contains('=')), isEmpty);
        expect(args.last, '/dir/clip.mp4');
      },
    );

    test('returns null when exiftool fails or JSON is empty', () async {
      final failed = _FakeRunner(
        (executable, args) async => _fail(1, 'Error: File not found'),
      );
      expect(
        await MetadataService.readVideoTechInfo(
          filePath: '/missing.mp4',
          runProcess: failed.call,
        ),
        isNull,
      );

      final empty = _FakeRunner((executable, args) async => _ok('[]'));
      expect(
        await MetadataService.readVideoTechInfo(
          filePath: '/clip.mp4',
          runProcess: empty.call,
        ),
        isNull,
      );

      final broken = _FakeRunner((executable, args) async => _ok('not-json'));
      expect(
        await MetadataService.readVideoTechInfo(
          filePath: '/clip.mp4',
          runProcess: broken.call,
        ),
        isNull,
      );
    });
  });

  group('writeVideoMetadata', () {
    test(
      'writes XMP-dc and QuickTime tags without JPEG or IPTC flags',
      () async {
        const description = '«цитата» "quoted"\nline';
        final runner = _FakeRunner(
          (executable, args) async => _ok('1 image files updated'),
        );

        final result = await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.MOV',
          title: 'Заголовок',
          keywords: 'море, , закат',
          description: description,
          runProcess: runner.call,
        );

        expect(result.success, isTrue);
        final args = runner.lastArgs;
        expect(
          args,
          containsAllInOrder(<String>[
            '-overwrite_original',
            '-api',
            'LargeFileSupport=1',
            '-XMP-dc:Title=Заголовок',
            '-QuickTime:Title=Заголовок',
            '-XMP-dc:Description=$description',
            '-QuickTime:Description=$description',
            '-XMP-dc:Subject=',
            '-XMP-dc:Subject=море',
            '-XMP-dc:Subject=закат',
            '-QuickTime:Keywords=море, закат',
            '/dir/clip.MOV',
          ]),
        );
        expect(args.where((arg) => arg.contains('IPTC')), isEmpty);
        expect(args.where((arg) => arg.startsWith('-Keywords')), isEmpty);
        expect(args.where((arg) => arg.startsWith('-Subject')), isEmpty);
        expect(args.where((arg) => arg.startsWith('-ObjectName')), isEmpty);
        expect(
          args.where((arg) => arg.startsWith('-Caption-Abstract')),
          isEmpty,
        );
        expect(
          args.where((arg) => arg.startsWith('-ImageDescription')),
          isEmpty,
        );
        expect(args.where((arg) => arg.startsWith('-Headline')), isEmpty);
        expect(
          args.where((arg) => arg.startsWith('-CodedCharacterSet')),
          isEmpty,
        );
        expect(args.where((arg) => arg.contains('photoshop')), isEmpty);
      },
    );

    test(
      'null description is left untouched and empty description is cleared',
      () async {
        final runner = _FakeRunner(
          (executable, args) async => _ok('1 image files updated'),
        );

        await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.mp4',
          title: 'T',
          keywords: '',
          description: null,
          runProcess: runner.call,
        );
        expect(
          runner.lastArgs.where((arg) => arg.contains('Description')),
          isEmpty,
        );
        expect(runner.lastArgs, contains('-QuickTime:Keywords='));
        expect(
          runner.lastArgs.where((arg) => arg.startsWith('-XMP-dc:Subject=')),
          ['-XMP-dc:Subject='],
        );

        await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.mp4',
          title: 'T',
          keywords: 'a',
          description: '',
          runProcess: runner.call,
        );
        expect(
          runner.capturedArgs.last,
          containsAllInOrder(<String>[
            '-XMP-dc:Description=',
            '-QuickTime:Description=',
          ]),
        );
      },
    );

    test(
      'refuses containers other than mov and mp4 without running exiftool',
      () async {
        final runner = _FakeRunner(
          (executable, args) async => _ok('1 image files updated'),
        );

        final result = await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.jpg',
          title: 'T',
          keywords: 'a',
          runProcess: runner.call,
        );

        expect(result.success, isFalse);
        expect(result.errorMessage, contains('.mov'));
        expect(runner.calls, 0);
        expect(MetadataService.isWriting('/dir/clip.jpg'), isFalse);
      },
    );

    test(
      'reports exiftool failures and stays locked only while running',
      () async {
        final failed = await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.mp4',
          title: 'T',
          keywords: 'a',
          runProcess:
              (executable, args) async => _fail(2, 'Error: not writable'),
        );
        expect(failed.success, isFalse);
        expect(failed.errorMessage, 'Error: not writable');

        final gate = Completer<void>();
        final pending = MetadataService.writeVideoMetadata(
          filePath: '/dir/locked.mp4',
          title: 'T',
          keywords: 'a',
          runProcess: (executable, args) async {
            await gate.future;
            return _ok('1 image files updated');
          },
        );
        await Future<void>.delayed(Duration.zero);
        expect(MetadataService.isWriting('/dir/locked.mp4'), isTrue);
        gate.complete();
        expect((await pending).success, isTrue);
        expect(MetadataService.isWriting('/dir/locked.mp4'), isFalse);
      },
    );

    test('refreshes the fingerprint only after a successful rewrite', () async {
      final refreshed = <String>[];
      MetadataService.fingerprintRefresh = (path) async {
        refreshed.add(path);
      };
      try {
        await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.mp4',
          title: 'T',
          keywords: 'a',
          runProcess: (executable, args) async => _fail(1, 'Error: busy'),
        );
        expect(refreshed, isEmpty);

        await MetadataService.writeVideoMetadata(
          filePath: '/dir/clip.mp4',
          title: 'T',
          keywords: 'a',
          runProcess: (executable, args) async => _ok('1 image files updated'),
        );
        expect(refreshed, ['/dir/clip.mp4']);
      } finally {
        MetadataService.fingerprintRefresh = null;
      }
    });
  });
}

VideoTechInfo _parseFixture(String name) {
  final decoded = jsonDecode(_fixture(name)) as List<dynamic>;
  return VideoTechInfo.fromExiftool(decoded.first as Map<String, dynamic>);
}
