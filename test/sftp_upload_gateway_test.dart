import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/services/upload/sftp_upload_gateway.dart';
import 'package:stock_flow/core/services/upload/stock_upload_gateway.dart';
import 'package:stock_flow/core/state/upload_queue_provider.dart';
import 'package:stock_flow/models/stock_credentials.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  group('sftp pipeline', () {
    test('1 GiB is not ~65536 sequential round trips', () {
      const gib = 1024 * 1024 * 1024;
      const legacyPacket = 16 * 1024;
      expect(gib ~/ legacyPacket, 65536);
      expect(sftpWriteBlockSize, inInclusiveRange(256 * 1024, 1024 * 1024));
      expect(sftpPipelineDepth, greaterThan(1));

      final blocks = (gib + sftpWriteBlockSize - 1) ~/ sftpWriteBlockSize;
      final trips = sftpSequentialRoundTrips(gib);
      expect(trips, (blocks + sftpPipelineDepth - 1) ~/ sftpPipelineDepth);
      expect(trips, lessThan(65536 ~/ 10));
    });

    test(
      'assembles the file by offsets when writes finish out of order',
      () async {
        const blockSize = 1000;
        const depth = 4;
        final source = Uint8List.fromList([
          for (var i = 0; i < blockSize * 10; i++) (i * 3) % 256,
        ]);
        final parts = <int, Uint8List>{};
        final finished = <int>[];
        var inFlight = 0;
        var maxInFlight = 0;

        await sftpPipelineAcks(
          source: _splitUneven(source),
          fileSize: source.length,
          blockSize: blockSize,
          pipelineDepth: depth,
          writeBlock: (data, offset) async {
            inFlight++;
            if (inFlight > maxInFlight) maxInFlight = inFlight;
            try {
              await Future<void>.delayed(
                Duration(milliseconds: offset == 0 ? 80 : 5),
              );
              finished.add(offset);
              parts[offset] = Uint8List.fromList(data);
            } finally {
              inFlight--;
            }
          },
        ).drain<void>();

        expect(maxInFlight, depth);
        expect(finished.first, isNot(0));
        expect(parts, hasLength(10));
        expect(_assemble(parts, source.length), source);
      },
    );

    test(
      'default block size keeps a short tail at its absolute offset',
      () async {
        final length = sftpWriteBlockSize + 3;
        final source = Uint8List.fromList([
          for (var i = 0; i < length; i++) i % 251,
        ]);
        final parts = <int, Uint8List>{};

        await sftpPipelineAcks(
          source: _splitUneven(source),
          fileSize: length,
          writeBlock: (data, offset) async {
            parts[offset] = Uint8List.fromList(data);
          },
        ).drain<void>();

        expect(parts.keys.toList()..sort(), [0, sftpWriteBlockSize]);
        expect(parts[0]!.length, sftpWriteBlockSize);
        expect(parts[sftpWriteBlockSize]!.length, 3);
        expect(_assemble(parts, length), source);
      },
    );

    test('a failed block fails the upload', () async {
      const blockSize = 1000;
      final source = Uint8List(blockSize * 3);
      await expectLater(
        sftpPipelineAcks(
          source: Stream<List<int>>.value(source),
          fileSize: source.length,
          blockSize: blockSize,
          pipelineDepth: 2,
          writeBlock: (data, offset) async {
            if (offset == blockSize) throw StateError('disk full');
          },
        ).drain<void>(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'disk full',
          ),
        ),
      );
    });

    test('a short read is not a successful upload', () async {
      await expectLater(
        sftpPipelineAcks(
          source: Stream<List<int>>.value(Uint8List(4)),
          fileSize: 10,
          blockSize: 4,
          pipelineDepth: 2,
          writeBlock: (data, offset) async {},
        ).drain<void>(),
        throwsA(
          isA<Exception>().having(
            (error) => '$error',
            'message',
            contains('size mismatch'),
          ),
        ),
      );
    });
  });

  group('sftp open and empty file', () {
    test('open mode truncates so a shorter retry drops the old tail', () {
      expect(
        sftpUploadOpenMode.flag,
        SftpFileOpenMode.create.flag |
            SftpFileOpenMode.write.flag |
            SftpFileOpenMode.truncate.flag,
      );
      expect(sftpUploadOpenMode.flag & SftpFileOpenMode.append.flag, 0);
    });

    test('empty file fails before the connection is opened', () async {
      final file = File(
        '${Directory.systemTemp.path}/sftp-empty-${DateTime.now().microsecondsSinceEpoch}.bin',
      );
      await file.writeAsBytes(const <int>[]);
      try {
        final events = <UploadProgressEvent>[];
        final started = DateTime.now();
        await expectLater(
          const SftpUploadGateway()
              .upload(
                job: _job(file.path),
                credentials: const StockCredentials(
                  hostname: '192.0.2.1',
                  username: 'contributor',
                  password: 'secret',
                ),
              )
              .listen(events.add)
              .asFuture<void>(),
          throwsA(
            isA<Exception>().having(
              (error) => '$error',
              'message',
              contains('File is empty'),
            ),
          ),
        );
        expect(events, isEmpty);
        expect(
          DateTime.now().difference(started),
          lessThan(const Duration(seconds: 2)),
        );
      } finally {
        if (await file.exists()) await file.delete();
      }
    });
  });

  group('sftp progress throttle', () {
    test('events follow 1–2% steps instead of every 64 KB', () {
      expect(sftpProgressStep, inInclusiveRange(0.01, 0.02));
      const fileSize = 8 * 1024 * 1024;
      const step = 64 * 1024;
      final emitted = <double>[];
      var last = 0.2;
      var bytes = 0;
      while (bytes < fileSize) {
        bytes += step;
        final progress = sftpDataProgress(bytes, fileSize);
        if (!shouldEmitSftpUploadProgress(
          progress: progress,
          lastReported: last,
          complete: bytes >= fileSize,
        )) {
          continue;
        }
        emitted.add(progress);
        last = progress;
      }

      final rawEvents = fileSize ~/ step;
      expect(rawEvents, 128);
      expect(emitted.length, lessThan(rawEvents ~/ 2));
      expect(emitted.last, closeTo(0.99, 1e-6));
      for (var i = 1; i < emitted.length; i++) {
        expect(
          emitted[i] - emitted[i - 1],
          greaterThanOrEqualTo(sftpProgressStep - 1e-9),
        );
      }
    });

    test('a sub-2% change is emitted once the timer elapses', () {
      expect(
        shouldEmitSftpUploadProgress(
          progress: 0.205,
          lastReported: 0.2,
          complete: false,
          sinceLastEmit: const Duration(milliseconds: 200),
        ),
        isFalse,
      );
      expect(
        shouldEmitSftpUploadProgress(
          progress: 0.205,
          lastReported: 0.2,
          complete: false,
          sinceLastEmit: sftpProgressMinInterval,
        ),
        isTrue,
      );
      expect(
        shouldEmitSftpUploadProgress(
          progress: 0.2,
          lastReported: 0.2,
          complete: false,
          sinceLastEmit: const Duration(seconds: 5),
        ),
        isFalse,
      );
    });

    test('the last byte of a tiny file still produces progress', () {
      expect(sftpDataProgress(1, 1), closeTo(0.99, 1e-6));
      expect(
        shouldEmitSftpUploadProgress(
          progress: sftpDataProgress(1, 1),
          lastReported: 0.2,
          complete: true,
        ),
        isTrue,
      );
    });
  });

  group('sftp resume', () {
    test('only progress past the fresh-start mark is a retry', () {
      expect(uploadResumeProgressFloor, 0.05);
      expect(uploadShouldResume(0), isFalse);
      expect(uploadShouldResume(uploadResumeProgressFloor), isFalse);
      expect(uploadShouldResume(0.06), isTrue);
    });

    test('resume continues from a shorter remote file without truncate', () {
      final plan = sftpOpenPlan(
        resume: true,
        localSize: 5000,
        remoteSize: 2500,
      );
      expect(plan.offset, 2500);
      expect(plan.mode.flag, sftpResumeOpenMode.flag);
      expect(plan.mode.flag & SftpFileOpenMode.truncate.flag, 0);
      expect(plan.mode.flag & SftpFileOpenMode.append.flag, 0);
      expect(
        sftpResumeOpenMode.flag,
        SftpFileOpenMode.create.flag | SftpFileOpenMode.write.flag,
      );
    });

    test('a fresh upload truncates even when the remote file is shorter', () {
      final plan = sftpOpenPlan(
        resume: false,
        localSize: 5000,
        remoteSize: 2500,
      );
      expect(plan.offset, 0);
      expect(plan.mode.flag, sftpUploadOpenMode.flag);
    });

    test('a remote file longer than local is rewritten from zero', () {
      final plan = sftpOpenPlan(
        resume: true,
        localSize: 5000,
        remoteSize: 8000,
      );
      expect(plan.offset, 0);
      expect(plan.mode.flag, sftpUploadOpenMode.flag);
    });

    test('a missing or empty remote file starts from zero', () {
      for (final remote in <int?>[null, 0]) {
        final plan = sftpOpenPlan(
          resume: true,
          localSize: 5000,
          remoteSize: remote,
        );
        expect(plan.offset, 0);
        expect(plan.mode.flag, sftpUploadOpenMode.flag);
      }
    });

    test('a remote file of the same size is not truncated', () {
      final plan = sftpOpenPlan(
        resume: true,
        localSize: 5000,
        remoteSize: 5000,
      );
      expect(plan.offset, 5000);
      expect(plan.mode.flag & SftpFileOpenMode.truncate.flag, 0);
    });

    test('resume writes only the tail at the remote offset', () async {
      const remote = 2500;
      const total = 4503;
      const blockSize = 1000;
      final local = Uint8List.fromList([
        for (var i = 0; i < total; i++) (i * 5) % 256,
      ]);
      final parts = <int, Uint8List>{};
      final acks =
          await sftpPipelineAcks(
            source: _splitUneven(Uint8List.sublistView(local, remote)),
            fileSize: total,
            startOffset: remote,
            blockSize: blockSize,
            pipelineDepth: 3,
            writeBlock: (data, offset) async {
              parts[offset] = Uint8List.fromList(data);
            },
          ).toList();

      expect(parts.keys.toList()..sort(), [2500, 3500, 4500]);
      expect(parts[4500]!.length, 3);
      expect(acks.first, greaterThanOrEqualTo(remote));
      expect(acks.last, total);
      final out = Uint8List(total);
      for (final entry in parts.entries) {
        out.setRange(entry.key, entry.key + entry.value.length, entry.value);
      }
      expect(out.sublist(remote), local.sublist(remote));
    });

    test('resume at eof does not rewrite the file', () async {
      await sftpPipelineAcks(
        source: const Stream<List<int>>.empty(),
        fileSize: 100,
        startOffset: 100,
        blockSize: 16,
        writeBlock: (data, offset) async => fail('unexpected write at $offset'),
      ).drain<void>();
    });

    test('interrupted sftp upload keeps progress for the next resume', () {
      final job = UploadJob(
        id: 'sftp-job',
        fileId: 'file',
        filePath: '/clip.mp4',
        filename: 'clip.mp4',
        stockKey: 'adobe',
        protocol: UploadProtocol.sftp,
        status: UploadJobStatus.uploading,
        progress: 0.4,
        createdAt: 0,
        updatedAt: 0,
      );
      final restored = resetInterruptedJob(job);
      expect(restored.status, UploadJobStatus.pending);
      expect(restored.progress, 0.4);
      expect(uploadShouldResume(restored.progress), isTrue);
    });
  });
}

UploadJob _job(String path) {
  return UploadJob(
    id: 'job',
    fileId: 'file',
    filePath: path,
    filename: 'clip.mp4',
    stockKey: 'adobe',
    protocol: UploadProtocol.sftp,
    createdAt: 0,
    updatedAt: 0,
  );
}

Stream<List<int>> _splitUneven(Uint8List data) async* {
  const sizes = [1, 3, 64, 1000, 4096, 7];
  var index = 0;
  var step = 0;
  while (index < data.length) {
    final size = sizes[step % sizes.length];
    final end = index + size < data.length ? index + size : data.length;
    yield data.sublist(index, end);
    index = end;
    step++;
  }
}

Uint8List _assemble(Map<int, Uint8List> parts, int size) {
  final out = Uint8List(size);
  var cursor = 0;
  final offsets = parts.keys.toList()..sort();
  for (final offset in offsets) {
    expect(offset, cursor);
    final data = parts[offset]!;
    out.setRange(offset, offset + data.length, data);
    cursor += data.length;
  }
  expect(cursor, size);
  return out;
}
