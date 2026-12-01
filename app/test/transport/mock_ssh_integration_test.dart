import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import '../support/mock_ssh_server.dart';

/// Bridges a [MockSshServer] `exec` channel to a real `/bin/sh -c <cmd>` process
/// so the full POSIX socket bridge (`python3`/`socat`/`nc`) executes end-to-end.
MockExecHandler realShellExecHandler() {
  return (command, stdin, sendStdout, sendStderr, sendExitAndClose) async {
    final proc = await Process.start('/bin/sh', ['-c', command]);
    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    proc.stdout.listen(
      (chunk) => sendStdout(Uint8List.fromList(chunk)),
      onDone: stdoutDone.complete,
    );
    proc.stderr.listen(
      (chunk) => sendStderr(Uint8List.fromList(chunk)),
      onDone: stderrDone.complete,
    );
    final stdinSub = stdin.listen(
      (chunk) => proc.stdin.add(chunk),
      onDone: () => unawaited(proc.stdin.close()),
    );
    final code = await proc.exitCode;
    await Future.wait([stdoutDone.future, stderrDone.future]);
    await stdinSub.cancel();
    sendExitAndClose(code);
  };
}

/// Starts a mock `herdr 0.9.0` Unix domain socket simulator.
Future<ServerSocket> startMockHerdrSocket(
  String sockPath, {
  int protocolVersion = 22,
  List<String> initialGlobalEvents = const [],
  SessionSnapshot? snapshot,
}) async {
  final server = await ServerSocket.bind(
    InternetAddress(sockPath, type: InternetAddressType.unix),
    0,
  );
  server.listen((sock) {
    final buf = BytesBuilder(copy: false);
    var isStreaming = false;
    late StreamSubscription<Uint8List> sub;
    sub = sock.listen(
      (chunk) {
        buf.add(chunk);
        while (true) {
          final bytes = buf.toBytes();
          final idx = bytes.indexOf(0x0A);
          if (idx == -1) break;
          final line = utf8.decode(bytes.sublist(0, idx));
          buf.clear();
          if (idx + 1 < bytes.length) {
            buf.add(bytes.sublist(idx + 1));
          }
          final req = jsonDecode(line) as Map<String, dynamic>;
          final id = req['id'] as String;
          final method = req['method'] as String;

          if (method == 'ping') {
            sock.add(
              utf8.encode(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":$protocolVersion}}\n',
              ),
            );
            unawaited(sock.flush().then((_) => sock.close()));
          } else if (method == 'session.snapshot') {
            sock.add(
              utf8.encode(
                '${jsonEncode({
                  'id': id,
                  'result': {
                    'type': 'session_snapshot',
                    'snapshot': snapshot?.toJson() ?? const <String, Object>{'version': '0.9.0', 'protocol': 22, 'workspaces': <Object>[], 'tabs': <Object>[], 'panes': <Object>[], 'layouts': <Object>[], 'agents': <Object>[]},
                  },
                })}\n',
              ),
            );
            unawaited(sock.flush().then((_) => sock.close()));
          } else if (method == 'events.subscribe') {
            isStreaming = true;
            sock.add(
              utf8.encode(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              ),
            );
            for (final ev in initialGlobalEvents) {
              sock.add(utf8.encode('$ev\n'));
            }
          } else {
            sock.add(
              utf8.encode(
                '{"id":"$id","error":{"code":"unknown_method","message":"unknown $method"}}\n',
              ),
            );
            unawaited(sock.flush().then((_) => sock.close()));
          }
        }
      },
      onDone: () {
        if (!isStreaming) {
          sock.destroy();
        }
        unawaited(sub.cancel());
      },
      onError: (_) => sock.destroy(),
    );
  });
  return server;
}

MachineProfile _makeProfile({
  required String id,
  required int port,
  required String socketPath,
  bool autoConnect = true,
}) {
  return MachineProfile(
    id: id,
    name: 'Mock Host',
    host: '127.0.0.1',
    port: port,
    username: 'alexis',
    // Override port check in model? No, MachineProfile enforces port 22 for
    // tailscaleSsh! Wait: let's check how we pass custom TCP port in tests!
    customSocketPath: socketPath,
    autoConnect: autoConnect,
    createdAt: DateTime.now().toUtc(),
  );
}

void main() {
  test('MachineProfile validates port == 22; integration tests use port override factory or direct socket adapter', () {
    // Notice MachineProfile enforces port == 22 for AuthMode.tailscaleSsh (§6).
    // Verify Dartssh2ClientFactory against MockSshServer using a port-mapping
    // HerdrSshClientFactory inside TransportEngine, AND verify real Isolate.spawn
    // TransportIsolate.start() lifecycle!
    expect(
      () => _makeProfile(
        id: '11111111-1111-4111-8111-111111111111',
        port: 2222,
        socketPath: '/tmp/a.sock',
      ),
      throwsA(isA<ModelValidationException>()),
    );
  });

  group('Real dartssh2 + MockSshServer + POSIX bridge integration', () {
    late Directory tempDir;
    late String sockPath;
    late ServerSocket unixServer;
    late MockSshServer sshServer;
    late InMemoryKnownHostStore knownHostStore;
    late TransportPoolController controller;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('herdr_int_');
      sockPath = '${tempDir.path}/herdr.sock';
      unixServer = await startMockHerdrSocket(
        sockPath,
        initialGlobalEvents: const [
          '{"event":"workspace_focused","data":{"type":"workspace_focused","workspace_id":"ws-1"}}',
        ],
      );
      sshServer = MockSshServer(onExec: realShellExecHandler());
      await sshServer.start();
      knownHostStore = InMemoryKnownHostStore();
      controller = TransportPoolController(
        knownHostStore: knownHostStore,
        gateway: InProcessTransportGateway(
          clientFactory: _LoopbackPortOverrideSshFactory(sshServer.port),
        ),
      );
    });

    tearDown(() async {
      await controller.dispose();
      await sshServer.close();
      await unixServer.close();
      await tempDir.delete(recursive: true);
    });

    test('TOFU first-use -> Trust & Connect -> ping + Channel 2 -> SessionSync -> concurrent RPC', () async {
      final profile = MachineProfile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Local Loopback',
        host: '127.0.0.1',
        port: 22,
        username: 'alexis',
        customSocketPath: sockPath,
        createdAt: DateTime.now().toUtc(),
      );

      final challenges = <HostKeyChallenge>[];
      final boundaries = <SessionSyncBoundary>[];
      final events = <EventReceived>[];
      controller.hostKeyChallenges.listen(challenges.add);
      controller.syncBoundaries.listen(boundaries.add);
      controller.events.listen(events.add);

      final connectedFuture = controller.stateChanges.firstWhere(
        (s) =>
            s.machineId == profile.id && s.phase == ConnectionPhase.connected,
      );

      controller.connectMachine(profile, bufferUntilSyncComplete: true);

      // Expect TOFU-FIRST-USE challenge
      final challenge = await controller.hostKeyChallenges.first;
      expect(challenge.isMismatch, isFalse);
      expect(challenge.keyType, 'ssh-ed25519');
      expect(challenge.fingerprintSha256, sshServer.hostKeyFingerprint);

      // Trust & Connect persists pin and completes handshake
      await controller.respondToHostKeyChallenge(
        correlationId: challenge.correlationId,
        handshakeId: challenge.handshakeId,
        trust: true,
      );

      final connectedState = await connectedFuture;
      expect(connectedState.serverVersion, '0.9.0');
      expect(connectedState.bridgeTool, BridgeTool.python3);
      expect(connectedState.resolvedSocketPath, sockPath);
      expect(sshServer.authMethodsReceived, ['none']);

      final savedPin = await knownHostStore.getPin('127.0.0.1:22');
      expect(savedPin?.fingerprintSha256, sshServer.hostKeyFingerprint);

      // SessionSyncBoundary emitted, buffered event not yet flushed until CompleteSessionSync
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(boundaries.single.readyForSnapshot, isTrue);
      expect(boundaries.single.overflow, isFalse);
      expect(events, isEmpty);

      final syncRes = await controller.completeSessionSync(
        profile.id,
        connectedState.connectionGeneration,
      );
      expect(syncRes.overflow, isFalse);
      expect(syncRes.flushedCount, 1);
      expect(events.single.envelope.event, EventKind.workspaceFocused);

      // Concurrent one-shot RPCs + typed isolate-decoded fetchSessionSnapshot
      final rpcs = await Future.wait([
        controller.sendRpc(profile.id, HerdrRequest.ping(id: 'req-10')),
        controller.sendRpc(
          profile.id,
          HerdrRequest(id: 'req-11', method: 'session.snapshot'),
        ),
      ]);
      expect(rpcs[0].result['protocol'], 22);
      expect(rpcs[1].result['type'], 'session_snapshot');

      final decodedSnap = await controller.fetchSessionSnapshot(profile.id);
      expect(decodedSnap.protocol, 22);
      expect(decodedSnap.version, '0.9.0');
    });

    test(
      'TestConnection stages TOFU in memory without mutating KnownHostStore',
      () async {
        final profile = MachineProfile(
          id: '22222222-2222-4222-8222-222222222222',
          name: 'Probe Host',
          host: '127.0.0.1',
          port: 22,
          username: 'alexis',
          customSocketPath: sockPath,
          createdAt: DateTime.now().toUtc(),
        );

        final challengeFuture = controller.hostKeyChallenges.first;
        final probe = controller.startTestConnection(profile);
        final challenge = await challengeFuture;
        expect(challenge.correlationId, probe.probeId);

        await controller.respondToHostKeyChallenge(
          correlationId: challenge.correlationId,
          handshakeId: challenge.handshakeId,
          trust: true,
        );

        final res = await probe.future;
        expect(res.protocolVersion, 22);
        expect(res.serverVersion, '0.9.0');
        expect(res.pinStatus, TestConnectionPinStatus.stagedFirstUse);
        expect(await knownHostStore.getPin('127.0.0.1:22'), isNull);
      },
    );

    test(
      'Held-userauth Tailscale check banner + delayed USERAUTH_SUCCESS',
      () async {
        sshServer.holdUserauthBanner = 'To authenticate, visit: https://login.tailscale.com/a/secret_tok_99\n';
        sshServer.userauthDelay = const Duration(milliseconds: 150);

        await knownHostStore.trustFirstUse(
          hostPortKey: '127.0.0.1:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: sshServer.hostKeyFingerprint,
        );

        final profile = MachineProfile(
          id: '33333333-3333-4333-8333-333333333333',
          name: 'Check Host',
          host: '127.0.0.1',
          port: 22,
          username: 'alexis',
          customSocketPath: sockPath,
          createdAt: DateTime.now().toUtc(),
        );

        final authRequiredFuture = controller.authCheckChallenges.first;
        final connectedFuture = controller.stateChanges.firstWhere(
          (s) =>
              s.machineId == profile.id && s.phase == ConnectionPhase.connected,
        );

        controller.connectMachine(profile, bufferUntilSyncComplete: false);
        final authReq = await authRequiredFuture;
        expect(authReq.authUrl, 'https://login.tailscale.com/a/secret_tok_99');

        final connected = await connectedFuture;
        expect(connected.phase, ConnectionPhase.connected);
      },
    );

    test('TOFU key mismatch -> Cancel retains error(hostKeyMismatch) -> Replace & Trust reconnects', () async {
      await knownHostStore.trustFirstUse(
        hostPortKey: '127.0.0.1:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
      );

      final profile = MachineProfile(
        id: '44444444-4444-4444-8444-444444444444',
        name: 'Mismatch Host',
        host: '127.0.0.1',
        port: 22,
        username: 'alexis',
        customSocketPath: sockPath,
        createdAt: DateTime.now().toUtc(),
      );

      final challengeFuture = controller.hostKeyChallenges.first;
      controller.connectMachine(profile, bufferUntilSyncComplete: false);
      final mismatchChallenge = await challengeFuture;
      expect(mismatchChallenge.isMismatch, isTrue);
      expect(mismatchChallenge.fingerprintSha256, sshServer.hostKeyFingerprint);
      expect(
        mismatchChallenge.previousPin?.fingerprintSha256,
        testEd25519Key2Fingerprint,
      );

      final errorFuture = controller.stateChanges.firstWhere(
        (s) => s.machineId == profile.id && s.phase == ConnectionPhase.error,
      );
      await controller.respondToHostKeyChallenge(
        correlationId: mismatchChallenge.correlationId,
        handshakeId: mismatchChallenge.handshakeId,
        trust: false,
      );
      final errState = await errorFuture;
      expect(errState.error?.kind, HerdrTransportErrorKind.hostKeyMismatch);
      expect(
        errState.mismatchDetails?.fingerprintSha256,
        sshServer.hostKeyFingerprint,
      );

      // Reopen and tap Replace & Trust New Key
      final connectedFuture = controller.stateChanges.firstWhere(
        (s) =>
            s.machineId == profile.id && s.phase == ConnectionPhase.connected,
      );
      await controller.respondToHostKeyChallenge(
        correlationId: profile.id,
        handshakeId: mismatchChallenge.handshakeId,
        trust: true,
      );
      final connected = await connectedFuture;
      expect(connected.phase, ConnectionPhase.connected);
      final updatedPin = await knownHostStore.getPin('127.0.0.1:22');
      expect(updatedPin?.fingerprintSha256, sshServer.hostKeyFingerprint);
      expect(updatedPin?.version, 2);
    });
  });

  test(
    'Real TransportIsolate.start() Isolate.spawn SendPort round-trip',
    () async {
      final store = InMemoryKnownHostStore();
      final ctrl = await TransportPoolController.create(knownHostStore: store);
      final profile = MachineProfile(
        id: '55555555-5555-4555-8555-555555555555',
        name: 'Isolate Smoke',
        host: '127.0.0.1',
        port: 22,
        username: 'alexis',
        createdAt: DateTime.now().toUtc(),
      );

      // SendRpc while disconnected exercises SendPort command + RpcResponse event round-trip
      await expectLater(
        () => ctrl.sendRpc(profile.id, HerdrRequest.ping(id: 'req-1')),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.notConnected,
          ),
        ),
      );
      await ctrl.dispose();
    },
  );

  final liveSock = Platform.environment['HERDR_LIVE_SOCKET_PATH'];
  test(
    'Live integration against real herdr 0.9.0 via HERDR_LIVE_SOCKET_PATH',
    skip: liveSock == null
        ? 'Set HERDR_LIVE_SOCKET_PATH to run live herdr 0.9.0 check'
        : null,
    () async {
      final sshServer = MockSshServer(onExec: realShellExecHandler());
      await sshServer.start();
      final store = InMemoryKnownHostStore();
      await store.trustFirstUse(
        hostPortKey: '127.0.0.1:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: sshServer.hostKeyFingerprint,
      );
      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(
          clientFactory: _LoopbackPortOverrideSshFactory(sshServer.port),
        ),
      );
      try {
        final profile = MachineProfile(
          id: '66666666-6666-4666-8666-666666666666',
          name: 'Live Herdr',
          host: '127.0.0.1',
          port: 22,
          username: 'alexis',
          customSocketPath: liveSock!,
          createdAt: DateTime.now().toUtc(),
        );
        final connected = ctrl.stateChanges.firstWhere(
          (s) =>
              s.machineId == profile.id && s.phase == ConnectionPhase.connected,
        );
        ctrl.connectMachine(profile, bufferUntilSyncComplete: true);
        final st = await connected;
        expect(st.phase, ConnectionPhase.connected);
        expect(st.bridgeTool, BridgeTool.python3);
        expect(st.resolvedSocketPath, liveSock);

        final pingResp = await ctrl.sendRpc(
          profile.id,
          HerdrRequest.ping(id: 'req-live-rpc'),
        );
        expect(PingResult.fromJson(pingResp.result).protocol, 22);
      } finally {
        await ctrl.dispose();
        await sshServer.close();
      }
    },
  );
}

final class _LoopbackPortOverrideSshFactory implements HerdrSshClientFactory {
  const _LoopbackPortOverrideSshFactory(this.actualPort);
  final int actualPort;

  @override
  Future<HerdrSshClient> connect({
    required String host,
    required int port,
    required String username,
    required Duration tcpTimeout,
    required FutureOr<bool> Function(String type, Uint8List fingerprint)
    onVerifyHostKey,
    required void Function(String banner) onUserauthBanner,
    AuthMode authMode = AuthMode.tailscaleSsh,
    FutureOr<String?> Function()? requestPassword,
    List<SSHKeyPair>? identities,
  }) {
    return const Dartssh2ClientFactory().connect(
      host: host,
      port: actualPort,
      username: username,
      tcpTimeout: tcpTimeout,
      onVerifyHostKey: onVerifyHostKey,
      onUserauthBanner: onUserauthBanner,
      authMode: authMode,
      requestPassword: requestPassword,
      identities: identities,
    );
  }
}
