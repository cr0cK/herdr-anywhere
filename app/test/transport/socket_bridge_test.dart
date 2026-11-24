import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

void main() {
  group('Socket bridge command builder', () {
    test('passes user inputs strictly as single-quoted positional args', () {
      final cmd = buildSocketBridgeCommand(sessionName: 'work_1.dev');
      expect(cmd, startsWith("sh -c '"));
      expect(cmd, endsWith("' _ 'session' 'work_1.dev'"));

      final custom = buildSocketBridgeCommand(
        customSocketPath: "~/my'dir/herdr.sock",
      );
      expect(custom, endsWith(r"' _ 'custom' '~/my'\''dir/herdr.sock'"));
    });

    test('treats null, empty, or "default" sessionName as default mode', () {
      expect(buildSocketBridgeCommand(), endsWith("' _ 'default' ''"));
      expect(
        buildSocketBridgeCommand(sessionName: ''),
        endsWith("' _ 'default' ''"),
      );
      expect(
        buildSocketBridgeCommand(sessionName: 'default'),
        endsWith("' _ 'default' ''"),
      );
    });

    test(
      'rejects invalid sessionName (. / ..) and invalid customSocketPath',
      () {
        for (final badSession in ['.', '..', 'a/b', 'bad space', '...']) {
          expect(
            () => buildSocketBridgeCommand(sessionName: badSession),
            throwsA(
              isA<HerdrTransportError>().having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.invalidConfig,
              ),
            ),
          );
        }
        for (final badPath in ['relative/sock', '/tmp/a\nb', '/tmp/a\x00b']) {
          expect(
            () => buildSocketBridgeCommand(customSocketPath: badPath),
            throwsA(
              isA<HerdrTransportError>().having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.invalidConfig,
              ),
            ),
          );
        }
      },
    );

    test('isSocatSafePath rejects [, : ! \\ " \']', () {
      expect(isSocatSafePath('/tmp/herdr.sock'), isTrue);
      expect(
        isSocatSafePath('/Users/a/Library/Application Support/herdr.sock'),
        isTrue,
      );
      for (final ch in [',', ':', '!', r'\', '"', "'"]) {
        expect(isSocatSafePath('/tmp/a${ch}b.sock'), isFalse);
      }
    });
  });

  group('Real POSIX sh + python3 bridge execution', () {
    test('bridges bidirectional NDJSON via python3 priority #1 and handles half-close', () async {
      final tempDir = await Directory.systemTemp.createTemp('bridge_py_');
      try {
        final sockPath = '${tempDir.path}/herdr.sock';
        final server = await ServerSocket.bind(
          InternetAddress(sockPath, type: InternetAddressType.unix),
          0,
        );
        server.listen((client) {
          client.listen((chunk) {
            final text = utf8.decode(chunk);
            if (text.contains('"ping"')) {
              client.add(
                utf8.encode(
                  '{"id":"req-1","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
                ),
              );
              unawaited(client.flush().then((_) => client.close()));
            }
          }, onDone: () => client.destroy());
        });

        final cmd = buildSocketBridgeCommand(customSocketPath: sockPath);
        final proc = await Process.start('/bin/sh', ['-c', cmd]);
        final stderrLines = <String>[];
        final stderrDone = Completer<void>();
        proc.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(stderrLines.add, onDone: stderrDone.complete);
        final stdoutLines = <String>[];
        final stdoutDone = Completer<void>();
        proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
              stdoutLines.add(line);
              if (line.startsWith('{')) {
                // Close stdin after response arrives (§4).
                unawaited(proc.stdin.close());
              }
            }, onDone: stdoutDone.complete);
        proc.stdin.add(
          utf8.encode('{"id":"req-1","method":"ping","params":{}}\n'),
        );
        await stdoutDone.future;
        await stderrDone.future;
        final exitCode = await proc.exitCode;
        expect(exitCode, 0);
        expect(stderrLines.length, 1);
        expect(
          parseBridgeOkLine(stderrLines.single),
          BridgeHandshakeOk(tool: BridgeTool.python3, socketPath: sockPath),
        );
        expect(stdoutLines.length, 1);
        // Also verify peer half-close (SHUT_WR while still reading) does not drop pending stdin
        final halfServer = await ServerSocket.bind(
          InternetAddress(
            '${tempDir.path}/half.sock',
            type: InternetAddressType.unix,
          ),
          0,
        );
        final halfReceived = Completer<String>();
        halfServer.listen((client) {
          // Immediately close write side (SHUT_WR) before reading client's request!
          unawaited(client.close());
          client.cast<List<int>>().transform(utf8.decoder).join().then((body) {
            if (!halfReceived.isCompleted) halfReceived.complete(body);
          });
        });
        final halfCmd = buildSocketBridgeCommand(
          customSocketPath: '${tempDir.path}/half.sock',
        );
        final halfProc = await Process.start('/bin/sh', ['-c', halfCmd]);
        halfProc.stdin.add(
          utf8.encode('{"id":"req-half","method":"ping","params":{}}\n'),
        );
        await halfProc.stdin.close();
        expect(await halfReceived.future, contains('"req-half"'));
        expect(await halfProc.exitCode, 0);
        await halfServer.close();
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'resolves ~/ customSocketPath and XDG_CONFIG_HOME session socket',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('bridge_xdg_');
        try {
          final xdgDir = Directory('${tempDir.path}/xdg/herdr/sessions/my_sess')
            ..createSync(recursive: true);
          final sockPath = '${xdgDir.path}/herdr.sock';
          final server = await ServerSocket.bind(
            InternetAddress(sockPath, type: InternetAddressType.unix),
            0,
          );
          server.listen((c) => c.close());

          final cmd = buildSocketBridgeCommand(sessionName: 'my_sess');
          final res = await Process.run(
            '/bin/sh',
            ['-c', cmd],
            environment: {
              'HOME': tempDir.path,
              'XDG_CONFIG_HOME': '${tempDir.path}/xdg',
            },
          );
          expect(
            res.exitCode,
            0,
            reason: 'stderr=${res.stderr} stdout=${res.stdout}',
          );
          expect(
            parseBridgeOkLine((res.stderr as String).trim()),
            BridgeHandshakeOk(tool: BridgeTool.python3, socketPath: sockPath),
          );

          // Also test ~/ resolution
          final homeSockDir = Directory('${tempDir.path}/custom')..createSync();
          final homeSock = '${homeSockDir.path}/h.sock';
          final s2 = await ServerSocket.bind(
            InternetAddress(homeSock, type: InternetAddressType.unix),
            0,
          );
          s2.listen((c) => c.close());
          final cmdHome = buildSocketBridgeCommand(
            customSocketPath: '~/custom/h.sock',
          );
          final resHome = await Process.run(
            '/bin/sh',
            ['-c', cmdHome],
            environment: {'HOME': tempDir.path},
          );
          expect(resHome.exitCode, 0, reason: 'stderr=${resHome.stderr}');
          expect(
            parseBridgeOkLine((resHome.stderr as String).trim()),
            BridgeHandshakeOk(tool: BridgeTool.python3, socketPath: homeSock),
          );

          await server.close();
          await s2.close();
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'python3 bridge continues forwarding stdin after peer write half-close',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'bridge_halfclose_',
        );
        try {
          final sockPath = '${tempDir.path}/halfclose.sock';
          final receivedFromBridge = Completer<String>();
          final peerHalfClosed = Completer<void>();
          final server = await RawServerSocket.bind(
            InternetAddress(sockPath, type: InternetAddressType.unix),
            0,
          );
          server.listen((client) {
            final incoming = <int>[];
            client.listen((event) {
              if (event == RawSocketEvent.write) {
                if (!peerHalfClosed.isCompleted) {
                  client.write(utf8.encode('hello-from-server\n'));
                  client.shutdown(SocketDirection.send);
                  peerHalfClosed.complete();
                }
              } else if (event == RawSocketEvent.read) {
                final chunk = client.read();
                if (chunk != null) {
                  incoming.addAll(chunk);
                }
              } else if (event == RawSocketEvent.readClosed ||
                  event == RawSocketEvent.closed) {
                if (!receivedFromBridge.isCompleted) {
                  receivedFromBridge.complete(utf8.decode(incoming));
                }
                client.close();
              }
            });
          });

          final cmd = buildSocketBridgeCommand(customSocketPath: sockPath);
          final proc = await Process.start('/bin/sh', ['-c', cmd]);
          final stdoutTextFuture = utf8.decodeStream(proc.stdout);
          final stderrLines = proc.stderr
              .transform(utf8.decoder)
              .transform(const LineSplitter());
          final okFuture = stderrLines.firstWhere(
            (line) => line.startsWith('HERDR_BRIDGE_OK:'),
          );

          expect(parseBridgeOkLine(await okFuture), isNotNull);
          await peerHalfClosed.future;
          // Give bridge loop a tick to process peer EOF and drain out_buf (empty).
          await Future<void>.delayed(const Duration(milliseconds: 25));

          // Now write to stdin AFTER peer half-closed and close stdin.
          proc.stdin.write('ping-after-halfclose\n');
          await proc.stdin.flush();
          await proc.stdin.close();

          expect(await receivedFromBridge.future, 'ping-after-halfclose\n');
          expect(await stdoutTextFuture, 'hello-from-server\n');
          expect(await proc.exitCode, 0);
          await server.close();
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test('python3 bridge propagates peer EOF on subscription and RPC even while stdin stays open', () async {
      final tempDir = await Directory.systemTemp.createTemp('bridge_peer_eof_');
      try {
        // 1. Peer closes after Channel 2 subscription_started while stdin stays open
        final subSock = '${tempDir.path}/sub_eof.sock';
        final subServer = await ServerSocket.bind(
          InternetAddress(subSock, type: InternetAddressType.unix),
          0,
        );
        subServer.listen((client) async {
          final firstLine = await utf8.decoder
              .bind(client)
              .transform(const LineSplitter())
              .first;
          final req = jsonDecode(firstLine) as Map<String, dynamic>;
          client.write(
            '${jsonEncode({
              'id': req['id'],
              'result': {'type': 'subscription_started'},
            })}\n',
          );
          await client.flush();
          await client.close();
        });

        final subProc = await Process.start('/bin/sh', [
          '-c',
          buildSocketBridgeCommand(customSocketPath: subSock),
        ]);
        final subOk = subProc.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .firstWhere((l) => l.startsWith('HERDR_BRIDGE_OK:'));
        await subOk;
        subProc.stdin.write('{"id":"sub-1","method":"events.subscribe"}\n');
        await subProc.stdin.flush();
        // Deliberately leave subProc.stdin open (Channel 2 contract).
        final subStdout = await utf8.decodeStream(subProc.stdout);
        expect(subStdout, contains('subscription_started'));
        expect(await subProc.exitCode.timeout(const Duration(seconds: 2)), 0);
        await subProc.stdin.close();
        await subServer.close();

        // 2. Peer closes before RPC response while stdin stays open
        final rpcSock = '${tempDir.path}/rpc_eof.sock';
        final rpcServer = await ServerSocket.bind(
          InternetAddress(rpcSock, type: InternetAddressType.unix),
          0,
        );
        rpcServer.listen((client) async {
          await utf8.decoder.bind(client).transform(const LineSplitter()).first;
          await client.close();
        });

        final rpcProc = await Process.start('/bin/sh', [
          '-c',
          buildSocketBridgeCommand(customSocketPath: rpcSock),
        ]);
        final rpcOk = rpcProc.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .firstWhere((l) => l.startsWith('HERDR_BRIDGE_OK:'));
        await rpcOk;
        rpcProc.stdin.write('{"id":"req-1","method":"ping"}\n');
        await rpcProc.stdin.flush();
        // Deliberately leave rpcProc.stdin open until response is read.
        final rpcStdout = await utf8.decodeStream(rpcProc.stdout);
        expect(rpcStdout, isEmpty);
        expect(await rpcProc.exitCode.timeout(const Duration(seconds: 2)), 0);
        await rpcProc.stdin.close();
        await rpcServer.close();

        // 3. Peer write-half close with continuous stdin readiness (never returning empty
        // from select()) hits the exact 250ms half-close deadline with ~0 memory growth.
        final floodSock = '${tempDir.path}/flood_eof.sock';
        final halfClosed = Completer<void>();
        final receivedX = Completer<void>();
        final receivedAfterHalfClose = <int>[];
        final floodServer = await RawServerSocket.bind(
          InternetAddress(floodSock, type: InternetAddressType.unix),
          0,
        );
        RawSocket? acceptedClient;
        Process? floodProc;
        try {
          floodServer.listen((client) {
            acceptedClient = client;
            client.listen((event) {
              if (event == RawSocketEvent.write && !halfClosed.isCompleted) {
                client.shutdown(SocketDirection.send);
                halfClosed.complete();
              } else if (event == RawSocketEvent.read) {
                final chunk = client.read();
                if (chunk != null) {
                  receivedAfterHalfClose.addAll(chunk);
                  if (!receivedX.isCompleted &&
                      utf8.decode(receivedAfterHalfClose).contains('x')) {
                    receivedX.complete();
                  }
                }
              }
            });
          });
          final bridgeCmd = buildSocketBridgeCommand(
            customSocketPath: floodSock,
          );
          const startMarker = "exec python3 -u -c '\\''\n";
          const endMarker = "\n'\\'' \"\$SOCK\"";
          final startIdx = bridgeCmd.indexOf(startMarker);
          expect(startIdx, greaterThanOrEqualTo(0));
          final bodyStart = startIdx + startMarker.length;
          final endIdx = bridgeCmd.indexOf(endMarker, bodyStart);
          expect(endIdx, greaterThan(bodyStart));
          final pythonBody = bridgeCmd
              .substring(bodyStart, endIdx)
              .replaceAll("'\\''", "'");

          floodProc = await Process.start('python3', [
            '-u',
            '-c',
            r'''
import os, selectors, sys, time
body, sock_path = sys.argv[1], sys.argv[2]
real_cls = selectors.DefaultSelector
real_read = os.read
real_close = os.close
stdout_fd_ref = [None]
eof_at = [None]

class ContinuousStdinSelector(real_cls):
    def select(self, timeout=None):
        if timeout is not None:
            time.sleep(0.005)
            events = super().select(0)
            if not any(k.data == "in" for k, _ in events):
                in_key = next((k for k in self.get_map().values() if k.data == "in"), None)
                if in_key is not None:
                    events = list(events) + [(in_key, selectors.EVENT_READ)]
            return events
        return super().select(timeout)

def fake_read(fd, n):
    if fd == sys.stdin.buffer.fileno():
        return b"x"
    return real_read(fd, n)

def fake_close(fd):
    if stdout_fd_ref[0] is None:
        stdout_fd_ref[0] = sys.stdout.buffer.fileno()
    if fd == stdout_fd_ref[0] and eof_at[0] is None:
        eof_at[0] = time.monotonic()
    return real_close(fd)

selectors.DefaultSelector = ContinuousStdinSelector
os.read = fake_read
os.close = fake_close
sys.argv = ["bridge", sock_path]
try:
    exec(compile(body, "socket_bridge.py", "exec"), {"__name__": "__main__"})
finally:
    if eof_at[0] is not None:
        ms = round((time.monotonic() - eof_at[0]) * 1000)
        sys.stderr.write(f"BRIDGE_HALFCLOSE_MS:{ms}\n")
        sys.stderr.flush()
''',
            pythonBody,
            floodSock,
          ]);
          final stderrLines = floodProc.stderr
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .asBroadcastStream();
          final stdoutDone = floodProc.stdout.drain<void>().timeout(
            const Duration(seconds: 2),
          );
          final floodOk = stderrLines
              .firstWhere((l) => l.startsWith('HERDR_BRIDGE_OK:'))
              .timeout(const Duration(seconds: 2));
          final halfCloseMsLine = stderrLines
              .firstWhere((l) => l.startsWith('BRIDGE_HALFCLOSE_MS:'))
              .timeout(const Duration(seconds: 2));
          await Future.wait([
            floodOk,
            halfClosed.future.timeout(const Duration(seconds: 2)),
            stdoutDone,
            halfCloseMsLine,
            receivedX.future.timeout(const Duration(seconds: 2)),
          ], eagerError: true);
          expect(
            await floodProc.exitCode.timeout(const Duration(seconds: 2)),
            0,
          );
          final elapsedMs = int.parse((await halfCloseMsLine).split(':').last);
          expect(elapsedMs, greaterThanOrEqualTo(220));
          expect(elapsedMs, lessThanOrEqualTo(400));
          expect(utf8.decode(receivedAfterHalfClose), contains('x'));
        } finally {
          int? killExit;
          if (floodProc != null) {
            floodProc.kill(ProcessSignal.sigkill);
            killExit = await floodProc.exitCode.timeout(
              const Duration(seconds: 2),
              onTimeout: () => -1,
            );
          }
          await acceptedClient?.close();
          await floodServer.close();
          if (killExit != null) {
            expect(
              killExit,
              isNot(-1),
              reason: 'Timed out waiting for bridge child exit after SIGKILL.',
            );
          }
        }
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'reports SOCKET_NOT_FOUND with exit 2 and NO_BRIDGE_TOOL with exit 3',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('bridge_err_');
        try {
          final cmdMissing = buildSocketBridgeCommand(
            customSocketPath: '${tempDir.path}/missing.sock',
          );
          final resMissing = await Process.run('sh', ['-c', cmdMissing]);
          expect(resMissing.exitCode, 2);
          final errMissing = parseBridgeFailure(
            stderrText: resMissing.stderr as String,
            exitCode: resMissing.exitCode,
          );
          expect(errMissing?.kind, HerdrTransportErrorKind.socketNotFound);
          expect(errMissing?.isRetryable, isFalse);

          // Socket exists, but PATH has only sh (no python3/socat/nc)
          final binDir = Directory('${tempDir.path}/empty_bin')..createSync();
          Link('${binDir.path}/sh').createSync('/bin/sh');
          final sockPath = '${tempDir.path}/present.sock';
          final server = await ServerSocket.bind(
            InternetAddress(sockPath, type: InternetAddressType.unix),
            0,
          );
          final cmdNoTool = buildSocketBridgeCommand(
            customSocketPath: sockPath,
          );
          final resNoTool = await Process.run(
            '/bin/sh',
            ['-c', cmdNoTool],
            environment: {'PATH': binDir.path},
          );
          expect(resNoTool.exitCode, 3);
          final errNoTool = parseBridgeFailure(
            stderrText: resNoTool.stderr as String,
            exitCode: resNoTool.exitCode,
          );
          expect(errNoTool?.kind, HerdrTransportErrorKind.noBridgeTool);
          expect(errNoTool?.isRetryable, isFalse);
          await server.close();
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('Bridge error parsing', () {
    test(
      'classifies structured markers and socat/nc stderr errors accurately',
      () {
        expect(
          parseBridgeFailure(
            stderrText: 'HERDR_BRIDGE_ERROR:CONNECT_FAILED:/tmp/s:refused',
            exitCode: 5,
          )?.kind,
          HerdrTransportErrorKind.connectFailed,
        );
        expect(
          parseBridgeFailure(
            stderrText: 'HERDR_BRIDGE_ERROR:CONNECT_FAILED:/tmp/s',
            exitCode: 5,
          )?.isRetryable,
          isTrue,
        );
        expect(
          parseBridgeFailure(
            stderrText: 'HERDR_BRIDGE_ERROR:PERMISSION_DENIED:/tmp/s',
            exitCode: 4,
          )?.kind,
          HerdrTransportErrorKind.permissionDenied,
        );
        expect(
          parseBridgeFailure(
            stderrText: 'socat[123] E connect(): Permission denied',
            exitCode: 1,
          )?.kind,
          HerdrTransportErrorKind.permissionDenied,
        );
        expect(
          parseBridgeFailure(
            stderrText: 'nc: unix connect failed: Connection refused',
            exitCode: 1,
          )?.kind,
          HerdrTransportErrorKind.connectFailed,
        );
        expect(
          parseBridgeFailure(
            stderrText: 'nc: unix connect failed: Connection refused',
            exitCode: 1,
          )?.isRetryable,
          isTrue,
        );
      },
    );
  });
}
