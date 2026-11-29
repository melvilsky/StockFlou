import 'package:flutter_test/flutter_test.dart';
import '../lib/core/services/upload/ftps_upload_gateway.dart';

void main() {
  test('parses the port from a PASV reply', () {
    expect(
      parseFtpsPasvPort('227 Entering Passive Mode (1,2,3,4,8,75).'),
      8 * 256 + 75,
    );
  });
}
