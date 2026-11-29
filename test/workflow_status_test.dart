import 'package:flutter_test/flutter_test.dart';
import '../lib/models/workflow_status.dart';

void main() {
  test('uploaded file can be queued for another stock', () {
    expect(WorkflowStatus.uploaded.canBeQueuedForUpload, isTrue);
    expect(WorkflowStatus.metadataReady.canBeQueuedForUpload, isTrue);
    expect(WorkflowStatus.newFile.canBeQueuedForUpload, isFalse);
  });
}
