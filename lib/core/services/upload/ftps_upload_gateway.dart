import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../models/stock_credentials.dart';
import '../../../models/upload_job.dart';
import 'stock_upload_gateway.dart';

/// Порт из ответа `227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)`.
int parseFtpsPasvPort(String response) {
  final open = response.lastIndexOf('(');
  final close = response.lastIndexOf(')');
  if (open < 0 || close < open) {
    throw FormatException('PASV reply has no port: $response');
  }
  final parts = response.substring(open + 1, close).split(',');
  if (parts.length < 2) {
    throw FormatException('PASV reply has no port: $response');
  }
  final high = int.parse(parts[parts.length - 2].trim());
  final low = int.parse(parts[parts.length - 1].trim());
  return high * 256 + low;
}

class FtpsUploadGateway implements StockUploadGateway {
  const FtpsUploadGateway();

  @override
  Stream<UploadProgressEvent> upload({
    required UploadJob job,
    required StockCredentials credentials,
  }) async* {
    final host = StockCredentials.sanitizeHost(credentials.hostname);
    if (host.isEmpty) {
      throw Exception('Host is empty for ${job.stockKey}.');
    }
    if (credentials.username.trim().isEmpty) {
      throw Exception('Username is empty for ${job.stockKey}.');
    }

    final file = File(job.filePath);
    if (!await file.exists()) {
      throw Exception('File not found: ${job.filePath}');
    }

    yield const UploadProgressEvent(0.01, message: 'Connecting to FTPS...');

    // Shutterstock отвечает 503 на ASCII и ждёт TLS на канале данных после PROT P.
    final session = await _FtpsSession.connect(
      host: host,
      username: credentials.username.trim(),
      password: credentials.password,
    );
    try {
      yield const UploadProgressEvent(
        0.1,
        message: 'Authenticated. Uploading...',
      );
      await session.beginUpload(_remoteName(file.path));
      final total = await file.length();
      var sent = 0;
      var lastReported = 0.1;
      await for (final chunk in file.openRead()) {
        session.data.add(chunk);
        await session.data.flush();
        sent += chunk.length;
        final fraction = total == 0 ? 1.0 : sent / total;
        final progress = 0.1 + fraction * 0.85;
        if (progress - lastReported >= 0.02 || sent >= total) {
          lastReported = progress;
          yield UploadProgressEvent(progress, message: 'Uploading...');
        }
      }
      await session.finishUpload();
      yield const UploadProgressEvent(1.0, message: 'Upload complete.');
    } finally {
      await session.close();
    }
  }
}

String _remoteName(String path) {
  final separator = path.lastIndexOf(Platform.pathSeparator);
  final name = separator < 0 ? path : path.substring(separator + 1);
  if (name.isEmpty || name.contains('\r') || name.contains('\n')) {
    throw Exception('File name is empty or unsafe: $path');
  }
  return name;
}

class _FtpsSession {
  _FtpsSession(this._control, this._host);

  final _FtpChannel _control;
  final String _host;
  Socket? _data;

  Socket get data {
    final socket = _data;
    if (socket == null) {
      throw StateError('Data connection is not open');
    }
    return socket;
  }

  static Future<_FtpsSession> connect({
    required String host,
    required String username,
    required String password,
  }) async {
    final plain = await Socket.connect(
      host,
      21,
      timeout: const Duration(seconds: 30),
    );
    var channel = _FtpChannel(plain);
    try {
      _expect(await channel.readReply(), 'Greeting', ok: _is2xx);

      var auth = await channel.command('AUTH TLS');
      if (!_isCode(auth, {234, 334})) {
        auth = await channel.command('AUTH SSL');
        _expect(auth, 'AUTH TLS', ok: (code) => code == 234 || code == 334);
      }
      await channel.detach();

      final secure = await SecureSocket.secure(
        plain,
        host: host,
        onBadCertificate: (_) => true,
      );
      channel = _FtpChannel(secure);
      _expect(await channel.command('PBSZ 0'), 'PBSZ', ok: _is2xx);
      _expect(await channel.command('PROT P'), 'PROT P', ok: _is2xx);

      final userReply = await channel.command('USER $username');
      if (_isCode(userReply, {331})) {
        _expect(await channel.command('PASS $password'), 'Login', ok: _is2xx);
      } else {
        _expect(userReply, 'Login', ok: _is2xx);
      }
      _expect(await channel.command('TYPE I'), 'TYPE I', ok: _is2xx);
      return _FtpsSession(channel, host);
    } catch (_) {
      await channel.close();
      rethrow;
    }
  }

  Future<void> beginUpload(String remoteName) async {
    final pasv = await _control.command('PASV');
    _expect(pasv, 'PASV', ok: _is2xx);
    final dataPlain = await Socket.connect(
      _host,
      parseFtpsPasvPort(pasv),
      timeout: const Duration(seconds: 30),
    );
    try {
      _control.write('STOR $remoteName');
      await _control.flush();
      final started = await _control.readReply();
      final code = _replyCode(started);
      if (code != 125 && code != 150) {
        throw Exception('STOR failed ($code): $started');
      }
      _data = await SecureSocket.secure(
        dataPlain,
        host: _host,
        onBadCertificate: (_) => true,
      ).timeout(const Duration(seconds: 30));
    } catch (_) {
      if (_data == null) {
        await dataPlain.close();
      }
      rethrow;
    }
  }

  Future<void> finishUpload() async {
    final socket = _data;
    if (socket == null) return;
    _data = null;
    await socket.flush();
    await socket.close();
    _expect(await _control.readReply(), 'Transfer', ok: _is2xx);
  }

  Future<void> close() async {
    try {
      await _data?.close();
    } catch (_) {}
    _data = null;
    await _control.close();
  }
}

bool _is2xx(int code) => code >= 200 && code < 300;

bool _isCode(String reply, Set<int> codes) => codes.contains(_replyCode(reply));

void _expect(
  String reply,
  String step, {
  required bool Function(int code) ok,
}) {
  final code = _replyCode(reply);
  if (!ok(code)) {
    throw Exception('$step failed ($code): $reply');
  }
}

int _replyCode(String reply) {
  final line = reply.split('\n').last.trim();
  if (line.length < 3) {
    throw Exception('Unexpected FTP reply: $reply');
  }
  return int.parse(line.substring(0, 3));
}

class _FtpChannel {
  _FtpChannel(this._socket) {
    _subscription = _socket.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
    );
  }

  final Socket _socket;
  StreamSubscription<List<int>>? _subscription;
  final _lines = <String>[];
  final _waiters = <Completer<String>>[];
  var _carry = '';
  var _detached = false;
  var _closed = false;

  void write(String command) {
    _socket.write('$command\r\n');
  }

  Future<void> flush() => _socket.flush();

  Future<String> command(String command) async {
    write(command);
    await flush();
    return readReply();
  }

  Future<String> readReply() async {
    final first = await _nextLine();
    if (first.length < 4 || first[3] != '-') return first;
    final code = first.substring(0, 3);
    final lines = <String>[first];
    while (true) {
      final line = await _nextLine();
      lines.add(line);
      if (line.startsWith(code) && (line.length == 3 || line[3] == ' ')) {
        return lines.join('\n');
      }
    }
  }

  Future<void> detach() async {
    // Отмена подписки закрывает чтение сокета, и TLS-рукопожатие обрывается:
    // подписку оставляем, SecureSocket.secure сам забирает сокет.
    _subscription
      ?..onData(null)
      ..onError(null)
      ..onDone(null);
    _detached = true;
    if (_carry.isNotEmpty) {
      throw StateError('FTP reply was incomplete before TLS upgrade');
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_detached) {
      try {
        write('QUIT');
        await flush();
      } catch (_) {}
    }
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _socket.close();
    } catch (_) {}
  }

  void _onData(List<int> data) {
    _carry += utf8.decode(data, allowMalformed: true);
    while (true) {
      final index = _carry.indexOf('\n');
      if (index < 0) break;
      var line = _carry.substring(0, index);
      _carry = _carry.substring(index + 1);
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      if (_waiters.isNotEmpty) {
        _waiters.removeAt(0).complete(line);
      } else {
        _lines.add(line);
      }
    }
  }

  void _onError(Object error, StackTrace stack) {
    if (_waiters.isEmpty) return;
    _waiters.removeAt(0).completeError(error, stack);
  }

  void _onDone() {
    if (_waiters.isEmpty) return;
    _waiters.removeAt(0).completeError(StateError('FTP connection closed'));
  }

  Future<String> _nextLine() {
    if (_lines.isNotEmpty) return Future.value(_lines.removeAt(0));
    final completer = Completer<String>();
    _waiters.add(completer);
    return completer.future.timeout(
      const Duration(seconds: 45),
      onTimeout: () {
        _waiters.remove(completer);
        throw TimeoutException('FTP server did not respond');
      },
    );
  }
}
