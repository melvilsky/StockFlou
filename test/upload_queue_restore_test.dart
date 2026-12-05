import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/state/upload_queue_provider.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  UploadJob job(UploadJobStatus status) => UploadJob(
    id: '1',
    fileId: 'f',
    filePath: '/a.jpg',
    filename: 'a.jpg',
    stockKey: 'shutterstock',
    protocol: UploadProtocol.ftps,
    status: status,
    progress: 0.4,
    createdAt: 0,
    updatedAt: 0,
  );

  test('interrupted upload returns to the queue and keeps progress', () {
    final restored = resetInterruptedJob(job(UploadJobStatus.uploading));
    expect(restored.status, UploadJobStatus.pending);
    expect(restored.progress, 0.4);
    expect(uploadShouldResume(restored.progress), isTrue);
  });

  test('other statuses are left untouched', () {
    final paused = job(UploadJobStatus.paused);
    expect(identical(resetInterruptedJob(paused), paused), isTrue);
  });

  test(
    'older pending duplicates are cancelled, re-queue after success stays',
    () {
      UploadJob at(String id, UploadJobStatus status, int createdAt) =>
          job(status).let(id, createdAt);
      final result = cancelSupersededPending([
        at('new', UploadJobStatus.success, 3),
        at('dup', UploadJobStatus.pending, 2),
        at('old', UploadJobStatus.pending, 1),
      ]);
      expect(result.map((j) => j.status), [
        UploadJobStatus.success,
        UploadJobStatus.cancelled,
        UploadJobStatus.cancelled,
      ]);

      final requeued = cancelSupersededPending([
        at('again', UploadJobStatus.pending, 5),
        at('done', UploadJobStatus.success, 3),
      ]);
      expect(requeued.first.status, UploadJobStatus.pending);
    },
  );

  test('error counts only while the file has no newer upload', () {
    UploadJob at(String id, UploadJobStatus status, int createdAt) =>
        job(status).let(id, createdAt);
    expect(
      unresolvedErrors([
        at('ok', UploadJobStatus.success, 2),
        at('old', UploadJobStatus.error, 1),
      ]),
      isEmpty,
    );
    expect(
      unresolvedErrors([at('fresh', UploadJobStatus.error, 3)]).single.id,
      'fresh',
    );
  });

  test('повторный перенос двигает очередь и оставляет историю', () {
    UploadJob sample(String id, UploadJobStatus status, String path) =>
        UploadJob(
          id: id,
          fileId: 'f',
          filePath: path,
          filename: path.split('/').last,
          stockKey: 'adobe',
          protocol: UploadProtocol.sftp,
          status: status,
          createdAt: 1,
          updatedAt: 1,
        );
    final original = '/old/sunset.jpg';
    final first = relocateQueuedJobs(
      [
        sample('pending', UploadJobStatus.pending, original),
        sample('paused', UploadJobStatus.paused, original),
        sample('uploading', UploadJobStatus.uploading, original),
        sample('success', UploadJobStatus.success, original),
        sample('error', UploadJobStatus.error, original),
        sample('cancelled', UploadJobStatus.cancelled, original),
        sample('other', UploadJobStatus.pending, '/keep/a.jpg'),
      ],
      {original: '/mid/sunset copy.jpg'},
      updatedAt: 9,
    );
    expect(first[0].filePath, '/mid/sunset copy.jpg');
    expect(first[0].filename, 'sunset copy.jpg');
    expect(first[0].updatedAt, 9);
    expect(first[1].filePath, '/mid/sunset copy.jpg');
    expect(first[2].filePath, original);
    expect(first[3].filePath, original);
    expect(first[3].filename, 'sunset.jpg');
    expect(first[4].filePath, original);
    expect(first[5].filePath, original);
    expect(first[6].filePath, '/keep/a.jpg');

    final second = relocateQueuedJobs(first, {
      '/mid/sunset copy.jpg': '/new/album.jpg',
    }, updatedAt: 10);
    expect(second[0].filePath, '/new/album.jpg');
    expect(second[0].filename, 'album.jpg');
    expect(second[1].filePath, '/new/album.jpg');
    expect(second[2].filePath, original);
    expect(second[3].filePath, original);
    expect(second[4].filePath, original);
    expect(second[5].filePath, original);
    expect(
      identical(relocateQueuedJobs(second, {'/missing': '/x'}), second),
      isTrue,
    );
  });
}

extension on UploadJob {
  UploadJob let(String id, int createdAt) => UploadJob(
    id: id,
    fileId: fileId,
    filePath: filePath,
    filename: filename,
    stockKey: stockKey,
    protocol: protocol,
    status: status,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}
