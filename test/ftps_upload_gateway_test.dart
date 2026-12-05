import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stock_flow/core/services/upload/ftps_upload_gateway.dart';
import 'package:stock_flow/core/services/upload/stock_upload_gateway.dart';
import 'package:stock_flow/core/state/upload_queue_schedule.dart';
import 'package:stock_flow/models/stock_credentials.dart';
import 'package:stock_flow/models/upload_job.dart';

void main() {
  test('control keepalive probes before a 10 minute NAT timeout', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final client = await Socket.connect(server.address, server.port);
    addTearDown(client.close);
    // Как в шлюзе: опции ставятся уже после listen.
    final subscription = client.listen((_) {});
    addTearDown(subscription.cancel);

    final before = readFtpsControlKeepAlive(client);
    expect(before.enabled, isFalse);
    expect(before.idleSeconds, greaterThanOrEqualTo(10 * 60));

    enableFtpsControlKeepAlive(client);
    final after = readFtpsControlKeepAlive(client);
    expect(after.enabled, isTrue);
    expect(after.idleSeconds, ftpsControlKeepAliveIdle.inSeconds);
    expect(after.idleSeconds, lessThan(10 * 60));
    expect(after.intervalSeconds, ftpsControlKeepAliveInterval.inSeconds);
    expect(after.probes, ftpsControlKeepAliveProbes);
  });

  test(
    'unsupported keepalive setsockopt is logged and does not throw',
    () async {
      final logs = await _captureDebugPrint(() async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final client = await Socket.connect(server.address, server.port);
        addTearDown(client.close);
        final subscription = client.listen((_) {});
        addTearDown(subscription.cancel);

        enableFtpsControlKeepAlive(
          client,
          setOption:
              (_) =>
                  throw const SocketException(
                    'setsockopt failed',
                    osError: OSError('WSAENOPROTOOPT', 10042),
                  ),
        );

        expect(readFtpsControlKeepAlive(client).enabled, isFalse);
      });

      expect(_keepAliveLogs(logs), hasLength(4));
      expect(logs.join('\n'), contains('WSAENOPROTOOPT'));
    },
  );

  test('timer setsockopt failure keeps SO_KEEPALIVE and only logs', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final client = await Socket.connect(server.address, server.port);
    addTearDown(client.close);
    final subscription = client.listen((_) {});
    addTearDown(subscription.cancel);

    var calls = 0;
    final logs = await _captureDebugPrint(() async {
      enableFtpsControlKeepAlive(
        client,
        setOption: (option) {
          final index = calls++;
          if (index == 0) {
            client.setRawOption(option);
            return;
          }
          throw const SocketException(
            'setsockopt failed',
            osError: OSError('WSAENOPROTOOPT', 10042),
          );
        },
      );
    });

    final after = readFtpsControlKeepAlive(client);
    expect(after.enabled, isTrue);
    expect(calls, 4);
    expect(_keepAliveLogs(logs), hasLength(3));
    expect(logs.join('\n'), contains('WSAENOPROTOOPT'));
  });

  test('226 timeout grows with file size instead of staying at 45s', () {
    const floor = Duration(seconds: 45);
    const rate = 4 * 1024 * 1024;

    expect(ftpsFinalizeTimeout(0), floor);
    expect(ftpsFinalizeTimeout(1024), floor);
    expect(ftpsFinalizeTimeout(45 * rate), floor);
    expect(ftpsFinalizeTimeout(45 * rate + 1), const Duration(seconds: 46));
    // 1 ГиБ / 4 МиБ/с = 256 с, не прежние 45 с.
    expect(
      ftpsFinalizeTimeout(1024 * 1024 * 1024),
      const Duration(seconds: 256),
    );
    expect(
      ftpsFinalizeTimeout(2 * 1024 * 1024 * 1024),
      const Duration(seconds: 512),
    );
    // 10 ГБ (лимит Shutterstock) ещё на наклоне, не на потолке.
    expect(ftpsFinalizeTimeout(10000000000), const Duration(seconds: 2385));
    expect(ftpsFinalizeTimeout(1 << 40), const Duration(minutes: 45));
    expect(() => ftpsFinalizeTimeout(-1), throwsArgumentError);
  });

  group('against a local FTPS server', () {
    late SecurityContext serverContext;
    late Directory certDir;

    setUpAll(() async {
      certDir = await Directory.systemTemp.createTemp('ftps_cert_');
      final cert = File('${certDir.path}/cert.pem');
      final key = File('${certDir.path}/key.pem');
      final result = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-keyout',
        key.path,
        '-out',
        cert.path,
        '-days',
        '1',
        '-nodes',
        '-subj',
        '/CN=localhost',
      ]);
      if (result.exitCode != 0) {
        throw StateError('openssl failed: ${result.stderr}');
      }
      serverContext =
          SecurityContext()
            ..useCertificateChain(cert.path)
            ..usePrivateKey(key.path);
    });

    tearDownAll(() async {
      await certDir.delete(recursive: true);
    });

    test('upload completes when the server sends 226', () async {
      final payload = List<int>.generate(200 * 1024, (i) => i & 0xff);
      final file = await _writePayload(payload);
      final fake = await _FakeFtps.bind(
        context: serverContext,
        reply226Delay: Duration.zero,
      );
      addTearDown(fake.close);

      final events =
          await FtpsUploadGateway(
            port: fake.port,
          ).upload(job: _job(file), credentials: _credentials).toList();

      expect(events.last.progress, 1);
      expect(await fake.received.timeout(const Duration(seconds: 5)), payload);
      expect(_sent(fake, 'FEAT'), isFalse);
      expect(_sent(fake, 'REST'), isFalse);
      await fake.done;
    });

    test('upload finishes when keepalive setsockopt is rejected', () async {
      final payload = List<int>.generate(32 * 1024, (i) => i & 0xff);
      final file = await _writePayload(payload);
      final fake = await _FakeFtps.bind(
        context: serverContext,
        reply226Delay: Duration.zero,
      );
      addTearDown(fake.close);

      final events = <UploadProgressEvent>[];
      final logs = await _captureDebugPrint(() async {
        events.addAll(
          await _RejectedKeepAlive(
            port: fake.port,
          ).upload(job: _job(file), credentials: _credentials).toList(),
        );
      });

      expect(events.last.progress, 1);
      expect(await fake.received.timeout(const Duration(seconds: 5)), payload);
      expect(_keepAliveLogs(logs), isNotEmpty);
      expect(logs.join('\n'), contains('WSAENOPROTOOPT'));
      await fake.done;
    });

    test('resume sends REST and only the bytes after SIZE', () async {
      const offset = 30 * 1024;
      final payload = List<int>.generate(80 * 1024, (i) => i & 0xff);
      final file = await _writePayload(payload);
      final fake = await _FakeFtps.bind(
        context: serverContext,
        reply226Delay: Duration.zero,
        features: const ['UTF8', 'REST STREAM', 'SIZE'],
        remoteSize: offset,
      );
      addTearDown(fake.close);

      final events =
          await FtpsUploadGateway(port: fake.port)
              .upload(
                job: _job(file, progress: _retryProgress),
                credentials: _credentials,
              )
              .toList();

      expect(fake.restOffset, offset);
      expect(_before(fake, 'REST', 'STOR'), isTrue);
      expect(await fake.received.timeout(const Duration(seconds: 5)), [
        ...payload.sublist(offset),
      ]);
      final resumed = events.firstWhere(
        (event) => event.message == 'Resuming upload...',
      );
      expect(
        resumed.progress,
        closeTo(0.1 + (offset / payload.length) * 0.85, 1e-9),
      );
      expect(events.last.progress, 1);
      await fake.done;
    });

    test('resume at the remote end sends an empty tail', () async {
      final payload = List<int>.generate(4096, (i) => i & 0xff);
      final file = await _writePayload(payload);
      final fake = await _FakeFtps.bind(
        context: serverContext,
        reply226Delay: Duration.zero,
        features: const ['REST STREAM', 'SIZE'],
        remoteSize: payload.length,
      );
      addTearDown(fake.close);

      final events =
          await FtpsUploadGateway(port: fake.port)
              .upload(
                job: _job(file, progress: _retryProgress),
                credentials: _credentials,
              )
              .toList();

      expect(fake.restOffset, payload.length);
      expect(await fake.received.timeout(const Duration(seconds: 5)), isEmpty);
      expect(events.last.progress, 1);
      await fake.done;
    });

    test('missing REST STREAM uploads the whole file', () async {
      final payload = List<int>.generate(2048, (i) => i & 0xff);
      final received = await _uploadFromScratch(
        context: serverContext,
        payload: payload,
        features: const ['SIZE', 'UTF8'],
        remoteSize: 100,
      );
      expect(received.bytes, payload);
      expect(received.fake.restOffset, isNull);
      expect(_sent(received.fake, 'FEAT'), isTrue);
      expect(_sent(received.fake, 'SIZE'), isFalse);
      expect(_sent(received.fake, 'REST'), isFalse);
    });

    test('FEAT rejection uploads the whole file', () async {
      final payload = List<int>.generate(2048, (i) => i & 0xff);
      final received = await _uploadFromScratch(
        context: serverContext,
        payload: payload,
      );
      expect(received.bytes, payload);
      expect(_sent(received.fake, 'FEAT'), isTrue);
      expect(_sent(received.fake, 'SIZE'), isFalse);
      expect(_sent(received.fake, 'REST'), isFalse);
    });

    test('missing remote file uploads the whole file', () async {
      final payload = List<int>.generate(2048, (i) => i & 0xff);
      final received = await _uploadFromScratch(
        context: serverContext,
        payload: payload,
        features: const ['REST STREAM', 'SIZE'],
      );
      expect(received.bytes, payload);
      expect(_sent(received.fake, 'SIZE'), isTrue);
      expect(_sent(received.fake, 'REST'), isFalse);
    });

    test('remote file larger than local uploads the whole file', () async {
      final payload = List<int>.generate(2048, (i) => i & 0xff);
      final received = await _uploadFromScratch(
        context: serverContext,
        payload: payload,
        features: const ['REST STREAM', 'SIZE'],
        remoteSize: payload.length + 1,
      );
      expect(received.bytes, payload);
      expect(_sent(received.fake, 'SIZE'), isTrue);
      expect(_sent(received.fake, 'REST'), isFalse);
    });

    test('empty remote file uploads the whole file', () async {
      final payload = List<int>.generate(2048, (i) => i & 0xff);
      final received = await _uploadFromScratch(
        context: serverContext,
        payload: payload,
        features: const ['REST STREAM', 'SIZE'],
        remoteSize: 0,
      );
      expect(received.bytes, payload);
      expect(_sent(received.fake, 'REST'), isFalse);
    });

    test('rejected REST falls back to a full upload', () async {
      const offset = 512;
      final payload = List<int>.generate(2048, (i) => i & 0xff);
      final file = await _writePayload(payload);
      final fake = await _FakeFtps.bind(
        context: serverContext,
        reply226Delay: Duration.zero,
        features: const ['REST STREAM', 'SIZE'],
        remoteSize: offset,
        rejectRest: true,
      );
      addTearDown(fake.close);

      final job = _job(file, progress: 0.62);
      final events =
          await FtpsUploadGateway(
            port: fake.port,
          ).upload(job: job, credentials: _credentials).toList();

      expect(fake.restOffset, offset);
      expect(await fake.received.timeout(const Duration(seconds: 5)), payload);
      expect(
        events.any((event) => event.message == 'Resuming upload...'),
        isFalse,
      );
      final droppedAt = events.indexWhere((event) => event.progress <= 0.1);
      expect(droppedAt, greaterThan(0));
      expect(events[droppedAt].progress, closeTo(0.1, 1e-9));
      expect(events[droppedAt].message, 'Uploading...');
      expect(
        events.take(droppedAt).every((event) => event.progress > 0.5),
        isTrue,
      );
      expect(events.last.progress, 1);
      await fake.done;
    });

    test(
      'a new upload does not append to a remote file of the same name',
      () async {
        final payload = List<int>.generate(2048, (i) => i & 0xff);
        for (final progress in [0.0, uploadResumeProgressFloor]) {
          final file = await _writePayload(payload);
          final fake = await _FakeFtps.bind(
            context: serverContext,
            reply226Delay: Duration.zero,
            features: const ['REST STREAM', 'SIZE'],
            remoteSize: 512,
          );
          addTearDown(fake.close);
          final events =
              await FtpsUploadGateway(port: fake.port)
                  .upload(
                    job: _job(file, progress: progress),
                    credentials: _credentials,
                  )
                  .toList();
          expect(events.last.progress, 1);
          expect(
            await fake.received.timeout(const Duration(seconds: 5)),
            payload,
          );
          expect(_sent(fake, 'FEAT'), isFalse);
          expect(_sent(fake, 'REST'), isFalse);
          await fake.done;
        }
      },
    );

    test('226 wait uses the file-size timeout, not a fixed 45s', () async {
      final payload = List<int>.generate(64 * 1024, (i) => i & 0xff);
      final file = await _writePayload(payload);
      final fake = await _FakeFtps.bind(
        context: serverContext,
        reply226Delay: const Duration(seconds: 1),
      );
      addTearDown(fake.close);
      int? seenBytes;

      final upload =
          _TimeoutProbe(
            port: fake.port,
            limit: const Duration(milliseconds: 300),
            onBytes: (bytes) => seenBytes = bytes,
          ).upload(job: _job(file), credentials: _credentials).drain<void>();

      expect(await fake.received.timeout(const Duration(seconds: 5)), payload);
      await expectLater(upload, throwsA(isA<TimeoutException>()));
      expect(seenBytes, payload.length);
      await fake.done;
    });
  });
}

class _RejectedKeepAlive extends FtpsUploadGateway {
  _RejectedKeepAlive({required super.port});

  @override
  void enableControlKeepAlive(Socket socket) {
    enableFtpsControlKeepAlive(
      socket,
      setOption:
          (_) =>
              throw const SocketException(
                'setsockopt failed',
                osError: OSError('WSAENOPROTOOPT', 10042),
              ),
    );
  }
}

class _TimeoutProbe extends FtpsUploadGateway {
  _TimeoutProbe({
    required super.port,
    required this.limit,
    required this.onBytes,
  });

  final Duration limit;
  final void Function(int fileBytes) onBytes;

  @override
  Duration finalizeTimeoutFor(int fileBytes) {
    onBytes(fileBytes);
    return limit;
  }
}

const _retryProgress = 0.4;

UploadJob _job(File file, {double progress = 0}) {
  return UploadJob(
    id: '1',
    fileId: 'f',
    filePath: file.path,
    filename: 'clip.mp4',
    stockKey: 'shutterstock',
    protocol: UploadProtocol.ftps,
    progress: progress,
    createdAt: 0,
    updatedAt: 0,
  );
}

const _credentials = StockCredentials(
  hostname: '127.0.0.1',
  username: 'contributor',
  password: 'secret',
);

Future<List<String?>> _captureDebugPrint(Future<void> Function() body) async {
  final logs = <String?>[];
  final previous = debugPrint;
  debugPrint = (message, {wrapWidth}) => logs.add(message);
  try {
    await body();
  } finally {
    debugPrint = previous;
  }
  return logs;
}

Iterable<String?> _keepAliveLogs(List<String?> logs) {
  return logs.where(
    (line) => line != null && line.contains('FTPS TCP keepalive unavailable'),
  );
}

bool _sent(_FakeFtps fake, String verb) {
  final needle = verb.toUpperCase();
  return fake.commands.any((line) {
    final upper = line.toUpperCase();
    return upper == needle || upper.startsWith('$needle ');
  });
}

bool _before(_FakeFtps fake, String earlier, String later) {
  final first = fake.commands.indexWhere(
    (line) => line.toUpperCase().startsWith('${earlier.toUpperCase()} '),
  );
  final second = fake.commands.indexWhere(
    (line) => line.toUpperCase().startsWith('${later.toUpperCase()} '),
  );
  return first >= 0 && second > first;
}

class _ScratchUpload {
  const _ScratchUpload(this.fake, this.bytes);

  final _FakeFtps fake;
  final List<int> bytes;
}

Future<_ScratchUpload> _uploadFromScratch({
  required SecurityContext context,
  required List<int> payload,
  List<String>? features,
  int? remoteSize,
}) async {
  final file = await _writePayload(payload);
  final fake = await _FakeFtps.bind(
    context: context,
    reply226Delay: Duration.zero,
    features: features,
    remoteSize: remoteSize,
  );
  addTearDown(fake.close);
  final events =
      await FtpsUploadGateway(port: fake.port)
          .upload(
            job: _job(file, progress: _retryProgress),
            credentials: _credentials,
          )
          .toList();
  expect(events.last.progress, 1);
  final bytes = await fake.received.timeout(const Duration(seconds: 5));
  await fake.done;
  return _ScratchUpload(fake, bytes);
}

Future<File> _writePayload(List<int> payload) async {
  final dir = await Directory.systemTemp.createTemp('ftps_upload_');
  addTearDown(() => dir.delete(recursive: true));
  final file = File('${dir.path}/clip.mp4');
  await file.writeAsBytes(payload, flush: true);
  return file;
}

class _FakeFtps {
  _FakeFtps(
    this._control,
    this._context,
    this._reply226Delay,
    this._features,
    this._remoteSize,
    this._rejectRest,
  );

  final ServerSocket _control;
  final SecurityContext _context;
  final Duration _reply226Delay;

  /// `null` — сервер отвечает `502` на FEAT. Иначе многострочный список.
  final List<String>? _features;

  /// `null` — `550` на SIZE. `0` — файл есть, но пустой.
  final int? _remoteSize;
  final bool _rejectRest;
  final commands = <String>[];
  int? restOffset;
  final _received = Completer<List<int>>();
  late final Future<void> done;

  int get port => _control.port;

  Future<List<int>> get received => _received.future;

  static Future<_FakeFtps> bind({
    required SecurityContext context,
    required Duration reply226Delay,
    List<String>? features,
    int? remoteSize,
    bool rejectRest = false,
  }) async {
    final control = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final fake = _FakeFtps(
      control,
      context,
      reply226Delay,
      features,
      remoteSize,
      rejectRest,
    );
    fake.done = fake._serve();
    return fake;
  }

  Future<void> close() async {
    try {
      await _control.close();
    } catch (_) {}
  }

  Future<void> _serve() async {
    final socket = await _control.first.timeout(const Duration(seconds: 5));
    try {
      await _handle(socket);
    } finally {
      try {
        await socket.close();
      } catch (_) {}
    }
  }

  Future<void> _handle(Socket socket) async {
    final lines = _LineBuffer();
    final subscription = socket.listen(
      lines.add,
      onError: lines.fail,
      onDone: () {},
    );
    socket.write('220 ready\r\n');
    await socket.flush();
    final auth = await lines.next();
    if (!auth.toUpperCase().startsWith('AUTH ')) {
      throw StateError('expected AUTH, got $auth');
    }
    // Пауза до 234, иначе ClientHello уйдёт в этот буфер, а не в TLS.
    subscription.pause();
    final rest = lines.takeRest();
    socket.write('234 AUTH TLS\r\n');
    await socket.flush();
    final secure = await SecureSocket.secureServer(
      socket,
      _context,
      bufferedData: rest.isEmpty ? null : rest,
    ).timeout(const Duration(seconds: 5));
    try {
      await _session(secure);
    } finally {
      try {
        await secure.close();
      } catch (_) {}
    }
  }

  Future<void> _session(SecureSocket secure) async {
    final lines = _LineBuffer();
    final subscription = secure.listen(
      lines.add,
      onError: lines.fail,
      onDone: () {},
    );
    try {
      while (true) {
        final line = await lines.next();
        commands.add(line);
        final verb = line.split(' ').first.toUpperCase();
        switch (verb) {
          case 'PBSZ':
          case 'PROT':
          case 'TYPE':
            await _reply(secure, '200 $verb ok');
          case 'USER':
            await _reply(secure, '331 password required');
          case 'PASS':
            await _reply(secure, '230 logged in');
          case 'FEAT':
            await _replyFeat(secure);
          case 'SIZE':
            final size = _remoteSize;
            if (size == null) {
              await _reply(secure, '550 No such file');
            } else {
              await _reply(secure, '213 $size');
            }
          case 'PASV':
            await _acceptUpload(secure, lines);
            return;
          case 'QUIT':
            return;
          default:
            throw StateError('unexpected FTP command: $line');
        }
      }
    } finally {
      try {
        await subscription.cancel();
      } catch (_) {}
    }
  }

  Future<void> _acceptUpload(SecureSocket control, _LineBuffer lines) async {
    final dataServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final accepted = dataServer.first;
      final port = dataServer.port;
      await _reply(
        control,
        '227 Entering Passive Mode (127,0,0,1,${port >> 8},${port & 0xff})',
      );
      var stor = await lines.next();
      if (stor.toUpperCase().startsWith('REST ')) {
        commands.add(stor);
        restOffset = int.parse(stor.substring(5).trim());
        if (_rejectRest) {
          await _reply(control, '502 REST not supported');
        } else {
          await _reply(control, '350 Restarting at $restOffset');
        }
        stor = await lines.next();
      }
      commands.add(stor);
      if (!stor.toUpperCase().startsWith('STOR ')) {
        throw StateError('expected STOR, got $stor');
      }
      await _reply(control, '150 opening data connection');
      final raw = await accepted.timeout(const Duration(seconds: 5));
      final data = await SecureSocket.secureServer(
        raw,
        _context,
      ).timeout(const Duration(seconds: 5));
      try {
        final received = <int>[];
        await for (final chunk in data) {
          received.addAll(chunk);
        }
        if (!_received.isCompleted) _received.complete(received);
      } catch (error, stack) {
        if (!_received.isCompleted) _received.completeError(error, stack);
        rethrow;
      } finally {
        try {
          await data.close();
        } catch (_) {}
      }
      await Future<void>.delayed(_reply226Delay);
      try {
        control.write('226 Transfer complete\r\n');
        await control.flush();
      } catch (_) {}
    } finally {
      await dataServer.close();
    }
  }

  Future<void> _replyFeat(Socket socket) async {
    final features = _features;
    if (features == null) {
      await _reply(socket, '502 FEAT not implemented');
      return;
    }
    final buffer = StringBuffer('211-Features:\r\n');
    for (final feature in features) {
      buffer.write(' $feature\r\n');
    }
    buffer.write('211 End\r\n');
    socket.write(buffer.toString());
    await socket.flush();
  }

  Future<void> _reply(Socket socket, String line) async {
    socket.write('$line\r\n');
    await socket.flush();
  }
}

class _LineBuffer {
  final _ready = <String>[];
  final _waiters = <Completer<String>>[];
  var _carry = '';

  void add(List<int> data) {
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
        _ready.add(line);
      }
    }
  }

  void fail(Object error, StackTrace stack) {
    if (_waiters.isEmpty) return;
    _waiters.removeAt(0).completeError(error, stack);
  }

  List<int> takeRest() {
    final rest = utf8.encode(_carry);
    _carry = '';
    return rest;
  }

  Future<String> next() {
    if (_ready.isNotEmpty) return Future.value(_ready.removeAt(0));
    final completer = Completer<String>();
    _waiters.add(completer);
    return completer.future.timeout(const Duration(seconds: 5));
  }
}
