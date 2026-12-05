import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/state/upload_queue_schedule.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  UploadJob sample({
    required String id,
    required String path,
    UploadJobStatus status = UploadJobStatus.pending,
    double progress = 0,
    String? error,
    UploadProtocol protocol = UploadProtocol.sftp,
  }) {
    return UploadJob(
      id: id,
      fileId: id,
      filePath: path,
      filename: path.split('/').last,
      stockKey: protocol == UploadProtocol.ftps ? 'shutterstock' : 'adobe',
      protocol: protocol,
      status: status,
      progress: progress,
      errorMessage: error,
      createdAt: 1,
      updatedAt: 1,
    );
  }

  test('прогресс пишется шагом 5 % или при смене статуса', () {
    final uploading = sample(
      id: 'v',
      path: '/clip.mp4',
      status: UploadJobStatus.uploading,
      progress: 0.05,
    );
    expect(
      shouldPersistUploadJob(uploading, uploading.copyWith(progress: 0.09)),
      isFalse,
    );
    expect(
      shouldPersistUploadJob(uploading, uploading.copyWith(progress: 0.10)),
      isTrue,
    );
    expect(
      shouldPersistUploadJob(
        uploading.copyWith(progress: 0.10),
        uploading.copyWith(progress: 0.14),
      ),
      isFalse,
    );
    expect(
      shouldPersistUploadJob(
        uploading,
        uploading.copyWith(status: UploadJobStatus.paused, progress: 0.07),
      ),
      isTrue,
    );
    final fresh = uploading.copyWith(progress: 0);
    expect(
      shouldPersistUploadJob(fresh, fresh.copyWith(progress: 0.049)),
      isFalse,
    );
    expect(
      shouldPersistUploadJob(fresh, fresh.copyWith(progress: 0.05)),
      isTrue,
    );
    expect(
      shouldPersistUploadJob(
        uploading.copyWith(progress: 0.96),
        uploading.copyWith(progress: 1),
      ),
      isTrue,
    );
  });

  test('2 видео и 3 фото: одновременно 1 видео и 2 фото', () {
    final jobs = [
      sample(id: 'p1', path: '/p1.jpg'),
      sample(id: 'v1', path: '/v1.mp4'),
      sample(id: 'p2', path: '/p2.jpeg'),
      sample(id: 'v2', path: '/v2.mov'),
      sample(id: 'p3', path: '/p3.png'),
    ];
    final started = selectJobsToStart(jobs);
    expect(started.where((j) => j.id.startsWith('v')), hasLength(1));
    expect(started.where((j) => j.id.startsWith('p')), hasLength(2));
    expect(started.map((j) => j.id), ['v1', 'p1', 'p2']);
  });

  test('без видео стартуют три фото, второе видео не стартует', () {
    expect(
      selectJobsToStart([
        sample(id: 'p1', path: '/p1.jpg'),
        sample(id: 'p2', path: '/p2.jpg'),
        sample(id: 'p3', path: '/p3.jpg'),
        sample(id: 'p4', path: '/p4.jpg'),
      ]).map((j) => j.id),
      ['p1', 'p2', 'p3'],
    );

    final runningVideo = sample(
      id: 'v1',
      path: '/v1.mp4',
      status: UploadJobStatus.uploading,
    );
    expect(
      selectJobsToStart([
        runningVideo,
        sample(id: 'v2', path: '/v2.mp4'),
        sample(id: 'p1', path: '/p1.jpg'),
        sample(id: 'p2', path: '/p2.jpg'),
        sample(id: 'p3', path: '/p3.jpg'),
      ]).map((j) => j.id),
      ['p1', 'p2'],
    );
    expect(
      selectJobsToStart([runningVideo, sample(id: 'v2', path: '/v2.MP4')]),
      isEmpty,
    );
  });

  test(
    'пауза видео оставляет прогресс и подпись докачки у обоих протоколов',
    () {
      final video = sample(
        id: 'v',
        path: '/clip.mp4',
        status: UploadJobStatus.uploading,
        progress: 0.42,
      );
      final ftps = sample(
        id: 'f',
        path: '/clip.mp4',
        status: UploadJobStatus.uploading,
        progress: 0.42,
        protocol: UploadProtocol.ftps,
      );
      final photo = sample(
        id: 'p',
        path: '/still.jpg',
        status: UploadJobStatus.uploading,
        progress: 0.42,
      );
      expect(progressWhenUploadStops(video), 0.42);
      expect(progressWhenUploadStops(ftps), 0.42);
      expect(progressWhenUploadStops(photo), 0.42);
      expect(uploadShouldResume(progressWhenUploadStops(ftps)), isTrue);
      expect(uploadShouldResume(uploadResumeProgressFloor), isFalse);
      expect(
        videoRestartNote(video.copyWith(status: UploadJobStatus.paused)),
        'с места обрыва',
      );
      expect(
        videoRestartNote(video.copyWith(status: UploadJobStatus.error)),
        'повтор с места',
      );
      expect(
        videoRestartNote(ftps.copyWith(status: UploadJobStatus.paused)),
        'с места обрыва',
      );
      expect(
        videoRestartNote(ftps.copyWith(status: UploadJobStatus.error)),
        'повтор с места',
      );
      expect(videoRestartNote(video), isNull);
      expect(
        videoRestartNote(photo.copyWith(status: UploadJobStatus.paused)),
        isNull,
      );
      expect(uploadActionTooltip(video), 'Пауза — докачка с места обрыва');
      expect(
        uploadActionTooltip(video.copyWith(status: UploadJobStatus.paused)),
        'Продолжить с места обрыва',
      );
      expect(
        uploadActionTooltip(video.copyWith(status: UploadJobStatus.error)),
        'Повторить с места обрыва',
      );
      expect(uploadActionTooltip(ftps), 'Пауза — докачка с места обрыва');
      expect(
        uploadActionTooltip(ftps.copyWith(status: UploadJobStatus.paused)),
        'Продолжить с места обрыва',
      );
      expect(
        uploadActionTooltip(ftps.copyWith(status: UploadJobStatus.error)),
        'Повторить с места обрыва',
      );
      expect(uploadActionTooltip(photo), 'Пауза');
    },
  );

  test('строка передачи: размер, скорость и оставшееся время', () {
    const mb = 1024 * 1024;
    final line = formatUploadTransferLine(
      progress: 340 / 1200,
      totalBytes: 1200 * mb,
      bytesPerSecond: 8.4 * mb,
    );
    expect(line, '340 / 1200 МБ · 8,4 МБ/с · осталось 1 мин 42 с');
    expect(
      formatUploadTransferLine(
        progress: 0.1,
        totalBytes: 100 * mb,
        bytesPerSecond: 0,
      ),
      '10 / 100 МБ',
    );
  });

  test('скорость копится в окне и сбрасывается при откате прогресса', () {
    const total = 1000;
    final start = advanceUploadRate(progress: 0.1, totalBytes: total, nowMs: 0);
    expect(start.bytesPerSecond, 0);
    final early = advanceUploadRate(
      previous: start,
      progress: 0.2,
      totalBytes: total,
      nowMs: 400,
    );
    expect(early.bytesPerSecond, 0);
    expect(early.progress, 0.2);
    final measured = advanceUploadRate(
      previous: start,
      progress: 0.2,
      totalBytes: total,
      nowMs: 1000,
    );
    expect(measured.bytesPerSecond, closeTo(100, 0.001));
    final restarted = advanceUploadRate(
      previous: measured,
      progress: 0.01,
      totalBytes: total,
      nowMs: 2500,
    );
    expect(restarted.bytesPerSecond, 0);
    expect(restarted.progress, 0.01);
  });
}
