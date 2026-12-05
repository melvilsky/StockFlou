import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/constants/app_constants.dart';
import 'package:stock_flow/core/services/qc_checker.dart';
import 'package:stock_flow/models/app_file.dart';
import 'package:stock_flow/models/qc_report.dart';
import 'package:stock_flow/models/video_tech_info.dart';

void main() {
  final checker = QcChecker();

  AppFile sample({
    String path = '/clips/clip.mp4',
    String filename = 'clip.mp4',
    String? title = 'Sea cliff',
    String? description = 'Waves hit the rocks',
    String? keywords = 'sea, cliff, wave, rock, water, coast, surf',
  }) {
    return AppFile(
      id: 'file-1',
      path: path,
      filename: filename,
      metadataTitle: title,
      metadataDescription: description,
      metadataKeywords: keywords,
      createdAt: 0,
    );
  }

  List<QcIssue> fieldIssues(QcReport report, String field) =>
      report.issues.where((issue) => issue.field == field).toList();

  group('stock metadata limits', () {
    test('named constants match the stock CSV limits', () {
      expect(AppConstants.adobeVideoExtensions, ['.mov', '.mp4', '.mpg']);
      expect(AppConstants.shutterstockVideoExtensions, ['.mov', '.mp4']);
      expect(AppConstants.adobeMaxFilenameLength, 30);
      expect(AppConstants.adobeMaxTitleLength, 70);
      expect(AppConstants.adobeMinKeywords, 5);
      expect(AppConstants.shutterstockMinKeywords, 7);
      expect(AppConstants.shutterstockMinDescriptionLength, 5);
      expect(AppConstants.shutterstockMaxDescriptionLength, 200);
      expect(AppConstants.maxKeywords, 50);
      expect(AppConstants.csvMaxRowsPerFile, 5000);
      expect(AppConstants.csvMaxFileBytes, 1000 * 1000);
      expect(AppConstants.adobeMaxVideoBytes, 3900000000);
      expect(AppConstants.shutterstockMaxVideoBytes, 10000000000);
      expect(AppConstants.minVideoDurationSeconds, 5);
      expect(AppConstants.maxVideoDurationSeconds, 60);
    });
  });

  group('T12 container blocker', () {
    test('Adobe accepts mov, mp4 and mpg', () {
      for (final ext in ['.mov', '.mp4', '.mpg']) {
        final report = checker.validateFile(
          sample(path: '/clips/clip$ext', filename: 'clip$ext'),
          'adobe',
        );
        expect(fieldIssues(report, 'Container'), isEmpty, reason: ext);
      }
    });

    test('Shutterstock accepts mov and mp4', () {
      for (final ext in ['.mov', '.mp4']) {
        final report = checker.validateFile(
          sample(path: '/clips/clip$ext', filename: 'clip$ext'),
          'shutterstock',
        );
        expect(fieldIssues(report, 'Container'), isEmpty, reason: ext);
      }
    });

    test('avi, mkv and m4v are blockers for Adobe and Shutterstock', () {
      for (final stock in ['adobe', 'shutterstock']) {
        for (final ext in ['.avi', '.mkv', '.m4v']) {
          final report = checker.validateFile(
            sample(path: '/clips/clip$ext', filename: 'clip$ext'),
            stock,
          );
          final issues = fieldIssues(report, 'Container');
          expect(issues, hasLength(1), reason: '$stock $ext');
          expect(issues.single.isError, isTrue, reason: '$stock $ext');
          expect(report.hasErrors, isTrue);
        }
      }
    });

    test('Shutterstock rejects mpg', () {
      final report = checker.validateFile(
        sample(path: '/clips/clip.mpg', filename: 'clip.mpg'),
        'shutterstock',
      );
      expect(fieldIssues(report, 'Container').single.isError, isTrue);
    });

    test('photos skip the video container check', () {
      for (final stock in ['adobe', 'shutterstock']) {
        final report = checker.validateFile(
          sample(path: '/photos/still.jpg', filename: 'still.jpg'),
          stock,
        );
        expect(fieldIssues(report, 'Container'), isEmpty, reason: stock);
      }
    });

    test('extension case does not bypass the blocker', () {
      final report = checker.validateFile(
        sample(path: '/clips/clip.AVI', filename: 'clip.AVI'),
        'adobe',
      );
      expect(fieldIssues(report, 'Container').single.isError, isTrue);
    });
  });

  group('T15 metadata limits', () {
    test('Shutterstock requires at least 7 keywords', () {
      final six = checker.validateFile(
        sample(keywords: 'a, b, c, d, e, f'),
        'shutterstock',
      );
      final seven = checker.validateFile(
        sample(keywords: 'a, b, c, d, e, f, g'),
        'shutterstock',
      );

      expect(fieldIssues(six, 'Keywords').single.isError, isTrue);
      expect(fieldIssues(seven, 'Keywords'), isEmpty);
    });

    test('Adobe still requires at least 5 keywords', () {
      final four = checker.validateFile(
        sample(keywords: 'a, b, c, d'),
        'adobe',
      );
      final five = checker.validateFile(
        sample(keywords: 'a, b, c, d, e'),
        'adobe',
      );

      expect(fieldIssues(four, 'Keywords').single.isError, isTrue);
      expect(fieldIssues(five, 'Keywords'), isEmpty);
    });

    test('more than 50 keywords is a warning on both stocks', () {
      final keywords = List.generate(51, (i) => 'k$i').join(', ');
      for (final stock in ['adobe', 'shutterstock']) {
        final report = checker.validateFile(sample(keywords: keywords), stock);
        final issues = fieldIssues(report, 'Keywords');
        expect(issues.single.isError, isFalse, reason: stock);
        expect(report.hasErrors, isFalse, reason: stock);
      }
    });

    test('Shutterstock description must be 5–200 characters', () {
      QcReport at(String description) => checker.validateFile(
        sample(description: description),
        'shutterstock',
      );

      expect(fieldIssues(at('abcd'), 'Description').single.isError, isTrue);
      expect(fieldIssues(at('abcde'), 'Description'), isEmpty);
      expect(fieldIssues(at('a' * 200), 'Description'), isEmpty);
      expect(fieldIssues(at('a' * 201), 'Description').single.isError, isTrue);
      expect(
        fieldIssues(at('   '), 'Description').single.message,
        'Description is missing or empty',
      );
    });

    test('Adobe does not apply the Shutterstock description range', () {
      final report = checker.validateFile(sample(description: 'ab'), 'adobe');
      expect(fieldIssues(report, 'Description'), isEmpty);
    });

    test('Adobe filename is at most 30 characters', () {
      final ok = checker.validateFile(sample(filename: 'a' * 30), 'adobe');
      final over = checker.validateFile(sample(filename: 'a' * 31), 'adobe');

      expect(fieldIssues(ok, 'Filename'), isEmpty);
      expect(fieldIssues(over, 'Filename').single.isError, isTrue);
    });

    test('Shutterstock does not apply the Adobe filename limit', () {
      final report = checker.validateFile(
        sample(filename: 'a' * 31),
        'shutterstock',
      );
      expect(fieldIssues(report, 'Filename'), isEmpty);
    });

    test('Adobe title is at most 70 characters', () {
      final ok = checker.validateFile(sample(title: 't' * 70), 'adobe');
      final over = checker.validateFile(sample(title: 't' * 71), 'adobe');

      expect(fieldIssues(ok, 'Title'), isEmpty);
      expect(fieldIssues(over, 'Title').single.isError, isTrue);
      expect(
        fieldIssues(
          checker.validateFile(sample(title: '  '), 'adobe'),
          'Title',
        ).single.message,
        'Title is missing or empty',
      );
    });

    test('Shutterstock does not apply the Adobe title limit', () {
      final report = checker.validateFile(
        sample(title: 't' * 71),
        'shutterstock',
      );
      expect(fieldIssues(report, 'Title'), isEmpty);
    });
  });

  VideoTechInfo tech({
    int? fileSizeBytes = 1000000,
    double? durationSeconds = 10,
    int? width = 1920,
    int? height = 1080,
    double? fps = 25,
    String? codec = 'H.264',
    bool hasAudio = false,
  }) {
    return VideoTechInfo(
      fileSizeBytes: fileSizeBytes,
      durationSeconds: durationSeconds,
      width: width,
      height: height,
      fps: fps,
      codec: codec,
      hasAudio: hasAudio,
    );
  }

  QcReport videoReport(String stock, {VideoTechInfo? info}) {
    return checker.validateFile(sample(), stock, videoTech: info ?? tech());
  }

  group('T14 video tech', () {
    test('Adobe allows 3.9 GB and blocks one byte over', () {
      final atLimit = videoReport(
        'adobe',
        info: tech(fileSizeBytes: AppConstants.adobeMaxVideoBytes),
      );
      final over = videoReport(
        'adobe',
        info: tech(fileSizeBytes: AppConstants.adobeMaxVideoBytes + 1),
      );

      expect(fieldIssues(atLimit, 'File size'), isEmpty);
      expect(fieldIssues(over, 'File size').single.isError, isTrue);
      expect(over.hasErrors, isTrue);
    });

    test('Shutterstock allows 10 GB and a file over the Adobe cap', () {
      final betweenCaps = videoReport(
        'shutterstock',
        info: tech(fileSizeBytes: AppConstants.adobeMaxVideoBytes + 1),
      );
      final atLimit = videoReport(
        'shutterstock',
        info: tech(fileSizeBytes: AppConstants.shutterstockMaxVideoBytes),
      );
      final over = videoReport(
        'shutterstock',
        info: tech(fileSizeBytes: AppConstants.shutterstockMaxVideoBytes + 1),
      );

      expect(fieldIssues(betweenCaps, 'File size'), isEmpty);
      expect(fieldIssues(atLimit, 'File size'), isEmpty);
      expect(fieldIssues(over, 'File size').single.isError, isTrue);
      expect(over.hasErrors, isTrue);
    });

    test('duration outside 5–60 s is a blocker on both stocks', () {
      for (final stock in ['adobe', 'shutterstock']) {
        for (final seconds in [5.0, 10.0, 60.0]) {
          final report = videoReport(
            stock,
            info: tech(durationSeconds: seconds),
          );
          expect(
            fieldIssues(report, 'Duration'),
            isEmpty,
            reason: '$stock $seconds',
          );
        }
        for (final seconds in [0.0, 4.999, 60.001]) {
          final report = videoReport(
            stock,
            info: tech(durationSeconds: seconds),
          );
          expect(
            fieldIssues(report, 'Duration').single.isError,
            isTrue,
            reason: '$stock $seconds',
          );
          expect(report.hasErrors, isTrue, reason: '$stock $seconds');
        }
      }
    });

    test('non-standard resolution, frame rate and codec are warnings', () {
      final report = videoReport(
        'adobe',
        info: tech(width: 1280, height: 720, fps: 120, codec: 'vp9'),
      );

      expect(fieldIssues(report, 'Resolution').single.isError, isFalse);
      expect(fieldIssues(report, 'Frame rate').single.isError, isFalse);
      expect(fieldIssues(report, 'Codec').single.isError, isFalse);
      expect(report.hasErrors, isFalse);
    });

    test('HD, vertical HD, NTSC rates and stock codecs pass', () {
      const codecs = [
        'H.264',
        'Lavc63.1.102 libx264',
        'Apple ProRes 422',
        'apcn',
        'hvc1',
      ];
      final rates = [23.976, 23.98, 24.0, 25.0, 30000 / 1001, 30.0, 59.94, 60.0];
      for (final codec in codecs) {
        for (final fps in rates) {
          final report = videoReport(
            'shutterstock',
            info: tech(codec: codec, fps: fps, width: 1080, height: 1920),
          );
          expect(fieldIssues(report, 'Resolution'), isEmpty, reason: codec);
          expect(fieldIssues(report, 'Frame rate'), isEmpty, reason: '$fps');
          expect(fieldIssues(report, 'Codec'), isEmpty, reason: codec);
        }
      }

      final uhd = videoReport('adobe', info: tech(width: 3840, height: 2160));
      expect(fieldIssues(uhd, 'Resolution'), isEmpty);
      expect(fieldIssues(uhd, 'Audio'), isEmpty);
    });

    test('an audio track is a warning', () {
      final withAudio = videoReport('adobe', info: tech(hasAudio: true));
      final silent = videoReport('adobe', info: tech());

      expect(fieldIssues(withAudio, 'Audio').single.isError, isFalse);
      expect(withAudio.hasErrors, isFalse);
      expect(fieldIssues(silent, 'Audio'), isEmpty);
    });

    test('unreadable size and duration are warnings', () {
      final report = videoReport(
        'adobe',
        info: tech(fileSizeBytes: null, durationSeconds: null),
      );

      expect(fieldIssues(report, 'File size').single.isError, isFalse);
      expect(fieldIssues(report, 'Duration').single.isError, isFalse);
      expect(report.hasErrors, isFalse);
    });

    test('a video without tech info warns that limits were not checked', () {
      final report = checker.validateFile(sample(), 'adobe');

      expect(fieldIssues(report, 'Video').single.isError, isFalse);
      expect(report.hasErrors, isFalse);
    });

    test('photos skip video tech checks', () {
      final report = checker.validateFile(
        sample(path: '/photos/still.jpg', filename: 'still.jpg'),
        'adobe',
        videoTech: tech(
          fileSizeBytes: AppConstants.shutterstockMaxVideoBytes + 1,
          durationSeconds: 1,
          hasAudio: true,
          width: 640,
          height: 480,
          fps: 15,
          codec: 'vp9',
        ),
      );

      expect(fieldIssues(report, 'File size'), isEmpty);
      expect(fieldIssues(report, 'Duration'), isEmpty);
      expect(fieldIssues(report, 'Resolution'), isEmpty);
      expect(fieldIssues(report, 'Frame rate'), isEmpty);
      expect(fieldIssues(report, 'Codec'), isEmpty);
      expect(fieldIssues(report, 'Audio'), isEmpty);
      expect(fieldIssues(report, 'Video'), isEmpty);
    });
  });
}
