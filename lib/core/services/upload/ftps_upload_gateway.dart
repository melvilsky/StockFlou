import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../models/stock_credentials.dart';
import '../../../models/upload_job.dart';
import '../../state/upload_queue_schedule.dart';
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

/// Простой control-сокета до первого TCP keepalive.
///
/// NAT и фаервол рвут тихий FTP control за 10–30 минут. Системные 2 часа
/// не успевают: пока идёт STOR, по control нет трафика.
const Duration ftpsControlKeepAliveIdle = Duration(seconds: 60);

/// Пауза между повторными keepalive-пробами.
const Duration ftpsControlKeepAliveInterval = Duration(seconds: 30);

/// Сколько проб без ответа, после которых TCP рвёт control.
const int ftpsControlKeepAliveProbes = 4;

/// Включает TCP keepalive на control-сокете FTPS.
///
/// Вызывать на ещё не зашифрованном сокете: после [SecureSocket.secure]
/// plain-сокет уже отдан TLS и [Socket.setRawOption] на нём бросает.
///
/// Опция best-effort. Старый Windows и прочие ОС без этих `setsockopt`
/// не должны ронять загрузку: ошибка только пишется в лог.
/// [setOption] подменяется в тесте, чтобы сымитировать отказ ОС.
void enableFtpsControlKeepAlive(
  Socket socket, {
  void Function(RawSocketOption option)? setOption,
}) {
  final idleSeconds = ftpsControlKeepAliveIdle.inSeconds;
  assert(idleSeconds > 0 && idleSeconds < 10 * 60);
  final set = setOption ?? socket.setRawOption;
  try {
    final options = _tcpKeepAliveOptions();
    _tryKeepAliveOption(
      set,
      RawSocketOption.fromBool(
        RawSocketOption.levelSocket,
        options.soKeepAlive,
        true,
      ),
    );
    _tryKeepAliveOption(
      set,
      RawSocketOption.fromInt(
        RawSocketOption.levelTcp,
        options.idle,
        idleSeconds,
      ),
    );
    _tryKeepAliveOption(
      set,
      RawSocketOption.fromInt(
        RawSocketOption.levelTcp,
        options.interval,
        ftpsControlKeepAliveInterval.inSeconds,
      ),
    );
    _tryKeepAliveOption(
      set,
      RawSocketOption.fromInt(
        RawSocketOption.levelTcp,
        options.probes,
        ftpsControlKeepAliveProbes,
      ),
    );
  } catch (error, stackTrace) {
    _logKeepAliveUnavailable(error, stackTrace);
  }
}

void _tryKeepAliveOption(
  void Function(RawSocketOption option) set,
  RawSocketOption option,
) {
  try {
    set(option);
  } catch (error, stackTrace) {
    _logKeepAliveUnavailable(error, stackTrace);
  }
}

void _logKeepAliveUnavailable(Object error, StackTrace stackTrace) {
  debugPrint('FTPS TCP keepalive unavailable: $error\n$stackTrace');
}

/// Снимок SO_KEEPALIVE и таймеров. macOS возвращает не 1, а бит опции (8),
/// поэтому [FtpsControlKeepAlive.enabled] — это «ненулевое значение».
FtpsControlKeepAlive readFtpsControlKeepAlive(Socket socket) {
  final options = _tcpKeepAliveOptions();
  return FtpsControlKeepAlive(
    enabled:
        _readSocketInt(
          socket,
          RawSocketOption.levelSocket,
          options.soKeepAlive,
        ) !=
        0,
    idleSeconds: _readSocketInt(socket, RawSocketOption.levelTcp, options.idle),
    intervalSeconds: _readSocketInt(
      socket,
      RawSocketOption.levelTcp,
      options.interval,
    ),
    probes: _readSocketInt(socket, RawSocketOption.levelTcp, options.probes),
  );
}

class FtpsControlKeepAlive {
  const FtpsControlKeepAlive({
    required this.enabled,
    required this.idleSeconds,
    required this.intervalSeconds,
    required this.probes,
  });

  final bool enabled;
  final int idleSeconds;
  final int intervalSeconds;
  final int probes;
}

/// Сколько ждать финальный `226` после закрытия data-сокета.
///
/// Пол для маленьких файлов — прежние 45 с. Дальше 1 с на каждые 4 МиБ
/// (медленный разбор на стороне стока), чтобы гигабайтный ролик не отваливался
/// по фиксированному таймауту.
/// shortcut: всё, что дольше 45 минут, ждёт одинаково; поднять потолок, если
/// сток молчит на 226 дольше этого для файла больше ~10.8 ГиБ.
Duration ftpsFinalizeTimeout(int fileBytes) {
  if (fileBytes < 0) {
    throw ArgumentError.value(fileBytes, 'fileBytes', 'must be >= 0');
  }
  const floorSeconds = 45;
  const ceilingSeconds = 45 * 60;
  const bytesPerSecond = 4 * 1024 * 1024;
  final seconds = (fileBytes + bytesPerSecond - 1) ~/ bytesPerSecond;
  var bounded = seconds;
  if (bounded < floorSeconds) bounded = floorSeconds;
  if (bounded > ceilingSeconds) bounded = ceilingSeconds;
  return Duration(seconds: bounded);
}

class _TcpKeepAliveOptions {
  const _TcpKeepAliveOptions({
    required this.soKeepAlive,
    required this.idle,
    required this.interval,
    required this.probes,
  });

  final int soKeepAlive;
  final int idle;
  final int interval;
  final int probes;
}

_TcpKeepAliveOptions _tcpKeepAliveOptions() {
  if (Platform.isLinux || Platform.isAndroid) {
    // linux/tcp.h: TCP_KEEPIDLE=4, TCP_KEEPINTVL=5, TCP_KEEPCNT=6; SO_KEEPALIVE=9.
    return const _TcpKeepAliveOptions(
      soKeepAlive: 9,
      idle: 4,
      interval: 5,
      probes: 6,
    );
  }
  if (Platform.isMacOS || Platform.isIOS) {
    // netinet/tcp.h: TCP_KEEPALIVE=0x10 (секунды), TCP_KEEPINTVL=0x101, TCP_KEEPCNT=0x102.
    return const _TcpKeepAliveOptions(
      soKeepAlive: 0x0008,
      idle: 0x10,
      interval: 0x101,
      probes: 0x102,
    );
  }
  if (Platform.isWindows) {
    // ws2ipdef.h: TCP_KEEPIDLE=TCP_KEEPALIVE=3, TCP_KEEPCNT=16, TCP_KEEPINTVL=17.
    // Секунды, с Windows 10 1709. Более старый Windows отклонит setsockopt:
    // [enableFtpsControlKeepAlive] логирует отказ и оставляет загрузку живой.
    return const _TcpKeepAliveOptions(
      soKeepAlive: 0x0008,
      idle: 3,
      interval: 17,
      probes: 16,
    );
  }
  throw UnsupportedError(
    'FTPS TCP keepalive is not implemented for ${Platform.operatingSystem}',
  );
}

int _readSocketInt(Socket socket, int level, int option) {
  final value = socket.getRawOption(RawSocketOption.fromInt(level, option, 0));
  return ByteData.sublistView(value).getInt32(0, Endian.host);
}

class FtpsUploadGateway implements StockUploadGateway {
  const FtpsUploadGateway({this.port = 21});

  /// Порт control-соединения. У стока это 21, тесты подставляют свободный.
  final int port;

  /// Сколько ждать `226` после закрытия data-сокета.
  Duration finalizeTimeoutFor(int fileBytes) => ftpsFinalizeTimeout(fileBytes);

  /// TCP keepalive на ещё не зашифрованном control-сокете.
  void enableControlKeepAlive(Socket socket) {
    enableFtpsControlKeepAlive(socket);
  }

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

    // Повтор — только если эта задача уже уходила дальше стартовых 5 %.
    // Флаг на шлюз докачал бы хвост к чужому файлу с тем же именем.
    final resume = uploadShouldResume(job.progress);
    // До ответа REST не опускаем прогресс: обрыв на рукопожатии не должен
    // стереть признак повтора. Если сервер не принял REST и файл пошёл
    // с нуля, ниже отдаём реальную долю, а не держим старую цифру.
    double untilOffsetKnown(double fresh) =>
        resume && job.progress > fresh ? job.progress : fresh;

    yield UploadProgressEvent(
      untilOffsetKnown(0.01),
      message: 'Connecting to FTPS...',
    );

    // Shutterstock отвечает 503 на ASCII и ждёт TLS на канале данных после PROT P.
    final session = await _FtpsSession.connect(
      host: host,
      port: port,
      username: credentials.username.trim(),
      password: credentials.password,
      enableKeepAlive: enableControlKeepAlive,
    );
    try {
      yield UploadProgressEvent(
        untilOffsetKnown(0.1),
        message: 'Authenticated. Uploading...',
      );
      final total = await file.length();
      final offset = await session.beginUpload(
        _remoteName(file.path),
        resume: resume,
        localSize: total,
      );
      var sent = offset;
      var lastReported = untilOffsetKnown(0.1);
      if (offset > 0 && total > 0) {
        final progress = 0.1 + (offset / total) * 0.85;
        lastReported = progress;
        yield UploadProgressEvent(progress, message: 'Resuming upload...');
      } else if (resume && lastReported > 0.1) {
        lastReported = 0.1;
        yield const UploadProgressEvent(0.1, message: 'Uploading...');
      }
      await for (final chunk in file.openRead(offset)) {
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
      await session.finishUpload(finalizeTimeoutFor(total));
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
    required int port,
    required String username,
    required String password,
    required void Function(Socket socket) enableKeepAlive,
  }) async {
    final plain = await Socket.connect(
      host,
      port,
      timeout: const Duration(seconds: 30),
    );
    var channel = _FtpChannel(plain);
    try {
      // До TLS: plain-сокет ещё принимает setsockopt. Опция живёт на TCP
      // и остаётся после SecureSocket.secure.
      enableKeepAlive(plain);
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

  /// Возвращает смещение, с которого ушло тело `STOR`.
  ///
  /// `0` — файл записан с начала. Иначе перед `STOR` принят `REST <offset>`,
  /// и в data-сокет пишется только хвост.
  Future<int> beginUpload(
    String remoteName, {
    required bool resume,
    required int localSize,
  }) async {
    var offset = resume ? await _resumeOffset(remoteName, localSize) : 0;
    final pasv = await _control.command('PASV');
    _expect(pasv, 'PASV', ok: _is2xx);
    final dataPlain = await Socket.connect(
      _host,
      parseFtpsPasvPort(pasv),
      timeout: const Duration(seconds: 30),
    );
    try {
      if (offset > 0) {
        final rest = await _control.command('REST $offset');
        // Без 350 сервер примет STOR с нуля. Хвост тогда затрёт начало файла.
        if (!_isCode(rest, {350})) offset = 0;
      }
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
      return offset;
    } catch (_) {
      if (_data == null) {
        await dataPlain.close();
      }
      rethrow;
    }
  }

  /// Смещение докачки, либо 0, если докачка невозможна.
  ///
  /// Нужны сразу `REST STREAM` в `FEAT` и `SIZE` не больше локального файла.
  /// `550` на SIZE, отказ FEAT и слишком длинный удалённый файл — загрузка с нуля.
  Future<int> _resumeOffset(String remoteName, int localSize) async {
    if (localSize <= 0) return 0;
    final feat = await _control.command('FEAT');
    if (!_is2xx(_replyCode(feat)) || !_featHasRestStream(feat)) return 0;
    final sizeReply = await _control.command('SIZE $remoteName');
    final remote = _parseSizeReply(sizeReply);
    if (remote == null || remote <= 0 || remote > localSize) return 0;
    return remote;
  }

  Future<void> finishUpload(Duration replyTimeout) async {
    final socket = _data;
    if (socket == null) return;
    _data = null;
    await socket.flush();
    await socket.close();
    _expect(
      await _control.readReply(timeout: replyTimeout),
      'Transfer',
      ok: _is2xx,
    );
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

void _expect(String reply, String step, {required bool Function(int code) ok}) {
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

/// `REST STREAM` в многострочном ответе `FEAT` (RFC 3659).
bool _featHasRestStream(String reply) {
  for (final raw in reply.split('\n')) {
    if (_featName(raw) == 'REST STREAM') return true;
  }
  return false;
}

String _featName(String raw) {
  var line = raw.trim();
  if (line.length >= 4 && int.tryParse(line.substring(0, 3)) != null) {
    line = line.substring(4).trim();
  }
  return line.toUpperCase();
}

/// `213 <bytes>` из `SIZE`. Любой другой ответ — файла для докачки нет.
int? _parseSizeReply(String reply) {
  final line = reply.split('\n').last.trim();
  if (line.length < 4 || !line.startsWith('213')) return null;
  final token = line.substring(3).trim().split(RegExp(r'\s+')).first;
  if (token.isEmpty) return null;
  return int.tryParse(token);
}

const _ftpCommandTimeout = Duration(seconds: 45);

class _FtpChannel {
  _FtpChannel(this._socket) {
    _subscription = _socket.listen(_onData, onError: _onError, onDone: _onDone);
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

  Future<String> readReply({Duration timeout = _ftpCommandTimeout}) async {
    final first = await _nextLine(timeout);
    if (first.length < 4 || first[3] != '-') return first;
    final code = first.substring(0, 3);
    final lines = <String>[first];
    while (true) {
      final line = await _nextLine(timeout);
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

  Future<String> _nextLine(Duration timeout) {
    if (_lines.isNotEmpty) return Future.value(_lines.removeAt(0));
    final completer = Completer<String>();
    _waiters.add(completer);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _waiters.remove(completer);
        throw TimeoutException('FTP server did not respond');
      },
    );
  }
}
