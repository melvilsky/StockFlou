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

  test('interrupted upload returns to the queue after restart', () {
    final restored = resetInterruptedJob(job(UploadJobStatus.uploading));
    expect(restored.status, UploadJobStatus.pending);
    expect(restored.progress, 0);
  });

  test('other statuses are left untouched', () {
    final paused = job(UploadJobStatus.paused);
    expect(identical(resetInterruptedJob(paused), paused), isTrue);
  });

  test('older pending duplicates are cancelled, re-queue after success stays', () {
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
  });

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
