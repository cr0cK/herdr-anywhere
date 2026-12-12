import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import '../support/fake_ssh_client.dart';
import '../support/mock_ssh_server.dart';

MachineProfile _profile({
  String id = '11111111-1111-4111-8111-111111111111',
  String name = 'Box',
  String host = '100.64.0.10',
  String username = 'alexis',
  bool autoConnect = true,
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: username,
    autoConnect: autoConnect,
    createdAt: DateTime.utc(2026, 11, 22),
  );
}

Future<FakeSshClient> _autoAcceptHandshake({
  required FutureOr<bool> Function(String type, Uint8List fingerprint)
  onVerifyHostKey,
  required void Function(String banner) onUserauthBanner,
  String fingerprint = testEd25519Key1Fingerprint,
  int protocol = 22,
  bool delayRpcReplies = false,
  List<FakeSshExecChannel>? rpcChannels,
  FakeSshExecChannel? Function()? onChannel2Created,
  void Function(FakeSshClient client)? onClientCreated,
}) async {
  late FakeSshClient client;
  client = FakeSshClient(
    onVerifyHostKey: onVerifyHostKey,
    onUserauthBanner: onUserauthBanner,
  );
  onClientCreated?.call(client);

  client.onExecute = (ch) {
    ch.emitStderr(
      'HERDR_BRIDGE_OK:python3:/home/alexis/.config/herdr/herdr.sock\n',
    );
    ch.onStdinLine = (line) {
      final map = jsonDecode(line) as Map<String, dynamic>;
      final id = map['id'] as String;
      final method = map['method'] as String;
      if (method == 'ping') {
        ch.emitStdout(
          '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":$protocol}}\n',
        );
        ch.completeRemote(exitCode: 0);
      } else if (method == 'events.subscribe') {
        final params = map['params'] as Map<String, dynamic>;
        final subs = params['subscriptions'] as List<dynamic>;
        final firstType =
            (subs.first as Map<String, dynamic>)['type'] as String;
        if (firstType.startsWith('workspace.')) {
          onChannel2Created?.call();
        }
        ch.emitStdout(
          '{"id":"$id","result":{"type":"subscription_started"}}\n',
        );
      } else {
        rpcChannels?.add(ch);
        if (!delayRpcReplies) {
          ch.emitStdout('{"id":"$id","result":{"type":"ok"}}\n');
          ch.completeRemote(exitCode: 0);
        }
      }
    };
  };

  unawaited(
    Future<void>.microtask(() async {
      final ok = await client.triggerHostKey('ssh-ed25519', fingerprint);
      if (ok) {
        client.completeAuth();
      }
    }),
  );

  return client;
}

void main() {
  group('Per-RPC 6-slot pool & dispatched settlement', () {
    test('enforces 6 concurrent slots, FIFO queue, and dispatched settlement', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final rpcChannels = <FakeSshExecChannel>[];
      final factory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
          delayRpcReplies: true,
          rpcChannels: rpcChannels,
        ),
      );

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await connected;

      final generation = ctrl.stateFor(p.id).connectionGeneration;
      final reply = HerdrRequest(id: 'reply', method: 'pane.send_keys');
      final stale = throwsA(
        isA<HerdrTransportError>()
            .having(
              (error) => error.kind,
              'kind',
              HerdrTransportErrorKind.notConnected,
            )
            .having(
              (error) => error.isOutcomeUnknown,
              'outcome unknown',
              isFalse,
            ),
      );
      await expectLater(
        ctrl.sendRpc(p.id, reply, expectedGeneration: generation - 1),
        stale,
      );
      var replyDispatched = false;
      void onDispatched() => replyDispatched = true;
      await expectLater(
        ctrl.tryDispatchRpc(
          p.id,
          reply,
          expectedGeneration: generation - 1,
          onDispatched: onDispatched,
        ),
        stale,
      );
      expect(replyDispatched, isFalse);
      expect(rpcChannels, isEmpty);

      // Launch 7 mutating RPCs; first 6 acquire slots immediately, 7th queues.
      final futures = <Future<HerdrSuccessResponse>>[];
      for (var i = 1; i <= 7; i++) {
        futures.add(
          ctrl.sendRpc(
            p.id,
            HerdrRequest(id: 'req-m-$i', method: 'pane.send_text'),
            timeout: i == 7
                ? const Duration(milliseconds: 50)
                : const Duration(seconds: 5),
          ),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(rpcChannels.length, 6);
      expect(ctrl.stateFor(p.id).activeRpcCount, 6);
      expect(ctrl.stateFor(p.id).queuedRpcCount, 1);

      expect(
        await ctrl.tryDispatchRpc(
          p.id,
          reply,
          expectedGeneration: generation,
          onDispatched: onDispatched,
        ),
        isNull,
      );
      expect(replyDispatched, isFalse);
      expect(ctrl.stateFor(p.id).queuedRpcCount, 1);

      // 7th was queued (not dispatched), so timeout yields isOutcomeUnknown: false
      // and never acquires a slot!
      await expectLater(
        futures[6],
        throwsA(
          isA<HerdrTransportError>()
              .having((e) => e.kind, 'kind', HerdrTransportErrorKind.timeout)
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isFalse),
        ),
      );
      expect(rpcChannels.length, 6);

      // Complete slot 1 using its monotonic connection wire id (req-3), then
      // drop transport while slots 2..6 are dispatched.
      final wireReq1 =
          jsonDecode(rpcChannels[0].stdinLines.single) as Map<String, dynamic>;
      expect(wireReq1['id'], 'req-3');
      rpcChannels[0].emitStdout(
        '{"id":"${wireReq1['id']}","result":{"type":"sent"}}\n',
      );
      rpcChannels[0].completeRemote();
      final r1 = await futures[0];
      expect(r1.result['type'], 'sent');

      expect(rpcChannels, hasLength(6));
      final admitted = ctrl.tryDispatchRpc(
        p.id,
        reply,
        expectedGeneration: generation,
        onDispatched: onDispatched,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(replyDispatched, isTrue);
      expect(rpcChannels, hasLength(7));
      final wireReply = jsonDecode(
        rpcChannels.last.stdinLines.single,
      ) as Map<String, dynamic>;
      expect(wireReply['method'], 'pane.send_keys');
      rpcChannels.last.emitStdout(
        '{"id":"${wireReply['id']}","result":{"type":"sent"}}\n',
      );
      rpcChannels.last.completeRemote();
      expect((await admitted)?.result['type'], 'sent');

      factory.clients.single.dropTransport();
      for (var i = 1; i < 6; i++) {
        await expectLater(
          futures[i],
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.disconnectedInFlight,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse)
                .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
          ),
        );
      }
    });

    test('read-only timeout/disconnect has isRetryable: true and isOutcomeUnknown: false; requestTooLarge & frameTooLarge isolated', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final rpcChannels = <FakeSshExecChannel>[];
      final factory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
          delayRpcReplies: true,
          rpcChannels: rpcChannels,
        ),
      );

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      // Not connected yet -> notConnected
      await expectLater(
        () => ctrl.sendRpc(p.id, HerdrRequest.ping(id: 'req-nc')),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.notConnected,
          ),
        ),
      );

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await connected;

      // Outbound > 1 MiB fails locally without opening a channel
      final oversized = HerdrRequest(
        id: 'req-big',
        method: 'pane.read',
        params: {'pad': 'a' * (maxOutboundLineBytes + 10)},
      );
      await expectLater(
        () => ctrl.sendRpc(p.id, oversized),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.requestTooLarge,
          ),
        ),
      );
      expect(rpcChannels, isEmpty);

      // Wire-ID replacement crosses 1 MiB in BOTH directions:
      // (a) Caller ID 'x' fits, but wire ID 'req-N' overflows 1 MiB -> rejected with 0 channels opened.
      final probeReq = HerdrRequest(
        id: 'x',
        method: 'pane.read',
        params: {'pad': ''},
      );
      final baseBytes = HerdrProtocolCodec.encodeRequestBytes(probeReq).length;
      final padToFitCaller = maxOutboundLineBytes - baseBytes;
      final overflowsOnWireId = HerdrRequest(
        id: 'x',
        method: 'pane.read',
        params: {'pad': 'a' * padToFitCaller},
      );
      expect(
        HerdrProtocolCodec.encodeRequestBytes(overflowsOnWireId).length,
        maxOutboundLineBytes,
      );
      final rpcCountBeforeOverflow = rpcChannels.length;
      await expectLater(
        () => ctrl.sendRpc(p.id, overflowsOnWireId),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.requestTooLarge,
          ),
        ),
      );
      expect(rpcChannels.length, rpcCountBeforeOverflow);

      // (b) Caller ID is longer than wire ID, overflowing 1 MiB with caller ID,
      //     but shrinking <= 1 MiB once wire ID ('req-N') is assigned -> opens channel & succeeds.
      final shrinksUnderWireId = HerdrRequest(
        id: 'very-long-caller-id-0123456789abcdef',
        method: 'pane.read',
        params: {'pad': 'a' * (padToFitCaller - 16)},
      );
      expect(
        utf8.encode('${jsonEncode(shrinksUnderWireId.toJson())}\n').length,
        greaterThan(maxOutboundLineBytes),
      );
      final shrinkFuture = ctrl.sendRpc(p.id, shrinksUnderWireId);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(rpcChannels.length, rpcCountBeforeOverflow + 1);
      final shrinkCh = rpcChannels.last;
      final shrinkWireReq =
          jsonDecode(shrinkCh.stdinLines.single) as Map<String, dynamic>;
      shrinkCh.emitStdout(
        '{"id":"${shrinkWireReq['id']}","result":{"type":"ok"}}\n',
      );
      shrinkCh.completeRemote();
      final shrinkResp = await shrinkFuture;
      expect(shrinkResp.result['type'], 'ok');
      rpcChannels.clear();

      // Read-only RPC timeout
      await expectLater(
        () => ctrl.sendRpc(
          p.id,
          HerdrRequest(id: 'req-ro-to', method: 'pane.read'),
          timeout: const Duration(milliseconds: 40),
        ),
        throwsA(
          isA<HerdrTransportError>()
              .having((e) => e.kind, 'kind', HerdrTransportErrorKind.timeout)
              .having((e) => e.isRetryable, 'isRetryable', isTrue)
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isFalse),
        ),
      );

      // Inbound > 16 MiB on one-shot RPC fails ONLY that RPC without dropping SSH
      final bigRespFuture = ctrl.sendRpc(
        p.id,
        HerdrRequest(id: 'req-16m', method: 'pane.read'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final bigCh = rpcChannels.last;
      bigCh.emitStdoutBytes(
        Uint8List(maxInboundLineBytes + 10)
          ..fillRange(0, maxInboundLineBytes + 10, 0x41),
      );
      await expectLater(
        bigRespFuture,
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.frameTooLarge,
              )
              .having((e) => e.isRetryable, 'isRetryable', isFalse),
        ),
      );
      // SSH session & Channel 2 remain connected!
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.connected);
    });

    test('ping protocol != 22 aborts fatally with protocolMismatch', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final factory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
          protocol: 21,
        ),
      );
      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final errFuture = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.error,
      );
      ctrl.connectMachine(p);
      final st = await errFuture;
      expect(st.error?.kind, HerdrTransportErrorKind.protocolMismatch);
      expect(st.error?.isRetryable, isFalse);
    });
  });

  group('Channel 2, 256-event sync buffer, and coupled teardown', () {
    test('256-event sync buffer handles overflow re-arm and ResetSessionSyncBuffer', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      late FakeSshExecChannel ch2;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch2 = ch;
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final received = <EventReceived>[];
      ctrl.events.listen(received.add);

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: true);
      final st = await connected;

      // Push 257 events to trigger overflow (>256)
      for (var i = 0; i < 257; i++) {
        ch2.emitStdout(
          '{"event":"workspace_focused","data":{"type":"workspace_focused","workspace_id":"ws-$i"}}\n',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, isEmpty);

      // First CompleteSessionSync returns overflow: true without flushing partial events
      final overflowRes = await ctrl.completeSessionSync(
        p.id,
        st.connectionGeneration,
      );
      expect(overflowRes.overflow, isTrue);
      expect(overflowRes.flushedCount, 0);
      expect(received, isEmpty);

      // Ring buffer is now re-armed; push 2 events, call ResetSessionSyncBuffer, push 1 final event
      ch2.emitStdout(
        '{"event":"workspace_focused","data":{"type":"workspace_focused","workspace_id":"ws-stale"}}\n',
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      ctrl.resetSessionSyncBuffer(p.id, st.connectionGeneration);
      ch2.emitStdout(
        '{"event":"workspace_focused","data":{"type":"workspace_focused","workspace_id":"ws-final"}}\n',
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final okRes = await ctrl.completeSessionSync(
        p.id,
        st.connectionGeneration,
      );
      expect(okRes.overflow, isFalse);
      expect(okRes.flushedCount, 1);
      expect(
        (received.single.envelope.data as WorkspaceFocusedEvent).workspaceId,
        'ws-final',
      );
    });

    test('Channel 2 frameTooLarge transitions fatally to error(frameTooLarge) without retry', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      late FakeSshExecChannel ch2;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            if (map['method'] == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else {
              ch2 = ch;
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await connected;

      final errorFuture = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.error,
      );
      ch2.emitStdoutBytes(
        Uint8List(maxInboundLineBytes + 5)
          ..fillRange(0, maxInboundLineBytes + 5, 0x42),
      );
      final errState = await errorFuture;
      expect(errState.error?.kind, HerdrTransportErrorKind.frameTooLarge);
      expect(errState.error?.isRetryable, isFalse);
    });
  });

  group('Targeted pane subscriptions (max 2, replacesGeneration, pre-ack, isolation)', () {
    test('enforces max 2 streams, stale replacesGeneration rejection, pre-ack timeout, and error isolation', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final subChannels = <FakeSshExecChannel>[];
      var dropSubAck = false;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            if (map['method'] == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (map['method'] == 'events.subscribe') {
              final subs = map['params']['subscriptions'] as List<dynamic>;
              final firstType = subs.first['type'] as String;
              if (firstType.startsWith('workspace.')) {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"subscription_started"}}\n',
                );
              } else {
                subChannels.add(ch);
                if (!dropSubAck) {
                  ch.emitStdout(
                    '{"id":"$id","result":{"type":"subscription_started"}}\n',
                  );
                }
              }
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(
          clientFactory: factory,
          config: const TransportConfig(
            subscriptionPreAckTimeout: Duration(milliseconds: 80),
          ),
        ),
      );
      addTearDown(ctrl.dispose);

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await connected;

      final h1 = await ctrl.openPaneSubscription(p.id, const [
        PaneScrollChangedSubscription(paneId: 'p1'),
      ]);
      final h2 = await ctrl.openPaneSubscription(p.id, const [
        PaneScrollChangedSubscription(paneId: 'p2'),
      ]);
      expect(await h1.events.first, isA<PaneSubscriptionStarted>());
      expect(await h2.events.first, isA<PaneSubscriptionStarted>());

      // 3rd stream fails with maxStreamsExceeded
      await expectLater(
        () => ctrl.openPaneSubscription(p.id, const [
          PaneScrollChangedSubscription(paneId: 'p3'),
        ]),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.maxStreamsExceeded,
          ),
        ),
      );

      // Replace h1 with h3 works
      final h3 = await ctrl.openPaneSubscription(p.id, const [
        PaneScrollChangedSubscription(paneId: 'p3'),
      ], replacesGeneration: h1.streamGeneration);
      expect(await h3.events.first, isA<PaneSubscriptionStarted>());

      // Stale replacesGeneration (h1 already closed!) while h2 & h3 active STILL rejects!
      await expectLater(
        () => ctrl.openPaneSubscription(p.id, const [
          PaneScrollChangedSubscription(paneId: 'p4'),
        ], replacesGeneration: h1.streamGeneration),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.maxStreamsExceeded,
          ),
        ),
      );

      // Streaming error on h2 isolates to h2, leaving h3 & Channel 2 healthy!
      final h2ErrFuture = h2.events.firstWhere(
        (e) => e is PaneSubscriptionError,
      );
      subChannels[1].emitStdout('not-valid-json\n');
      expect(await h2ErrFuture, isA<PaneSubscriptionError>());
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.connected);

      // Pre-ack timeout on new stream emits error + closed leaving Channel 2 healthy
      dropSubAck = true;
      final h4 = await ctrl.openPaneSubscription(p.id, const [
        PaneScrollChangedSubscription(paneId: 'p4'),
      ]);
      final h4Events = await h4.events.toList();
      expect(h4Events.any((e) => e is PaneSubscriptionError), isTrue);
      expect(h4Events.last, isA<PaneSubscriptionClosed>());
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.connected);
    });
  });

  group('Tailscale AUTH-CHECK 5-min precedence, 2s verifying, and Cancel', () {
    test('5-min resume precedence #1 (<=5m advances), #2 (>5m fatal authCheckExpired), #3 (dropped <=5m fresh handshake)', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      var now = DateTime.utc(2026, 11, 24, 12, 0, 0);
      var holdAuth = true;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            if (map['method'] == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (holdAuth) {
                c.triggerBanner('Visit https://login.tailscale.com/a/tok1');
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(
          clientFactory: factory,
          now: () => now,
          config: const TransportConfig(
            authCheckVerifyTimeout: Duration(milliseconds: 50),
          ),
        ),
      );
      addTearDown(ctrl.dispose);

      // Case 1: pause, USERAUTH_SUCCESS arrives in background, resume at 4m -> connected!
      final authWait = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      final authState = await authWait;
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      // Verify pause does NOT tear down awaitingAuthCheck
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.awaitingAuthCheck);

      // ResumeAuthCheck 2s hint test before approval
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      final hintFuture = ctrl.authCheckChallenges.firstWhere(
        (e) => e.stillPendingHint,
      );
      ctrl.resumeAuthCheck(
        correlationId: p.id,
        handshakeId: authState.authCheck!.handshakeId,
      );
      expect((await hintFuture).stillPendingHint, isTrue);

      // Background complete <= 5 min
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      now = now.add(const Duration(minutes: 4));
      factory.clients.last.completeAuth();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.awaitingAuthCheck);

      final connectedFuture = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      expect((await connectedFuture).phase, ConnectionPhase.connected);

      // Case 2: > 5 min expired even with USERAUTH_SUCCESS buffered -> fatal authCheckExpired
      ctrl.disconnectMachine(p.id);
      holdAuth = true;
      final authWait2 = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await authWait2;
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      factory.clients.last.completeAuth();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      now = now.add(const Duration(minutes: 6));

      final expiredFuture = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.error,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      final expired = await expiredFuture;
      expect(expired.error?.kind, HerdrTransportErrorKind.authCheckExpired);

      // Case 3: socket dropped in background before 5 min -> fresh handshake on resume
      ctrl.disconnectMachine(p.id);
      holdAuth = true;
      final authWait3 = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await authWait3;
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      factory.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      holdAuth = false;
      now = now.add(const Duration(minutes: 1));
      final reconnected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      expect((await reconnected).phase, ConnectionPhase.connected);
    });

    test('CancelAuthCheck during protocolPing aborts handshakeId and sets userDisconnected', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      late FakeSshExecChannel pingCh;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          pingCh = ch;
          // Delay ping reply until after CancelAuthCheck
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.triggerBanner('Visit https://login.tailscale.com/a/tok2');
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final authWait = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      final authState = await authWait;
      final hsId = authState.authCheck!.handshakeId;

      final pingStage = ctrl.stateChanges.firstWhere(
        (s) => s.subStage == ConnectionSubStage.protocolPing,
      );
      factory.clients.last.completeAuth();
      await pingStage;

      final disconnectedFuture = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p.id && s.phase == ConnectionPhase.disconnected,
      );
      ctrl.cancelAuthCheck(correlationId: p.id, handshakeId: hsId);
      final discState = await disconnectedFuture;
      expect(discState.phase, ConnectionPhase.disconnected);
      expect(discState.intent, ConnectionIntent.userDisconnected);

      // Late ping reply is ignored
      pingCh.emitStdout(
        '{"id":"req-1","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.disconnected);
    });
  });

  group('Keepalive, Backoff, Sibling Invalidation, Latched TOFU, and Lifecycle', () {
    test('3 consecutive missed keepalives trigger coupled teardown; 2 misses + 1 success resets', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      var failPing = false;
      final factory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
          onClientCreated: (c) {
            c.onPing = () async {
              if (failPing) throw Exception('keepalive lost');
            };
          },
        ),
      );

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(
          clientFactory: factory,
          config: const TransportConfig(
            keepaliveInterval: Duration(milliseconds: 30),
            keepaliveProbeTimeout: Duration(milliseconds: 20),
            maxMissedKeepalives: 3,
            maxBackoff: Duration(seconds: 30),
          ),
        ),
      );
      addTearDown(ctrl.dispose);

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      await connected;

      // 2 misses then 1 success -> stays connected
      failPing = true;
      await Future<void>.delayed(const Duration(milliseconds: 70));
      failPing = false;
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.connected);

      // 3 consecutive misses -> reconnecting
      final reconnectingFuture = ctrl.stateChanges.firstWhere(
        (s) => s.phase == ConnectionPhase.reconnecting,
      );
      failPing = true;
      final reconnecting = await reconnectingFuture;
      expect(reconnecting.phase, ConnectionPhase.reconnecting);
    });

    test(
      'computeBoundedBackoffDelay clamps jittered delay strictly <= 30s',
      () {
        for (var attempt = 0; attempt < 15; attempt++) {
          final minJitter = computeBoundedBackoffDelay(
            attempt: attempt,
            randomUnit: 0.0,
          );
          final maxJitter = computeBoundedBackoffDelay(
            attempt: attempt,
            randomUnit: 1.0,
          );
          expect(minJitter.inMilliseconds, greaterThan(0));
          expect(maxJitter.inMilliseconds, lessThanOrEqualTo(30000));
        }
        expect(
          computeBoundedBackoffDelay(attempt: 0, randomUnit: 0.5),
          const Duration(seconds: 1),
        );
        expect(
          computeBoundedBackoffDelay(attempt: 1, randomUnit: 0.5),
          const Duration(seconds: 2),
        );
        expect(
          computeBoundedBackoffDelay(attempt: 5, randomUnit: 0.5),
          const Duration(seconds: 30),
        );
        expect(
          computeBoundedBackoffDelay(attempt: 5, randomUnit: 1.0),
          const Duration(seconds: 30),
        );
      },
    );

    test('latched awaitingHostKey survives pre-auth socket drop and forgetHostKey disconnects shared sessions', () async {
      final store = InMemoryKnownHostStore();
      final p1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'M1',
      );
      final p2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'M2',
      );

      final factory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        ),
      );

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      // Connect p1 -> TOFU prompt -> drop pre-auth socket while latched
      final challengeFuture = ctrl.hostKeyChallenges.first;
      ctrl.connectMachine(p1, bufferUntilSyncComplete: false);
      final ch = await challengeFuture;
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.awaitingHostKey);

      factory.clients.single.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Still latched in awaitingHostKey!
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.awaitingHostKey);

      // Trust & Connect triggers fresh handshake and connects!
      final p1Connected = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      await ctrl.respondToHostKeyChallenge(
        correlationId: ch.correlationId,
        handshakeId: ch.handshakeId,
        trust: true,
      );
      expect((await p1Connected).phase, ConnectionPhase.connected);

      // Connect p2 sharing same hostPortKey -> auto-allows & connects
      final p2Connected = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p2.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p2, bufferUntilSyncComplete: false);
      expect((await p2Connected).phase, ConnectionPhase.connected);

      // forgetHostKey disconnects BOTH p1 and p2 with userDisconnected
      await ctrl.forgetHostKey(p1.hostPortKey);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.disconnected);
      expect(ctrl.stateFor(p1.id).intent, ConnectionIntent.userDisconnected);
      expect(ctrl.stateFor(p2.id).phase, ConnectionPhase.disconnected);
      expect(ctrl.stateFor(p2.id).intent, ConnectionIntent.userDisconnected);
    });

    test('AppLifecycle paused/resumed and Reconnect All preserve userDisconnected and hostKeyRejected', () async {
      final store = InMemoryKnownHostStore();
      final pActive = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Active',
      );
      final pRejected = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Rejected',
        host: '100.64.0.20',
      );
      await store.trustFirstUse(
        hostPortKey: pActive.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final factory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        ),
      );

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      // Connect pActive
      final activeConnected = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == pActive.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(pActive, bufferUntilSyncComplete: false);
      await activeConnected;

      // Reject pRejected TOFU
      final rejChFuture = ctrl.hostKeyChallenges.first;
      ctrl.connectMachine(pRejected, bufferUntilSyncComplete: false);
      final rejCh = await rejChFuture;
      final rejDisconnected = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == pRejected.id &&
            s.phase == ConnectionPhase.disconnected,
      );
      await ctrl.respondToHostKeyChallenge(
        correlationId: rejCh.correlationId,
        handshakeId: rejCh.handshakeId,
        trust: false,
      );
      final rejState = await rejDisconnected;
      expect(rejState.diagnosticsNote, 'hostKeyRejected');

      // Pause & resume: pActive reconnects, pRejected stays disconnected
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(ctrl.stateFor(pActive.id).phase, ConnectionPhase.disconnected);

      final activeReconnected = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == pActive.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      expect((await activeReconnected).phase, ConnectionPhase.connected);
      expect(ctrl.stateFor(pRejected.id).phase, ConnectionPhase.disconnected);

      // Reconnect All skips connected pActive and hostKeyRejected pRejected
      final clientsBefore = factory.clients.length;
      ctrl.reconnectAll([pActive, pRejected]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(factory.clients.length, clientsBefore);
    });

    test(
      'fail-closed known_hosts corrupt and locked errors classify properly',
      () async {
        final store = InMemoryKnownHostStore()
          ..simulatedFailure = const KnownHostStoreCorruptException(
            'bad hmac',
            isWholeBlobCorrupt: true,
          );
        final p = _profile();
        final factory = FakeSshClientFactory(
          ({
            required host,
            required port,
            required username,
            required tcpTimeout,
            required onVerifyHostKey,
            required onUserauthBanner,
          }) => _autoAcceptHandshake(
            onVerifyHostKey: onVerifyHostKey,
            onUserauthBanner: onUserauthBanner,
          ),
        );

        final ctrl = TransportPoolController(
          knownHostStore: store,
          gateway: InProcessTransportGateway(clientFactory: factory),
        );
        addTearDown(ctrl.dispose);

        final errFuture = ctrl.stateChanges.firstWhere(
          (s) => s.phase == ConnectionPhase.error,
        );
        ctrl.connectMachine(p);
        final st = await errFuture;
        expect(st.error?.kind, HerdrTransportErrorKind.knownHostStoreCorrupt);
        expect(st.error?.isRetryable, isFalse);

        // Transient locked storage -> reconnecting (storageUnavailable)
        store.simulatedFailure = const KnownHostStoreUnavailableException(
          'locked -25308',
        );
        final reconnFuture = ctrl.stateChanges.firstWhere(
          (s) => s.phase == ConnectionPhase.reconnecting,
        );
        ctrl.retryMachine(p.id);
        final stLocked = await reconnFuture;
        expect(
          stLocked.error?.kind,
          HerdrTransportErrorKind.storageUnavailable,
        );
        expect(stLocked.error?.isRetryable, isTrue);
      },
    );

    test('regression: delayed probe trust, awaitingAuthCheck invalidation, removeMachine RPC settlement, paused retry, and informational URL banner', () async {
      final store = InMemoryKnownHostStore();
      final p1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'P1',
      );
      final p2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'P2',
      );

      var holdBannerCheck = false;
      var sendInfoUrlBanner = false;
      var delayRpc = false;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (!delayRpc) {
              ch.emitStdout('{"id":"$id","result":{"type":"ok"}}\n');
              ch.completeRemote();
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (sendInfoUrlBanner) {
                c.triggerBanner('Motd docs: https://example.com/help');
              }
              if (holdBannerCheck) {
                c.triggerBanner('Visit https://login.tailscale.com/a/tok-sib');
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );

      // 1. Delayed reply to cancelled probe challenge must NOT write pin to KnownHostStore
      final chFuture = ctrl.hostKeyChallenges.first;
      final probe = ctrl.startTestConnection(p1);
      final probeCh = await chFuture;
      expect(probeCh.isProbe, isTrue);
      probe.cancel();
      await expectLater(probe.future, throwsA(isA<HerdrTransportError>()));
      await ctrl.respondToHostKeyChallenge(
        correlationId: probeCh.correlationId,
        handshakeId: probeCh.handshakeId,
        trust: true,
        fallbackChallenge: probeCh,
      );
      expect(await store.getPin(p1.hostPortKey), isNull);

      // 2. Informational banner with non-Tailscale URL does NOT abort valid none auth
      await store.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      sendInfoUrlBanner = true;
      final p1Connected = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p1, bufferUntilSyncComplete: false);
      expect((await p1Connected).phase, ConnectionPhase.connected);
      sendInfoUrlBanner = false;

      // 3. Sibling in awaitingAuthCheck is invalidated and reconnected on pin replacement
      holdBannerCheck = true;
      final p2AuthCheck = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == p2.id &&
            s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl.connectMachine(p2, bufferUntilSyncComplete: false);
      await p2AuthCheck;

      holdBannerCheck = false;
      final existingPin = (await store.getPin(p1.hostPortKey))!;
      final newPin = await store.replacePin(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
        expectedPinVersion: existingPin.version,
        expectedFingerprintSha256: existingPin.fingerprintSha256,
      );
      final p2Reconnected = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p2.id && s.phase == ConnectionPhase.connecting,
      );
      ctrl.invalidateHostKey(p1.hostPortKey, replacementPin: newPin);
      expect((await p2Reconnected).phase, ConnectionPhase.connecting);

      // 4. Retry while paused transitions to disconnected and reconnects on resume
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      final pausedDisc = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.disconnected,
      );
      ctrl.retryMachine(p1.id);
      expect((await pausedDisc).phase, ConnectionPhase.disconnected);

      // Restore pin1 so p1 connects on resume
      final pinAfter = (await store.getPin(p1.hostPortKey))!;
      await store.replacePin(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
        expectedPinVersion: pinAfter.version,
        expectedFingerprintSha256: pinAfter.fingerprintSha256,
      );
      final resumedConn = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      expect((await resumedConn).phase, ConnectionPhase.connected);

      // 5. removeMachine settles in-flight mutating RPC with isOutcomeUnknown: true
      delayRpc = true;
      final inFlightMut = ctrl.sendRpc(
        p1.id,
        HerdrRequest(id: 'req-mut', method: 'pane.send_text'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      ctrl.removeMachine(p1.id);
      await expectLater(
        inFlightMut,
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.disconnectedInFlight,
              )
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
        ),
      );

      // 6. Disposing engine/pool with multiple active probes does not throw ConcurrentModificationError
      final p3 = _profile(
        id: '33333333-3333-4333-8333-333333333333',
        host: '100.64.0.30',
      );
      final probeA = ctrl.startTestConnection(p3);
      final probeB = ctrl.startTestConnection(p3);
      final fA = expectLater(
        probeA.future,
        throwsA(isA<HerdrTransportError>()),
      );
      final fB = expectLater(
        probeB.future,
        throwsA(isA<HerdrTransportError>()),
      );
      await ctrl.dispose();
      await Future.wait([fA, fB]);
    });

    test('Round 2 #1: stale fallbackChallenge does not write pin', () async {
      final store1 = InMemoryKnownHostStore();
      var attempts1 = 0;
      final factory1 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        attempts1++;
        final client = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        unawaited(
          Future<void>.microtask(() async {
            await client.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            );
          }),
        );
        return client;
      });
      final ctrl1 = TransportPoolController(
        knownHostStore: store1,
        gateway: InProcessTransportGateway(clientFactory: factory1),
      );
      final p1 = _profile();
      final ch1Future = ctrl1.hostKeyChallenges.first;
      ctrl1.connectMachine(p1, bufferUntilSyncComplete: false);
      final ch1 = await ch1Future;
      ctrl1.disconnectMachine(p1.id);
      await Future<void>.delayed(Duration.zero);
      await ctrl1.respondToHostKeyChallenge(
        correlationId: p1.id,
        handshakeId: ch1.handshakeId,
        trust: true,
        fallbackChallenge: ch1,
      );
      expect(await store1.getPin(p1.hostPortKey), isNull);
      expect(attempts1, 1);
      await ctrl1.dispose();
    });

    test('Round 2 #2: pin replacement while paused disconnects awaitingAuthCheck until resumed', () async {
      final store2 = InMemoryKnownHostStore();
      final p1 = _profile();
      final pinA = await store2.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var connectCalls2 = 0;
      var holdBanner2 = true;
      final factory2 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        connectCalls2++;
        final fp = connectCalls2 == 1
            ? testEd25519Key1Fingerprint
            : testEd25519Key2Fingerprint;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey('ssh-ed25519', fp)) {
              if (holdBanner2) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/paused-tok',
                );
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });
      final ctrl2 = TransportPoolController(
        knownHostStore: store2,
        gateway: InProcessTransportGateway(clientFactory: factory2),
      );
      final authCheck2 = ctrl2.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl2.connectMachine(p1, bufferUntilSyncComplete: false);
      await authCheck2;

      ctrl2.setAppLifecycle(TransportAppLifecycle.paused);
      final pausedCalls2 = connectCalls2;
      final newPin2 = await store2.replacePin(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
        expectedPinVersion: pinA.version,
        expectedFingerprintSha256: pinA.fingerprintSha256,
      );
      final disc2 = ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.disconnected,
      );
      ctrl2.invalidateHostKey(p1.hostPortKey, replacementPin: newPin2);
      expect((await disc2).phase, ConnectionPhase.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(connectCalls2, pausedCalls2);

      holdBanner2 = false;
      final resumedConn2 = ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl2.setAppLifecycle(TransportAppLifecycle.resumed);
      expect((await resumedConn2).phase, ConnectionPhase.connected);
      expect(connectCalls2, pausedCalls2 + 1);
      await ctrl2.dispose();
    });

    test('Round 2 #3: stalled execute() on one-shot RPC triggers coupled recovery off connected phase', () async {
      final store3 = InMemoryKnownHostStore();
      final p1 = _profile();
      await store3.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var hangRpcExecute = false;
      final factory3b = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        var execCount = 0;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecuteAsync = (cmd) async {
          execCount++;
          if (hangRpcExecute && execCount > 2) {
            return Completer<HerdrSshExecChannel>().future;
          }
          final ch = FakeSshExecChannel(command: cmd);
          c.openedChannels.add(ch);
          ch.onStdinLine = (line) {
            final req = jsonDecode(line) as Map<String, dynamic>;
            final method = req['method'] as String;
            final id = req['id'] as String;
            if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            }
          };
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            final ok = await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            );
            if (ok) c.completeAuth();
          }),
        );
        return c;
      });
      final ctrl3 = TransportPoolController(
        knownHostStore: store3,
        gateway: InProcessTransportGateway(clientFactory: factory3b),
      );
      final conn3 = ctrl3.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl3.connectMachine(p1, bufferUntilSyncComplete: false);
      await conn3;
      hangRpcExecute = true;
      final reconnecting3 = ctrl3.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.reconnecting,
      );
      await expectLater(
        ctrl3.sendRpc(
          p1.id,
          HerdrRequest(id: '1', method: 'session.list'),
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect((await reconnecting3).phase, ConnectionPhase.reconnecting);
      await ctrl3.dispose();
    });

    test('Round 2 #4: late Channel 2 execute failure from attempt 1 does not cancel attempt 2 preAckTimer', () async {
      final store4a = InMemoryKnownHostStore();
      final p1 = _profile();
      await store4a.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var connectSeq4a = 0;
      final ch2Reject1 = Completer<HerdrSshExecChannel>();
      final attempt1Ch2Entered = Completer<void>();
      final attempt2Ch2Entered = Completer<void>();
      final factory4a = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final attempt = ++connectSeq4a;
        var execSeq = 0;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecuteAsync = (cmd) async {
          execSeq++;
          if (attempt == 1 && execSeq == 2) {
            if (!attempt1Ch2Entered.isCompleted) attempt1Ch2Entered.complete();
            return ch2Reject1.future;
          }
          if (attempt == 2 && execSeq == 2 && !attempt2Ch2Entered.isCompleted) {
            attempt2Ch2Entered.complete();
          }
          final ch = FakeSshExecChannel(command: cmd);
          c.openedChannels.add(ch);
          ch.onStdinLine = (line) {
            final req = jsonDecode(line) as Map<String, dynamic>;
            final id = req['id'] as String;
            final method = req['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              // Attempt #2 holds ack forever so preAckTimeout fires!
            }
          };
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            final ok = await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            );
            if (ok) c.completeAuth();
          }),
        );
        return c;
      });
      final ctrl4a = TransportPoolController(
        knownHostStore: store4a,
        gateway: InProcessTransportGateway(
          clientFactory: factory4a,
          config: const TransportConfig(
            subscriptionPreAckTimeout: Duration(milliseconds: 60),
          ),
        ),
      );
      ctrl4a.connectMachine(p1, bufferUntilSyncComplete: false);
      await attempt1Ch2Entered.future;
      final err4aFuture = ctrl4a.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.reconnecting,
      );
      ctrl4a.retryMachine(p1.id);
      await attempt2Ch2Entered.future;
      ch2Reject1.completeError(StateError('late failure from attempt 1'));
      final err4a = await err4aFuture;
      expect(err4a.error?.kind, HerdrTransportErrorKind.timeout);
      await ctrl4a.dispose();
    });

    test('Round 2 #5: deferred rejected banner turns connect timeout into fatal authDenied', () async {
      final store4 = InMemoryKnownHostStore();
      final p1 = _profile();
      await store4.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      final factory4 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        unawaited(
          Future<void>.microtask(() async {
            final ok = await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            );
            if (ok) {
              c.triggerBanner(
                'Auth required: http://login.tailscale.com/a/bad\n',
              );
            }
          }),
        );
        return c;
      });
      final ctrl4 = TransportPoolController(
        knownHostStore: store4,
        gateway: InProcessTransportGateway(
          clientFactory: factory4,
          config: const TransportConfig(
            connectTimeout: Duration(milliseconds: 40),
          ),
        ),
      );
      final err4 = ctrl4.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.error,
      );
      ctrl4.connectMachine(p1, bufferUntilSyncComplete: false);
      final st4 = await err4;
      expect(st4.error?.kind, HerdrTransportErrorKind.authDenied);
      expect(st4.error?.isRetryable, isFalse);
      await ctrl4.dispose();
    });

    test('Round 2 #6: gateway error latches terminated state, drops queued events, clears counts, and rejects sendRpc', () async {
      final p1 = _profile();
      final fakeGateway = _FailingGateway();
      var connectedCallbackFired = false;
      final ctrl5 = TransportPoolController(
        knownHostStore: InMemoryKnownHostStore(),
        gateway: fakeGateway,
        onMachineConnected: (_, _) => connectedCallbackFired = true,
      );
      ctrl5.connectMachine(p1, bufferUntilSyncComplete: false);
      final err5Future = ctrl5.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.error,
      );
      fakeGateway.triggerCrash('boom');
      final st5 = await err5Future;
      expect(st5.error?.kind, HerdrTransportErrorKind.disconnectedInFlight);
      expect(st5.activeRpcCount, 0);
      expect(st5.queuedRpcCount, 0);

      // Queued ConnectionStateChanged(connected) arriving after crash must be ignored.
      fakeGateway.emitFakeConnected(p1.id);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl5.stateFor(p1.id).phase, ConnectionPhase.error);
      expect(connectedCallbackFired, isFalse);

      await expectLater(
        ctrl5.sendRpc(p1.id, HerdrRequest(id: '1', method: 'ping')),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.disconnectedInFlight,
          ),
        ),
      );
      await ctrl5.dispose();
    });

    test('Round 3 #1: trust approval queued behind slow store op is retired on disconnectMachine', () async {
      final slowStore = _QueuedSlowKnownHostStore();
      final p1 = _profile();
      final p2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        host: '100.64.0.20',
      );
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        unawaited(
          Future<void>.microtask(() async {
            await c.triggerHostKey('ssh-ed25519', testEd25519Key1Fingerprint);
          }),
        );
        return c;
      });
      final ctrl = TransportPoolController(
        knownHostStore: slowStore,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      final ch1Future = ctrl.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == p1.id,
      );
      ctrl.connectMachine(p1, bufferUntilSyncComplete: false);
      final ch1 = await ch1Future;

      final ch2Future = ctrl.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == p2.id,
      );
      ctrl.connectMachine(p2, bufferUntilSyncComplete: false);
      final ch2 = await ch2Future;

      // Hold the first store write so ch2's trust approval queues behind it.
      slowStore.holdNextWrite = true;
      final f1 = ctrl.respondToHostKeyChallenge(
        correlationId: p1.id,
        handshakeId: ch1.handshakeId,
        trust: true,
      );
      await slowStore.writeEntered.future;

      final f2 = ctrl.respondToHostKeyChallenge(
        correlationId: p2.id,
        handshakeId: ch2.handshakeId,
        trust: true,
      );
      // Supersede p2 BEFORE the slow store write completes.
      ctrl.disconnectMachine(p2.id);
      slowStore.releaseHeldWrite();
      await Future.wait([f1, f2]);

      expect(await slowStore.getPin(p1.hostPortKey), isNotNull);
      expect(await slowStore.getPin(p2.hostPortKey), isNull);
      await ctrl.dispose();
    });

    test('Round 3 #2: Channel 2 & pane stream fatal malformed JSON before ack settle cleanly once', () async {
      final store = InMemoryKnownHostStore();
      final p1 = _profile();
      await store.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var failGlobalCh2 = true;
      late FakeSshExecChannel globalCh2;
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final req = jsonDecode(line) as Map<String, dynamic>;
            final id = req['id'] as String;
            final method = req['method'] as String;
            final params = req['params'] as Map<String, dynamic>?;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              final subs = params?['subscriptions'] as List<dynamic>?;
              final firstType =
                  (subs?.firstOrNull as Map<String, dynamic>?)?['type']
                      as String?;
              final isPaneStream =
                  firstType != null && !firstType.startsWith('workspace.');
              if (isPaneStream) {
                ch.emitStdout('not-valid-pane-json\n');
                ch.completeRemote();
              } else if (failGlobalCh2) {
                ch.emitStdout('not-valid-json\n');
                ch.completeRemote();
              } else {
                globalCh2 = ch;
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"subscription_started"}}\n',
                );
              }
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });
      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      final errFuture = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            (s.phase == ConnectionPhase.error ||
                s.phase == ConnectionPhase.reconnecting),
      );
      ctrl.connectMachine(p1, bufferUntilSyncComplete: false);
      final errState = await errFuture;
      expect(errState.error?.kind, HerdrTransportErrorKind.invalidFrame);

      // Now allow global Channel 2 to succeed and verify targeted pane stream also settles cleanly once
      // without tearing down Channel 2.
      failGlobalCh2 = false;
      final connFuture = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.retryMachine(p1.id);
      await connFuture;

      final hPane = await ctrl.openPaneSubscription(p1.id, const [
        PaneScrollChangedSubscription(paneId: '%1'),
      ]);
      final paneEvents = await hPane.events.toList();
      final errEvents = paneEvents.whereType<PaneSubscriptionError>().toList();
      expect(errEvents, hasLength(1));
      expect(
        errEvents.single.error,
        isA<HerdrTransportError>().having(
          (e) => e.kind,
          'kind',
          HerdrTransportErrorKind.invalidFrame,
        ),
      );

      // Global Channel 2 must still be connected and delivering events!
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.connected);
      final globalEvFuture = ctrl.events.first;
      globalCh2.emitStdout(
        '{"event":"workspace_focused","data":{"type":"workspace_focused","workspace_id":"w-ok"}}\n',
      );
      final ev = await globalEvFuture;
      expect(
        ev.envelope.data,
        isA<WorkspaceFocusedEvent>().having(
          (e) => e.workspaceId,
          'workspaceId',
          'w-ok',
        ),
      );
      await ctrl.dispose();
    });

    test('Round 3 #3: retained mismatch approval triggers single InvalidateHostKey reconnect and superseded auth does not clear new banner error', () async {
      // (a) Single reconnect on retained mismatch approval
      final storeA = InMemoryKnownHostStore();
      final p1 = _profile();
      await storeA.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var connectCountA = 0;
      final factoryA = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        connectCountA++;
        return _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
          fingerprint: testEd25519Key2Fingerprint,
        );
      });
      final ctrlA = TransportPoolController(
        knownHostStore: storeA,
        gateway: InProcessTransportGateway(clientFactory: factoryA),
      );
      final chMismatchFuture = ctrlA.hostKeyChallenges.first;
      ctrlA.connectMachine(p1, bufferUntilSyncComplete: false);
      final chMismatch = await chMismatchFuture;
      final errMismatchFuture = ctrlA.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.error,
      );
      await ctrlA.respondToHostKeyChallenge(
        correlationId: p1.id,
        handshakeId: chMismatch.handshakeId,
        trust: false,
      );
      await errMismatchFuture;
      final connAfterMismatchFuture = ctrlA.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      await ctrlA.respondToHostKeyChallenge(
        correlationId: p1.id,
        handshakeId: chMismatch.handshakeId,
        trust: true,
      );
      expect((await connAfterMismatchFuture).phase, ConnectionPhase.connected);
      expect(connectCountA, 2);
      await ctrlA.dispose();

      // (b) Superseded attempt #1 completeAuth() arriving after attempt #2 rejected banner does NOT clear attempt #2's authDenied error
      final storeB = InMemoryKnownHostStore();
      await storeB.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var attemptB = 0;
      late FakeSshClient client1;
      final attempt1KeyDone = Completer<void>();
      final attempt2BannerSent = Completer<void>();
      final factoryB = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final seq = ++attemptB;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        if (seq == 1) client1 = c;
        unawaited(
          Future<void>.microtask(() async {
            final ok = await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            );
            if (seq == 1 && !attempt1KeyDone.isCompleted) {
              attempt1KeyDone.complete();
            }
            if (ok && seq == 2) {
              c.triggerBanner('Auth: http://login.tailscale.com/a/bad\n');
              if (!attempt2BannerSent.isCompleted) {
                attempt2BannerSent.complete();
              }
            }
          }),
        );
        return c;
      });
      final ctrlB = TransportPoolController(
        knownHostStore: storeB,
        gateway: InProcessTransportGateway(
          clientFactory: factoryB,
          config: const TransportConfig(
            connectTimeout: Duration(milliseconds: 60),
          ),
        ),
      );
      ctrlB.connectMachine(p1, bufferUntilSyncComplete: false);
      await attempt1KeyDone.future;
      final errBFuture = ctrlB.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.error,
      );
      ctrlB.retryMachine(p1.id);
      await attempt2BannerSent.future;
      // Stale attempt #1 auth completion after attempt #2 already recorded rejected banner:
      client1.completeAuth();
      final errB = await errBFuture;
      expect(errB.error?.kind, HerdrTransportErrorKind.authDenied);
      await ctrlB.dispose();
    });

    test('Round 4: committed replacePin invalidates siblings despite originator disconnect/retry, probe preserved across invalidation, failed forgetPin leaves challenge actionable, and pre-ack size/timer precedence', () async {
      // 1. Committed replacePin invalidates sibling & suppresses stale RespondHostKey
      //    when originator disconnects OR retries mid-write.
      for (final supersedeWithRetry in [false, true]) {
        final slowStore = _QueuedSlowKnownHostStore();
        final p1 = _profile(id: '11111111-1111-4111-8111-111111111111');
        final p2 = _profile(id: '22222222-2222-4222-8222-222222222222');
        await slowStore.trustFirstUse(
          hostPortKey: p1.hostPortKey,
          keyType: 'ssh-ed25519',
          fingerprintSha256: testEd25519Key1Fingerprint,
        );
        var keyForConn = testEd25519Key1Fingerprint;
        final factory1 = FakeSshClientFactory(
          ({
            required host,
            required port,
            required username,
            required tcpTimeout,
            required onVerifyHostKey,
            required onUserauthBanner,
          }) => _autoAcceptHandshake(
            onVerifyHostKey: onVerifyHostKey,
            onUserauthBanner: onUserauthBanner,
            fingerprint: keyForConn,
          ),
        );
        final recordingGw = _RecordingGateway(
          InProcessTransportGateway(clientFactory: factory1),
        );
        final ctrl1 = TransportPoolController(
          knownHostStore: slowStore,
          gateway: recordingGw,
        );
        final p2Connected = ctrl1.stateChanges.firstWhere(
          (s) => s.machineId == p2.id && s.phase == ConnectionPhase.connected,
        );
        ctrl1.connectMachine(p2, bufferUntilSyncComplete: false);
        await p2Connected;

        keyForConn = testEd25519Key2Fingerprint;
        final p1MismatchFuture = ctrl1.hostKeyChallenges.firstWhere(
          (c) => c.correlationId == p1.id && c.isMismatch,
        );
        ctrl1.connectMachine(p1, bufferUntilSyncComplete: false);
        final p1Mismatch = await p1MismatchFuture;

        slowStore.holdNextReplace = true;
        final replaceFuture = ctrl1.respondToHostKeyChallenge(
          correlationId: p1.id,
          handshakeId: p1Mismatch.handshakeId,
          trust: true,
        );
        await slowStore.replaceEntered.future;
        recordingGw.recordedCommands.clear();
        final p1SupersededFuture = ctrl1.stateChanges.firstWhere(
          (s) =>
              s.machineId == p1.id &&
              s.phase ==
                  (supersedeWithRetry
                      ? ConnectionPhase.connecting
                      : ConnectionPhase.disconnected),
        );
        if (supersedeWithRetry) {
          ctrl1.retryMachine(p1.id);
        } else {
          ctrl1.disconnectMachine(p1.id);
        }
        // Prove the actor actually transitioned before replacePin commits.
        await p1SupersededFuture;
        final p2Reconnecting = ctrl1.stateChanges.firstWhere(
          (s) => s.machineId == p2.id && s.phase == ConnectionPhase.connecting,
        );
        slowStore.releaseHeldReplace();
        await replaceFuture;
        expect((await p2Reconnecting).phase, ConnectionPhase.connecting);

        final invalidations = recordingGw.recordedCommands
            .whereType<InvalidateHostKey>()
            .toList();
        expect(invalidations, hasLength(1));
        expect(invalidations.single.hostPortKey, p1.hostPortKey);
        expect(
          invalidations.single.replacementPin?.fingerprintSha256,
          testEd25519Key2Fingerprint,
        );
        final staleReplies = recordingGw.recordedCommands
            .whereType<RespondHostKey>()
            .where(
              (r) =>
                  r.correlationId == p1.id &&
                  r.handshakeId == p1Mismatch.handshakeId,
            );
        expect(staleReplies, isEmpty);
        await ctrl1.dispose();
      }

      final p1 = _profile(id: '11111111-1111-4111-8111-111111111111');
      // 2. Hold probe getPin across same-host invalidation -> probe still completes (not stranded)
      final probeStore = _QueuedSlowKnownHostStore();
      probeStore.holdNextGetPin = true;
      final probeFactory = FakeSshClientFactory(
        ({
          required host,
          required port,
          required username,
          required tcpTimeout,
          required onVerifyHostKey,
          required onUserauthBanner,
        }) => _autoAcceptHandshake(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
          fingerprint: testEd25519Key1Fingerprint,
        ),
      );
      final ctrl2 = TransportPoolController(
        knownHostStore: probeStore,
        gateway: InProcessTransportGateway(clientFactory: probeFactory),
      );
      final probeChFuture = ctrl2.hostKeyChallenges.firstWhere(
        (c) => c.isProbe,
      );
      final probe = ctrl2.startTestConnection(p1);
      await probeStore.getPinEntered.future;
      ctrl2.invalidateHostKey(p1.hostPortKey);
      probeStore.releaseHeldGetPin();
      final probeCh = await probeChFuture;
      await ctrl2.respondToHostKeyChallenge(
        correlationId: probeCh.correlationId,
        handshakeId: probeCh.handshakeId,
        trust: true,
      );
      final probeResult = await probe.future;
      expect(probeResult.protocolVersion, 22);
      await ctrl2.dispose();

      // 3. Failed forgetPin preserves existing machine challenge and leaves write queue healthy
      final failForgetStore = _QueuedSlowKnownHostStore()
        ..throwOnForgetPin = true;
      final ctrl3 = TransportPoolController(
        knownHostStore: failForgetStore,
        gateway: InProcessTransportGateway(clientFactory: probeFactory),
      );
      final ch3Future = ctrl3.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == p1.id,
      );
      ctrl3.connectMachine(p1, bufferUntilSyncComplete: false);
      final ch3 = await ch3Future;
      await expectLater(
        ctrl3.forgetHostKey(p1.hostPortKey),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      final conn3Future = ctrl3.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      await ctrl3.respondToHostKeyChallenge(
        correlationId: p1.id,
        handshakeId: ch3.handshakeId,
        trust: true,
      );
      expect((await conn3Future).phase, ConnectionPhase.connected);
      expect(await failForgetStore.getPin(p1.hostPortKey), isNotNull);
      await ctrl3.dispose();

      // 4. Pre-ack Channel 2 frameTooLarge stays fatal frameTooLarge despite nonzero bridge exit,
      //    and pane stream preAckTimer cannot override raw stdout error or clean EOF while awaiting diagnostics.
      final store4 = InMemoryKnownHostStore();
      await store4.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var failGlobalOversize = true;
      var paneMode = 'rawError';
      late Completer<void> diagnosticsGate;
      final factory4 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final req = jsonDecode(line) as Map<String, dynamic>;
            final id = req['id'] as String;
            final method = req['method'] as String;
            final params = req['params'] as Map<String, dynamic>?;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              final subs = params?['subscriptions'] as List<dynamic>?;
              final firstType =
                  (subs?.firstOrNull as Map<String, dynamic>?)?['type']
                      as String?;
              final isPane =
                  firstType != null && !firstType.startsWith('workspace.');
              if (isPane) {
                if (paneMode == 'rawError') {
                  ch.emitStdoutError(StateError('raw-stdout-boom'));
                } else {
                  ch.closeStdoutOnly();
                }
                // Hold stderr & channel.done under gate so we can assert the
                // pane remains unsettled past preAckTimeout (25ms) and then
                // resolves with the original failure once diagnostics release.
                diagnosticsGate.future.then((_) {
                  ch.completeRemote(exitCode: 0);
                });
              } else if (failGlobalOversize) {
                ch.emitStdoutBytes(
                  Uint8List.fromList(
                    List<int>.filled(maxInboundLineBytes + 5, 0x61),
                  ),
                );
                ch.emitStderr('HERDR_BRIDGE_ERROR:CONNECT_FAILED:/tmp/s\n');
                ch.completeRemote(exitCode: 5);
              } else {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"subscription_started"}}\n',
                );
              }
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });
      final ctrl4 = TransportPoolController(
        knownHostStore: store4,
        gateway: InProcessTransportGateway(
          clientFactory: factory4,
          config: const TransportConfig(
            subscriptionPreAckTimeout: Duration(milliseconds: 25),
          ),
        ),
      );
      final err4Future = ctrl4.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.error,
      );
      ctrl4.connectMachine(p1, bufferUntilSyncComplete: false);
      final err4 = await err4Future;
      expect(err4.error?.kind, HerdrTransportErrorKind.frameTooLarge);

      failGlobalOversize = false;
      final conn4Future = ctrl4.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl4.retryMachine(p1.id);
      await conn4Future;

      // (a) Raw stdout error while diagnostics pending -> stays pending past 25ms, then StateError (not timeout)
      paneMode = 'rawError';
      diagnosticsGate = Completer<void>();
      final hPaneRaw = await ctrl4.openPaneSubscription(p1.id, const [
        PaneScrollChangedSubscription(paneId: '%1'),
      ]);
      final rawEventsList = <PaneSubscriptionEvent>[];
      final rawDone = hPaneRaw.events
          .listen(rawEventsList.add)
          .asFuture<void>();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(rawEventsList, isEmpty);
      diagnosticsGate.complete();
      await rawDone;
      final rawErr = rawEventsList.whereType<PaneSubscriptionError>().single;
      expect(
        rawErr.error,
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'raw-stdout-boom',
        ),
      );

      // (b) Clean stdout EOF while diagnostics pending -> stays pending past 25ms, then unexpectedEof (not timeout)
      paneMode = 'cleanEof';
      diagnosticsGate = Completer<void>();
      final hPaneEof = await ctrl4.openPaneSubscription(p1.id, const [
        PaneScrollChangedSubscription(paneId: '%2'),
      ]);
      final eofEventsList = <PaneSubscriptionEvent>[];
      final eofDone = hPaneEof.events
          .listen(eofEventsList.add)
          .asFuture<void>();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(eofEventsList, isEmpty);
      diagnosticsGate.complete();
      await eofDone;
      final eofErr = eofEventsList.whereType<PaneSubscriptionError>().single;
      expect(
        eofErr.error,
        isA<HerdrTransportError>().having(
          (e) => e.kind,
          'kind',
          HerdrTransportErrorKind.unexpectedEof,
        ),
      );
      await ctrl4.dispose();
    });

    test('TestConnectionActor emits sshHandshake on resumed socket-drop restart', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile();
      await store.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var holdBanner = true;
      late FakeSshClientFactory factory;
      factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (holdBanner) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/probe-drop',
                );
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final authWait = ctrl.authCheckChallenges.first;
      final probe = ctrl.startTestConnection(p);
      await authWait;

      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      factory.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final subStages = <ConnectionSubStage>[];
      final sub = ctrl.probeSubStages.listen((e) {
        if (e.probeId == probe.probeId) subStages.add(e.subStage);
      });
      addTearDown(sub.cancel);

      holdBanner = false;
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      final res = await probe.future;
      expect(res.serverVersion, '0.9.0');
      expect(subStages, contains(ConnectionSubStage.sshHandshake));
    });

    test('Round 3 #1: expired probe authCheck on resumed does not crash isolate or drop sibling', () async {
      var now = DateTime.utc(2026, 11, 24, 12, 0, 0);
      final store = InMemoryKnownHostStore();
      final pConnected = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        host: 'sibling.tail91a.ts.net',
      );
      final pProbe = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        host: 'probe-expire.tail91a.ts.net',
      );
      await store.trustFirstUse(
        hostPortKey: pConnected.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      await store.trustFirstUse(
        hostPortKey: pProbe.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (host == pProbe.host) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/expire-probe',
                );
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(
          clientFactory: factory,
          now: () => now,
        ),
      );
      addTearDown(ctrl.dispose);

      final siblingConn = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == pConnected.id &&
            s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(pConnected, bufferUntilSyncComplete: false);
      await siblingConn;

      final authWait = ctrl.authCheckChallenges.first;
      final probe1 = ctrl.startTestConnection(pProbe);
      final probe2 = ctrl.startTestConnection(pProbe.copyWith(name: 'Second'));
      await authWait;

      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      now = now.add(const Duration(minutes: 6));

      final f1 = expectLater(
        probe1.future,
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.authCheckExpired,
          ),
        ),
      );
      final f2 = expectLater(
        probe2.future,
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.authCheckExpired,
          ),
        ),
      );

      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      await Future.wait([f1, f2]);
      expect(ctrl.isActive, isTrue);
      // Sibling resumes cleanly instead of isolate crashing.
      final siblingResumed = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == pConnected.id &&
            s.phase == ConnectionPhase.connected,
      );
      await siblingResumed;
    });

    test('Round 3 #2 & #3: connect omits intermediate disconnected event and cancelAuthCheck handles superseded handshake', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile(autoConnect: false);
      var holdBanner = true;
      late FakeSshClientFactory factory;
      factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (holdBanner) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/stale-cancel',
                );
              } else {
                // Leave restarted attempt pending in SSH connect/auth until cancelled.
              }
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      // Trust first-use so we proceed straight to AUTH-CHECK, after observing connect states.
      final observedPhases = <ConnectionPhase>[];
      final phaseSub = ctrl.stateChanges
          .where((s) => s.machineId == p.id)
          .listen((s) => observedPhases.add(s.phase));
      addTearDown(phaseSub.cancel);

      final tofuFuture = ctrl.hostKeyChallenges.first;
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      final tofu = await tofuFuture;
      await Future<void>.delayed(Duration.zero);

      // Must start directly with connecting -> awaitingHostKey (no intermediate disconnected).
      expect(observedPhases, [
        ConnectionPhase.connecting,
        ConnectionPhase.awaitingHostKey,
      ]);

      final authWait = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == p.id && s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      await ctrl.respondToHostKeyChallenge(
        correlationId: p.id,
        handshakeId: tofu.handshakeId,
        trust: true,
      );
      final authState = await authWait;
      final retiredHsId = authState.authCheck!.handshakeId;

      // Drop socket in background -> resume restarts fresh handshake (handshakeId incremented).
      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      factory.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      holdBanner = false;
      final restartedConnecting = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p.id && s.phase == ConnectionPhase.connecting,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      await restartedConnecting;

      // Cancel using the RETIRED handshakeId from stale UI snapshot -> cancels restarted attempt.
      final cancelledDisconnected = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == p.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      ctrl.cancelAuthCheck(correlationId: p.id, handshakeId: retiredHsId);
      final afterCancel = await cancelledDisconnected;
      expect(afterCancel.intent, ConnectionIntent.userDisconnected);
    });

    test('Round 4 #1 & #6: stale cancelAuthCheck ignores newer connected session and restarted probe rechecks known_hosts', () async {
      final store = InMemoryKnownHostStore();
      final p = _profile(autoConnect: false);
      var attempt = 0;
      late FakeSshClientFactory factory;
      factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        attempt++;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (attempt == 1) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/stale-session',
                );
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });

      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      // Saved machine goes through TOFU -> AUTH-CHECK -> socket drop -> replacement connected.
      final tofuFuture = ctrl.hostKeyChallenges.first;
      ctrl.connectMachine(p, bufferUntilSyncComplete: false);
      final tofu = await tofuFuture;
      final authWait = ctrl.stateChanges.firstWhere(
        (s) =>
            s.machineId == p.id && s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      await ctrl.respondToHostKeyChallenge(
        correlationId: p.id,
        handshakeId: tofu.handshakeId,
        trust: true,
      );
      final authState = await authWait;
      final retiredHsId = authState.authCheck!.handshakeId;

      ctrl.setAppLifecycle(TransportAppLifecycle.paused);
      factory.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final connectedFuture = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.setAppLifecycle(TransportAppLifecycle.resumed);
      await connectedFuture;

      // Now stale cancelAuthCheck using retiredHsId MUST NOT disconnect connected session!
      ctrl.cancelAuthCheck(correlationId: p.id, handshakeId: retiredHsId);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.stateFor(p.id).phase, ConnectionPhase.connected);

      // Part 2 (#6): Restarted probe rechecks known_hosts and fails closed if locked on resume!
      final probeStore = _QueuedSlowKnownHostStore();
      await probeStore.trustFirstUse(
        hostPortKey: p.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var probeAttempt = 0;
      late FakeSshClientFactory probeFactory;
      probeFactory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        probeAttempt++;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (probeAttempt == 1) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/probe-kh-lock',
                );
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });
      final ctrlProbe = TransportPoolController(
        knownHostStore: probeStore,
        gateway: InProcessTransportGateway(clientFactory: probeFactory),
      );
      addTearDown(ctrlProbe.dispose);

      final probeAuth = ctrlProbe.authCheckChallenges.first;
      final probeHandle = ctrlProbe.startTestConnection(p);
      await probeAuth;

      ctrlProbe.setAppLifecycle(TransportAppLifecycle.paused);
      probeFactory.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      probeStore.throwLockedOnGetPin = true;
      final expectErr = expectLater(
        probeHandle.future,
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.storageUnavailable,
          ),
        ),
      );
      ctrlProbe.setAppLifecycle(TransportAppLifecycle.resumed);
      await expectErr;
    });

    test('Round 5 #2, #4 & #6: cancelAuthCheck stops reconnecting backoff, diagnostic ping timeout keeps SSH alive, and probe pinStatus updates after pin removal', () async {
      // 1 (#2): Retryable Channel 2 failure during AUTH-CHECK-VERIFYING -> reconnecting -> cancelAuthCheck stops actor cleanly.
      final store1 = InMemoryKnownHostStore();
      final p1 = _profile(autoConnect: false);
      await store1.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      late FakeSshClientFactory f1;
      f1 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              // Drop Channel 2 with unexpected EOF to force retryable reconnecting backoff.
              ch.close();
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.triggerBanner(
                'Visit https://login.tailscale.com/a/reconn-cancel',
              );
            }
          }),
        );
        return c;
      });
      final ctrl1 = TransportPoolController(
        knownHostStore: store1,
        gateway: InProcessTransportGateway(
          clientFactory: f1,
          config: const TransportConfig(
            maxBackoff: Duration(milliseconds: 80),
            backoffJitterFraction: 0.0,
          ),
        ),
      );
      addTearDown(ctrl1.dispose);

      final authWait = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl1.connectMachine(p1, bufferUntilSyncComplete: false);
      final authState = await authWait;
      final hsId = authState.authCheck!.handshakeId;

      final reconnWait = ctrl1.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.reconnecting,
      );
      ctrl1.resumeAuthCheck(correlationId: p1.id, handshakeId: hsId);
      f1.clients.last.completeAuth();
      await reconnWait;

      final discWait = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      ctrl1.cancelAuthCheck(correlationId: p1.id, handshakeId: hsId);
      await discWait;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(ctrl1.stateFor(p1.id).phase, ConnectionPhase.disconnected);

      // 2 (#4): Diagnostic Ping Now timeout with suppressCoupledRecoveryOnStalledOpen keeps SSH connected.
      final store2 = InMemoryKnownHostStore();
      await store2.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var stallNextPingOpen = false;
      final f2 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        var execIdx = 0;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecuteAsync = (cmd) async {
          execIdx++;
          if (stallNextPingOpen && execIdx > 2) {
            return Completer<HerdrSshExecChannel>().future;
          }
          final ch = FakeSshExecChannel(command: cmd);
          c.openedChannels.add(ch);
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            }
          };
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });
      final ctrl2 = TransportPoolController(
        knownHostStore: store2,
        gateway: InProcessTransportGateway(clientFactory: f2),
      );
      addTearDown(ctrl2.dispose);
      final conn2 = ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl2.connectMachine(p1, bufferUntilSyncComplete: false);
      await conn2;

      stallNextPingOpen = true;
      // Fire 7 sequential stalled Ping Now calls (> maxConcurrentRpcs=6) and prove slots release on timeout.
      for (var i = 0; i < 7; i++) {
        await expectLater(
          ctrl2.sendRpc(
            p1.id,
            HerdrRequest.ping(id: 'diag-ping-$i'),
            timeout: const Duration(milliseconds: 25),
            suppressCoupledRecoveryOnStalledOpen: true,
          ),
          throwsA(
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              HerdrTransportErrorKind.timeout,
            ),
          ),
        );
      }
      stallNextPingOpen = false;
      final okAfter = await ctrl2.sendRpc(
        p1.id,
        HerdrRequest.ping(id: 'diag-ping-ok'),
      );
      expect(okAfter.result['type'], 'pong');
      expect(ctrl2.stateFor(p1.id).phase, ConnectionPhase.connected);
      expect(ctrl2.stateFor(p1.id).activeRpcCount, 0);

      // Deferred teardownActiveWithoutReconnect stays disconnected across AppLifecycleState.resumed until recovery.
      ctrl2.updateMachineProfile(
        p1.copyWith(username: 'deferred-bob'),
        reconnectIfActive: false,
        teardownActiveWithoutReconnect: true,
      );
      await ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.disconnected,
      );
      ctrl2.setAppLifecycle(TransportAppLifecycle.paused);
      ctrl2.setAppLifecycle(TransportAppLifecycle.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl2.stateFor(p1.id).phase, ConnectionPhase.disconnected);

      // Recovery reconnects with updated profile.
      final reconn2 = ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl2.updateMachineProfile(
        p1.copyWith(username: 'deferred-bob'),
        reconnectIfActive: true,
      );
      await reconn2;

      // 3 (#6): Staged TOFU -> later attempt matches persisted pin -> final attempt sees pin removed -> still reports stagedFirstUse.
      final store3 = InMemoryKnownHostStore();
      var attempt3 = 0;
      late FakeSshClientFactory f3;
      f3 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        attempt3++;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (attempt3 < 3) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/forget-probe-$attempt3',
                );
              } else {
                c.completeAuth();
              }
            }
          }),
        );
        return c;
      });
      final ctrl3 = TransportPoolController(
        knownHostStore: store3,
        gateway: InProcessTransportGateway(clientFactory: f3),
      );
      addTearDown(ctrl3.dispose);

      final chWait = ctrl3.hostKeyChallenges.first;
      final probe3 = ctrl3.startTestConnection(p1);
      final ch3 = await chWait;
      final authWait1 = ctrl3.authCheckChallenges.first;
      await ctrl3.respondToHostKeyChallenge(
        correlationId: probe3.probeId,
        handshakeId: ch3.handshakeId,
        trust: true,
      );
      await authWait1;

      // Persist pin meanwhile so attempt 2 sees `allow` (_pinStatus = matched).
      await store3.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      ctrl3.setAppLifecycle(TransportAppLifecycle.paused);
      f3.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final authWait2 = ctrl3.authCheckChallenges.first;
      ctrl3.setAppLifecycle(TransportAppLifecycle.resumed);
      await authWait2;

      // Forget pin before attempt 3 -> cached approval accepts WITHOUT leaving pinStatus at matched!
      await store3.forgetPin(p1.hostPortKey);
      ctrl3.setAppLifecycle(TransportAppLifecycle.paused);
      f3.clients.last.dropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      ctrl3.setAppLifecycle(TransportAppLifecycle.resumed);

      final res3 = await probe3.future;
      expect(res3.pinStatus, TestConnectionPinStatus.stagedFirstUse);
    });

    test('Round 7 #1 & #2: pause/resume during auth backoff preserves cancel, and stalled RPC teardown clears queued mutations with isOutcomeUnknown=false', () async {
      // 1 (#1): Retryable Channel 2 failure -> reconnecting -> paused -> resumed (connecting) -> cancelAuthCheck stops actor!
      final store1 = InMemoryKnownHostStore();
      final p1 = _profile(autoConnect: false);
      await store1.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var attempt1 = 0;
      late FakeSshClientFactory f1;
      f1 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        attempt1++;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.close();
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (attempt1 == 1) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/pause-reconn-cancel',
                );
              }
              // Attempt 2 waits in SSH auth until cancelled.
            }
          }),
        );
        return c;
      });
      final ctrl1 = TransportPoolController(
        knownHostStore: store1,
        gateway: InProcessTransportGateway(clientFactory: f1),
      );
      addTearDown(ctrl1.dispose);

      final authWait = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl1.connectMachine(p1, bufferUntilSyncComplete: false);
      final authState = await authWait;
      final hsId = authState.authCheck!.handshakeId;

      final reconnWait = ctrl1.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.reconnecting,
      );
      ctrl1.resumeAuthCheck(correlationId: p1.id, handshakeId: hsId);
      f1.clients.last.completeAuth();
      await reconnWait;

      // Pause then resume while in reconnecting backoff -> actor starts attempt 2 connecting.
      ctrl1.setAppLifecycle(TransportAppLifecycle.paused);
      final connecting2 = ctrl1.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connecting,
      );
      ctrl1.setAppLifecycle(TransportAppLifecycle.resumed);
      await connecting2;

      final discWait = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      ctrl1.cancelAuthCheck(correlationId: p1.id, handshakeId: hsId);
      await discWait;

      // 2 (#2): Stalled slot #1 timeout tears down BEFORE pumping queued mutating RPC so mutation isOutcomeUnknown == false.
      final store2 = InMemoryKnownHostStore();
      await store2.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var stallRpcPool = false;
      final f2 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        var execIdx = 0;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecuteAsync = (cmd) async {
          execIdx++;
          if (stallRpcPool && execIdx > 2) {
            return Completer<HerdrSshExecChannel>().future;
          }
          final ch = FakeSshExecChannel(command: cmd);
          c.openedChannels.add(ch);
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            }
          };
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });
      final ctrl2 = TransportPoolController(
        knownHostStore: store2,
        gateway: InProcessTransportGateway(clientFactory: f2),
      );
      addTearDown(ctrl2.dispose);
      final conn2 = ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl2.connectMachine(p1, bufferUntilSyncComplete: false);
      await conn2;

      stallRpcPool = true;
      // Fill all 6 RPC slots with stalled ordinary opens (short timeout on slot #1, longer on others),
      // then queue a 7th mutating RPC.
      final slotFutures = <Future<void>>[
        expectLater(
          ctrl2.sendRpc(
            p1.id,
            HerdrRequest(id: 'slot-0', method: 'session.list'),
            timeout: const Duration(milliseconds: 25),
          ),
          throwsA(isA<HerdrTransportError>()),
        ),
        for (var i = 1; i < 6; i++)
          expectLater(
            ctrl2.sendRpc(
              p1.id,
              HerdrRequest(id: 'slot-$i', method: 'session.list'),
              timeout: const Duration(seconds: 5),
            ),
            throwsA(isA<HerdrTransportError>()),
          ),
      ];
      final queuedMutationFuture = expectLater(
        ctrl2.sendRpc(
          p1.id,
          HerdrRequest(
            id: 'queued-mut',
            method: 'session.send_text',
            params: const {'session': 's', 'text': 'hi'},
          ),
          timeout: const Duration(seconds: 5),
        ),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.disconnectedInFlight,
              )
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isFalse),
        ),
      );

      await Future.wait([...slotFutures, queuedMutationFuture]);
    });

    test('Round 8 #3 & #4: double pause during auth check connecting preserves cancel, and stalled Ping Now bounds slots without extra opens', () async {
      // 1 (#3): Retryable Channel 2 failure -> reconnecting -> pause/resume -> connecting -> 2nd pause keeps cancel active.
      final store1 = InMemoryKnownHostStore();
      final p1 = _profile(autoConnect: false);
      await store1.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var attempt1 = 0;
      late FakeSshClientFactory f1;
      f1 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        attempt1++;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecute = (ch) {
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.close();
            }
          };
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              if (attempt1 == 1) {
                c.triggerBanner(
                  'Visit https://login.tailscale.com/a/double-pause-cancel',
                );
              }
              // Attempts 2+ wait in SSH auth until lifecycle pause/cancel.
            }
          }),
        );
        return c;
      });
      final ctrl1 = TransportPoolController(
        knownHostStore: store1,
        gateway: InProcessTransportGateway(clientFactory: f1),
      );
      addTearDown(ctrl1.dispose);

      final authWait = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.awaitingAuthCheck,
      );
      ctrl1.connectMachine(p1, bufferUntilSyncComplete: false);
      final authState = await authWait;
      final hsId = authState.authCheck!.handshakeId;

      final reconn1 = ctrl1.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.reconnecting,
      );
      ctrl1.resumeAuthCheck(correlationId: p1.id, handshakeId: hsId);
      f1.clients.last.completeAuth();
      await reconn1;

      // First pause/resume starts attempt 2 connecting.
      ctrl1.setAppLifecycle(TransportAppLifecycle.paused);
      final connecting2 = ctrl1.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connecting,
      );
      ctrl1.setAppLifecycle(TransportAppLifecycle.resumed);
      await connecting2;

      // Second pause while connecting MUST transition to reconnecting (never disconnected)
      // and preserve cancelAuthCheck across the subsequent resumed connecting phase.
      final reconn2 = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.reconnecting &&
            s.subStage == ConnectionSubStage.sshHandshake,
      );
      ctrl1.setAppLifecycle(TransportAppLifecycle.paused);
      await reconn2;
      expect(ctrl1.stateFor(p1.id).phase, ConnectionPhase.reconnecting);

      final connecting3 = ctrl1.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connecting,
      );
      ctrl1.setAppLifecycle(TransportAppLifecycle.resumed);
      await connecting3;

      final discWait = ctrl1.stateChanges.firstWhere(
        (s) =>
            s.machineId == p1.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      ctrl1.cancelAuthCheck(correlationId: p1.id, handshakeId: hsId);
      await discWait;

      // 2 (#4): Stalled Ping Now keeps 1 slot reserved cleanly, fast-fails repeat Ping Now
      // without opening extra SSH channels, and leaves the remaining 5 slots usable.
      final store2 = InMemoryKnownHostStore();
      await store2.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var execIdx = 0;
      var stallFirstPing = false;
      final heldOrdinaryReplies = <void Function()>[];
      final f2 = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecuteAsync = (cmd) async {
          execIdx++;
          if (stallFirstPing && execIdx == 3) {
            return Completer<HerdrSshExecChannel>().future;
          }
          final ch = FakeSshExecChannel(command: cmd);
          c.openedChannels.add(ch);
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final method = map['method'] as String;
            final id = map['id'] as String;
            if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'workspace.list') {
              heldOrdinaryReplies.add(() {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"workspaces","workspaces":[]}}\n',
                );
                ch.completeRemote();
              });
            }
          };
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });
      final ctrl2 = TransportPoolController(
        knownHostStore: store2,
        gateway: InProcessTransportGateway(clientFactory: f2),
      );
      addTearDown(ctrl2.dispose);
      final conn2 = ctrl2.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl2.connectMachine(p1, bufferUntilSyncComplete: false);
      await conn2;

      stallFirstPing = true;
      await expectLater(
        ctrl2.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-stall-0'),
          timeout: const Duration(milliseconds: 25),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(execIdx, 3);
      stallFirstPing = false;

      // Repeat Ping Now attempts fast-fail without calling client.execute again.
      for (var i = 1; i <= 6; i++) {
        await expectLater(
          ctrl2.sendRpc(
            p1.id,
            HerdrRequest.ping(id: 'ping-fast-fail-$i'),
            timeout: const Duration(seconds: 5),
            suppressCoupledRecoveryOnStalledOpen: true,
          ),
          throwsA(
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              HerdrTransportErrorKind.timeout,
            ),
          ),
        );
      }
      expect(execIdx, 3);

      // Send 6 concurrent workspace.list RPCs while slot 1 stays reserved by the stalled open:
      // only 5 open (3 + 5 = 8) and the 6th queues (queuedRpcCount == 1), proving slot bound <= 6.
      final listFutures = <Future<HerdrSuccessResponse>>[
        for (var i = 0; i < 6; i++)
          ctrl2.sendRpc(
            p1.id,
            HerdrRequest(id: 'ws-$i', method: 'workspace.list'),
            timeout: const Duration(seconds: 5),
          ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(execIdx, 8);
      expect(ctrl2.stateFor(p1.id).queuedRpcCount, 1);

      while (heldOrdinaryReplies.isNotEmpty) {
        final completeBatch = List<void Function()>.of(heldOrdinaryReplies);
        heldOrdinaryReplies.clear();
        for (final fn in completeBatch) {
          fn();
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final listResults = await Future.wait(listFutures);
      expect(listResults.length, 6);
      expect(execIdx, 9);
      expect(ctrl2.stateFor(p1.id).queuedRpcCount, 0);
      expect(ctrl2.stateFor(p1.id).phase, ConnectionPhase.connected);
    });

    test('Round 9: opened RPC timeouts bound live channels, recover wedged remote closes, and track overlapping stalled Ping Now by identity', () async {
      final store = InMemoryKnownHostStore();
      final p1 = _profile(autoConnect: false);
      await store.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      var hangOpenedChannels = false;
      var clientCount = 0;
      var nextPingStallOnce = false;
      Completer<HerdrSshExecChannel>? fastPingGate;
      final hungChannels = <FakeSshExecChannel>[];
      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        clientCount++;
        final c = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        c.onExecuteAsync = (cmd) async {
          if (nextPingStallOnce) {
            nextPingStallOnce = false;
            return Completer<HerdrSshExecChannel>().future;
          }
          if (fastPingGate != null) {
            final gate = fastPingGate!;
            fastPingGate = null;
            return gate.future;
          }
          final ch = FakeSshExecChannel(
            command: cmd,
            closeRemoteOnLocalClose: !hangOpenedChannels,
          );
          c.openedChannels.add(ch);
          if (hangOpenedChannels) {
            hungChannels.add(ch);
          } else {
            ch.onStdinLine = (line) {
              final map = jsonDecode(line) as Map<String, dynamic>;
              final method = map['method'] as String;
              final id = map['id'] as String;
              if (method == 'events.subscribe') {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"subscription_started"}}\n',
                );
              } else if (method == 'ping') {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
                );
                ch.completeRemote();
              } else if (method == 'workspace.list') {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"workspaces","workspaces":[]}}\n',
                );
                ch.completeRemote();
              }
            };
          }
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await c.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              c.completeAuth();
            }
          }),
        );
        return c;
      });
      addTearDown(() {
        for (final ch in hungChannels) {
          ch.completeRemote();
        }
      });
      final ctrl = TransportPoolController(
        knownHostStore: store,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      addTearDown(ctrl.dispose);

      final connected = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p1, bufferUntilSyncComplete: false);
      await connected;
      expect(clientCount, 1);

      // 1) Open 6 concurrent channels that stay open briefly after local EOF on timeout.
      hangOpenedChannels = true;
      final sixTimeouts = <Future<void>>[
        for (var i = 0; i < 6; i++)
          expectLater(
            ctrl.sendRpc(
              p1.id,
              HerdrRequest(id: 'async-close-$i', method: 'workspace.list'),
              timeout: const Duration(milliseconds: 25),
            ),
            throwsA(
              isA<HerdrTransportError>().having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.timeout,
              ),
            ),
          ),
      ];
      await Future.wait(sixTimeouts);
      expect(hungChannels.length, 6);

      // While remote channel.done is still pending, 7th RPC queues (never exceeding 6 live channels).
      hangOpenedChannels = false;
      final seventhFuture = ctrl.sendRpc(
        p1.id,
        HerdrRequest(id: 'queued-7th', method: 'workspace.list'),
        timeout: const Duration(seconds: 5),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.stateFor(p1.id).queuedRpcCount, 1);

      // Once the 6 channels finish remote close within grace, 7th succeeds on the SAME SSH client.
      for (final ch in hungChannels) {
        ch.completeRemote();
      }
      hungChannels.clear();
      final seventhOk = await seventhFuture;
      expect(seventhOk.result['type'], 'workspaces');
      expect(clientCount, 1);
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.connected);

      // 2) Overlapping Ping Now: A stalls in execute(), B starts BEFORE A times out,
      //    B later completes -> B must NOT clear A's stalled guard!
      nextPingStallOnce = true;
      final pingAFuture = expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-overlap-a'),
          timeout: const Duration(milliseconds: 25),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      final pingBGate = Completer<HerdrSshExecChannel>();
      fastPingGate = pingBGate;
      final pingBFuture = ctrl.sendRpc(
        p1.id,
        HerdrRequest.ping(id: 'ping-overlap-b'),
        timeout: const Duration(seconds: 5),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      await pingAFuture;
      // Now complete B's channel open & ping reply AFTER A has already timed out.
      final pingBCh = FakeSshExecChannel(command: 'bridge');
      pingBCh.onStdinLine = (line) {
        final map = jsonDecode(line) as Map<String, dynamic>;
        final id = map['id'] as String;
        pingBCh.emitStdout(
          '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
        );
        pingBCh.completeRemote();
      };
      pingBGate.complete(pingBCh);
      final pingBRes = await pingBFuture;
      expect(pingBRes.result['type'], 'pong');

      // C must STILL fast-fail because A's stalled execute() guard remains active!
      final execCountBeforeC = factory.clients.last.openedChannels.length;
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-overlap-c'),
          timeout: const Duration(seconds: 5),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(factory.clients.last.openedChannels.length, execCountBeforeC);

      // 3) Truly wedged opened channel (stdout/done refuses to close past 250ms grace)
      //    triggers coupled recovery onto a clean SSH session so slots never stay deadlocked.
      hangOpenedChannels = true;
      final reconnWait = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.reconnecting,
      );
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest(id: 'wedged-forever', method: 'workspace.list'),
          timeout: const Duration(milliseconds: 25),
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      await reconnWait;
      hangOpenedChannels = false;
      final reconnectedWait = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      await reconnectedWait;
      expect(clientCount, 2);
      final okAfterReconn = await ctrl.sendRpc(
        p1.id,
        HerdrRequest(id: 'post-recovery', method: 'workspace.list'),
        timeout: const Duration(seconds: 5),
      );
      expect(okAfterReconn.result['type'], 'workspaces');

      // 4) Opened Ping Now channel wedged past 250ms keeps SSH/Channel 2 alive (§7.4)
      //    and holds guard/slot until the opened channel finishes closing.
      hangOpenedChannels = true;
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-opened-stuck'),
          timeout: const Duration(milliseconds: 25),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      final openCountWhilePingStuck =
          factory.clients.last.openedChannels.length;
      // Immediate retry (even inside 250ms close grace) MUST fast-fail without opening a second channel.
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-fast-fail-immediate'),
          timeout: const Duration(seconds: 5),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(
        factory.clients.last.openedChannels.length,
        openCountWhilePingStuck,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(clientCount, 2);
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.connected);
      final stuckPingCh = hungChannels.removeLast();
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-fast-fail-stuck'),
          timeout: const Duration(seconds: 5),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(
        factory.clients.last.openedChannels.length,
        openCountWhilePingStuck,
      );
      hangOpenedChannels = false;
      stuckPingCh.completeRemote();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final pongAfterClose = await ctrl.sendRpc(
        p1.id,
        HerdrRequest.ping(id: 'ping-after-stuck-close'),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      expect(pongAfterClose.result['type'], 'pong');

      // 5) Stalled Ping Now execute() that opens late AFTER timeout keeps slot/guard
      //    until lateChannel.done settles, then releases cleanly.
      final latePingGate = Completer<HerdrSshExecChannel>();
      fastPingGate = latePingGate;
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-late-open'),
          timeout: const Duration(milliseconds: 25),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      final lateCh = FakeSshExecChannel(
        command: 'bridge',
        closeRemoteOnLocalClose: false,
      );
      latePingGate.complete(lateCh);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // lateCh.done is still open -> repeat Ping Now still fast-fails.
      await expectLater(
        ctrl.sendRpc(
          p1.id,
          HerdrRequest.ping(id: 'ping-while-late-open'),
          timeout: const Duration(seconds: 5),
          suppressCoupledRecoveryOnStalledOpen: true,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      lateCh.completeRemote();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final pongAfterLate = await ctrl.sendRpc(
        p1.id,
        HerdrRequest.ping(id: 'ping-after-late-done'),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      expect(pongAfterLate.result['type'], 'pong');
    });

    test('NAV-P1: maxPassiveRpcs=5 cap reserves 6th slot for Ping Now, per-category stalled guards do not cross-block, fetchSessionSnapshot parse errors, and expectedConnectionGeneration', () async {
      final kh = InMemoryKnownHostStore();
      final p1 = _profile();
      await kh.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final passiveExecuteGates = <Completer<HerdrSshExecChannel>>[];
      var stallSnapshotOnce = false;
      var returnMalformedSnapshot = false;

      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        late FakeSshClient client;
        client = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        client.onExecuteAsync = (cmd) async {
          final ch = FakeSshExecChannel(command: cmd);
          client.openedChannels.add(ch);
          var responded = false;
          ch.onStdinLine = (line) {
            if (responded) return;
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              responded = true;
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              responded = true;
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (method == 'pane.read') {
              if (passiveExecuteGates.isNotEmpty) {
                return;
              }
              responded = true;
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pane_read","read":{"pane_id":"p1","workspace_id":"w1","tab_id":"t1","source":"recent_unwrapped","format":"text","text":"ok","revision":1,"truncated":false}}}\n',
              );
              ch.completeRemote();
            } else if (method == 'session.snapshot') {
              responded = true;
              if (returnMalformedSnapshot) {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"session_snapshot","snapshot":{"bad":true}}}\n',
                );
              } else {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"session_snapshot","snapshot":{"version":"0.9.0","protocol":22,"workspaces":[],"tabs":[],"panes":[],"layouts":[],"agents":[]}}}\n',
                );
              }
              ch.completeRemote();
            }
          };

          // For stalled passive test, check when gates are queued:
          if (stallSnapshotOnce) {
            stallSnapshotOnce = false;
            return Completer<HerdrSshExecChannel>().future;
          }
          if (passiveExecuteGates.isNotEmpty) {
            final gate = passiveExecuteGates.removeAt(0);
            return gate.future;
          }
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await client.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              client.completeAuth();
            }
          }),
        );
        return client;
      });

      final gw = InProcessTransportGateway(clientFactory: factory);
      final ctrl = TransportPoolController(knownHostStore: kh, gateway: gw);
      addTearDown(ctrl.dispose);

      final connectedFuture = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p1);
      final connected = await connectedFuture;
      expect(connected.connectionGeneration, 1);

      // 1) PaneSubscriptionHandle & events carry connectionGeneration; mismatched expectedConnectionGeneration rejects cleanly
      //    and leaves existing acknowledged streams intact!
      final activeHandle = await ctrl.openPaneSubscription(p1.id, const [
        PaneScrollChangedSubscription(paneId: 'p0'),
      ], expectedConnectionGeneration: 1);
      final activeEvents = <PaneSubscriptionEvent>[];
      final activeSub = activeHandle.events.listen(activeEvents.add);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await expectLater(
        () => ctrl.openPaneSubscription(
          p1.id,
          const [PaneScrollChangedSubscription(paneId: 'p1')],
          replacesGeneration: activeHandle.streamGeneration,
          expectedConnectionGeneration: 99,
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.disconnectedInFlight,
          ),
        ),
      );
      expect(activeEvents.whereType<PaneSubscriptionStarted>(), hasLength(1));
      expect(activeEvents.whereType<PaneSubscriptionClosed>(), isEmpty);
      final activeCloseFuture = activeHandle.events.firstWhere(
        (e) => e is PaneSubscriptionClosed,
      );
      activeHandle.close();
      await activeCloseFuture;
      await activeSub.cancel();

      final handle = await ctrl.openPaneSubscription(p1.id, const [
        PaneScrollChangedSubscription(paneId: 'p1'),
      ], expectedConnectionGeneration: 1);
      expect(handle.connectionGeneration, 1);
      final started = await handle.events.first;
      expect(started, isA<PaneSubscriptionStarted>());
      expect(started.connectionGeneration, 1);
      final closedFuture = handle.events.firstWhere(
        (e) => e is PaneSubscriptionClosed,
      );
      handle.close();
      final closedEvt = await closedFuture;
      expect(closedEvt.connectionGeneration, 1);

      // 2) fetchSessionSnapshot decodes inside isolate & maps FormatException -> SessionSnapshotParseError
      returnMalformedSnapshot = true;
      await expectLater(
        () => ctrl.fetchSessionSnapshot(p1.id),
        throwsA(isA<SessionSnapshotParseError>()),
      );
      returnMalformedSnapshot = false;
      final goodSnap = await ctrl.fetchSessionSnapshot(p1.id);
      expect(goodSnap.protocol, 22);

      // 3) Saturate all 5 passive slots with stalled-open passive RPCs;
      //    6th passive RPC queues, while Ping Now keeps its reserved 6th slot
      //    and SSH/Channel 2 stay alive!
      final createdGates = <Completer<HerdrSshExecChannel>>[];
      for (var i = 0; i < 5; i++) {
        final gate = Completer<HerdrSshExecChannel>();
        passiveExecuteGates.add(gate);
        createdGates.add(gate);
      }
      final passiveExpectations = <Future<void>>[
        for (var i = 0; i < 5; i++)
          expectLater(
            ctrl.sendRpc(
              p1.id,
              HerdrRequest(
                id: 'pr-$i',
                method: 'pane.read',
                params: {'pane_id': 'p-$i'},
              ),
              timeout: const Duration(milliseconds: 30),
              suppressCoupledRecoveryOnStalledOpen: true,
            ),
            throwsA(
              isA<HerdrTransportError>().having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.timeout,
              ),
            ),
          ),
      ];
      // 6th passive RPC must queue (does not take the 6th reserved interactive slot!)
      final sixthPassiveFuture = ctrl.sendRpc(
        p1.id,
        HerdrRequest(
          id: 'pr-6',
          method: 'pane.read',
          params: const {'pane_id': 'p-6'},
        ),
        timeout: const Duration(seconds: 5),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      var sixthSettled = false;
      unawaited(
        sixthPassiveFuture.then(
          (_) => sixthSettled = true,
          onError: (_) => sixthSettled = true,
        ),
      );
      await Future.wait(passiveExpectations);
      expect(sixthSettled, isFalse);

      // Ping Now MUST succeed on the reserved 6th slot & SSH stays connected!
      final pingOk = await ctrl.sendRpc(
        p1.id,
        HerdrRequest.ping(id: 'ping-reserved-6'),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      expect(pingOk.result['type'], 'pong');
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.connected);

      // Complete the 5 stalled passive gates -> queued 6th passive RPC drains & succeeds!
      for (final gate in createdGates) {
        final lateCh = FakeSshExecChannel(command: 'bridge');
        gate.complete(lateCh);
      }
      final sixthResult = await sixthPassiveFuture;
      expect(sixthResult.result['type'], 'pane_read');

      // 4) Per-category stalled guard isolation: stalled session.snapshot blocks repeat session.snapshot
      //    without opening a new SSH channel, while pane.read & Ping Now still succeed!
      final genBeforeSnapshotTimeout = ctrl
          .stateFor(p1.id)
          .connectionGeneration;
      stallSnapshotOnce = true;
      await expectLater(
        () => ctrl.fetchSessionSnapshot(
          p1.id,
          timeout: const Duration(milliseconds: 30),
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.connected);
      expect(
        ctrl.stateFor(p1.id).connectionGeneration,
        genBeforeSnapshotTimeout,
      );
      final channelCountWhileSnapshotStalled =
          factory.clients.last.openedChannels.length;
      await expectLater(
        () => ctrl.fetchSessionSnapshot(
          p1.id,
          timeout: const Duration(seconds: 5),
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(
        factory.clients.last.openedChannels.length,
        channelCountWhileSnapshotStalled,
      );
      final paneReadWhileSnapshotStalled = await ctrl.sendRpc(
        p1.id,
        HerdrRequest(
          id: 'pr-while-snap-stalled',
          method: 'pane.read',
          params: const {'pane_id': 'p1'},
        ),
        isPassiveNav: true,
      );
      expect(paneReadWhileSnapshotStalled.result['type'], 'pane_read');
      final pingWhileSnapshotStalled = await ctrl.sendRpc(
        p1.id,
        HerdrRequest.ping(id: 'ping-while-snapshot-stalled'),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      expect(pingWhileSnapshotStalled.result['type'], 'pong');
    });

    test('NAV-P4: readPaneOutput decodes PaneReadResult in isolate, surfaces PreviewParseError and HerdrRpcError, and isolates per-pane stalled guards', () async {
      final kh = InMemoryKnownHostStore();
      final p1 = _profile();
      await kh.trustFirstUse(
        hostPortKey: p1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      var returnMalformedRead = false;
      var returnNotFound = false;
      var stallPane1Once = false;
      final recordedReadParams = <Map<String, dynamic>>[];

      final factory = FakeSshClientFactory(({
        required host,
        required port,
        required username,
        required tcpTimeout,
        required onVerifyHostKey,
        required onUserauthBanner,
      }) async {
        late FakeSshClient client;
        client = FakeSshClient(
          onVerifyHostKey: onVerifyHostKey,
          onUserauthBanner: onUserauthBanner,
        );
        client.onExecuteAsync = (cmd) async {
          if (stallPane1Once) {
            stallPane1Once = false;
            return Completer<HerdrSshExecChannel>().future;
          }
          final ch = FakeSshExecChannel(command: cmd);
          client.openedChannels.add(ch);
          ch.onStdinLine = (line) {
            final map = jsonDecode(line) as Map<String, dynamic>;
            final id = map['id'] as String;
            final method = map['method'] as String;
            if (method == 'ping') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
              );
              ch.completeRemote();
            } else if (method == 'events.subscribe') {
              ch.emitStdout(
                '{"id":"$id","result":{"type":"subscription_started"}}\n',
              );
            } else if (method == 'pane.read') {
              final params = (map['params'] as Map).cast<String, dynamic>();
              recordedReadParams.add(params);
              if (returnMalformedRead) {
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"pane_read","read":{"bad":true}}}\n',
                );
              } else if (returnNotFound) {
                ch.emitStdout(
                  '{"id":"$id","error":{"code":"pane_not_found","message":"Pane closed"}}\n',
                );
              } else {
                final paneId = params['pane_id'] as String;
                ch.emitStdout(
                  '{"id":"$id","result":{"type":"pane_read","read":{"pane_id":"$paneId","workspace_id":"w1","tab_id":"t1","source":"recent_unwrapped","format":"text","text":"line 1\\nline 2","revision":42,"truncated":false}}}\n',
                );
              }
              ch.completeRemote();
            }
          };
          return ch;
        };
        unawaited(
          Future<void>.microtask(() async {
            if (await client.triggerHostKey(
              'ssh-ed25519',
              testEd25519Key1Fingerprint,
            )) {
              client.completeAuth();
            }
          }),
        );
        return client;
      });

      final gw = InProcessTransportGateway(clientFactory: factory);
      final ctrl = TransportPoolController(knownHostStore: kh, gateway: gw);
      addTearDown(ctrl.dispose);

      final connectedFuture = ctrl.stateChanges.firstWhere(
        (s) => s.machineId == p1.id && s.phase == ConnectionPhase.connected,
      );
      ctrl.connectMachine(p1);
      await connectedFuture;

      // 1) Happy typed decode with the explicit NAV preview depth.
      final read = await ctrl.readPaneOutput(
        p1.id,
        paneId: 'pane-1',
        lines: 20,
      );
      expect(read.paneId, 'pane-1');
      expect(read.text, 'line 1\nline 2');
      expect(read.revision, 42);
      expect(recordedReadParams.single, {
        'pane_id': 'pane-1',
        'source': 'recent_unwrapped',
        'format': 'text',
        'lines': 20,
        'strip_ansi': true,
      });

      await ctrl.readPaneOutput(p1.id, paneId: 'pane-1');
      expect(recordedReadParams.last, isNot(contains('lines')));

      // 2) Malformed payload -> PreviewParseError
      returnMalformedRead = true;
      await expectLater(
        () => ctrl.readPaneOutput(p1.id, paneId: 'pane-1'),
        throwsA(isA<PreviewParseError>()),
      );
      returnMalformedRead = false;

      // 3) Server RPC error -> HerdrRpcError(pane_not_found)
      returnNotFound = true;
      await expectLater(
        () => ctrl.readPaneOutput(p1.id, paneId: 'pane-1'),
        throwsA(
          isA<HerdrRpcError>().having((e) => e.code, 'code', 'pane_not_found'),
        ),
      );
      returnNotFound = false;

      // 4) Stalled pane-1 open blocks repeat pane-1 without tearing down SSH,
      //    while pane-2 readPaneOutput still succeeds!
      final genBefore = ctrl.stateFor(p1.id).connectionGeneration;
      stallPane1Once = true;
      await expectLater(
        () => ctrl.readPaneOutput(
          p1.id,
          paneId: 'pane-1',
          timeout: const Duration(milliseconds: 30),
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.timeout,
          ),
        ),
      );
      expect(ctrl.stateFor(p1.id).phase, ConnectionPhase.connected);
      expect(ctrl.stateFor(p1.id).connectionGeneration, genBefore);

      final pane2Read = await ctrl.readPaneOutput(p1.id, paneId: 'pane-2');
      expect(pane2Read.paneId, 'pane-2');
    });
  });
}

final class _QueuedSlowKnownHostStore implements KnownHostStore {
  final InMemoryKnownHostStore _inner = InMemoryKnownHostStore();
  bool holdNextWrite = false;
  bool holdNextReplace = false;
  bool holdNextGetPin = false;
  bool throwLockedOnGetPin = false;
  bool throwOnForgetPin = false;
  final Completer<void> writeEntered = Completer<void>();
  final Completer<void> replaceEntered = Completer<void>();
  final Completer<void> getPinEntered = Completer<void>();
  Completer<void>? _gate;
  Completer<void>? _replaceGate;
  Completer<void>? _getPinGate;

  void releaseHeldWrite() {
    _gate?.complete();
    _gate = null;
  }

  void releaseHeldReplace() {
    _replaceGate?.complete();
    _replaceGate = null;
  }

  void releaseHeldGetPin() {
    _getPinGate?.complete();
    _getPinGate = null;
  }

  @override
  Future<bool> forgetPin(String hostPortKey) async {
    if (throwOnForgetPin) {
      throw const KnownHostStoreUnavailableException('locked');
    }
    return _inner.forgetPin(hostPortKey);
  }

  @override
  Future<KnownHostPin?> getPin(String hostPortKey) async {
    if (throwLockedOnGetPin) {
      throw const KnownHostStoreUnavailableException('locked');
    }
    if (holdNextGetPin) {
      holdNextGetPin = false;
      _getPinGate = Completer<void>();
      if (!getPinEntered.isCompleted) getPinEntered.complete();
      await _getPinGate!.future;
    }
    return _inner.getPin(hostPortKey);
  }

  @override
  Future<List<KnownHostPin>> listPins() => _inner.listPins();

  @override
  Future<KnownHostPin> replacePin({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    required int expectedPinVersion,
    required String expectedFingerprintSha256,
    DateTime? trustedAt,
  }) async {
    if (holdNextReplace) {
      holdNextReplace = false;
      _replaceGate = Completer<void>();
      if (!replaceEntered.isCompleted) replaceEntered.complete();
      await _replaceGate!.future;
    }
    return _inner.replacePin(
      hostPortKey: hostPortKey,
      keyType: keyType,
      fingerprintSha256: fingerprintSha256,
      expectedPinVersion: expectedPinVersion,
      expectedFingerprintSha256: expectedFingerprintSha256,
      trustedAt: trustedAt,
    );
  }

  @override
  Future<KnownHostPin> trustFirstUse({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    DateTime? trustedAt,
  }) async {
    if (holdNextWrite) {
      holdNextWrite = false;
      _gate = Completer<void>();
      if (!writeEntered.isCompleted) writeEntered.complete();
      await _gate!.future;
    }
    return _inner.trustFirstUse(
      hostPortKey: hostPortKey,
      keyType: keyType,
      fingerprintSha256: fingerprintSha256,
      trustedAt: trustedAt,
    );
  }
}

final class _FailingGateway implements TransportIsolateGateway {
  final StreamController<TransportEvent> _events =
      StreamController<TransportEvent>.broadcast();
  bool _terminated = false;

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  bool get isTerminated => _terminated;

  void triggerCrash(String message) {
    _terminated = true;
    _events.addError(StateError(message));
  }

  void emitFakeConnected(String machineId) {
    _events.add(
      ConnectionStateChanged(
        MachineTransportState(
          machineId: machineId,
          phase: ConnectionPhase.connected,
          lastConnectedAt: DateTime.utc(2026, 11, 24),
        ),
      ),
    );
  }

  @override
  void send(TransportCommand command) {
    if (command is ConnectMachine) {
      _events.add(
        ConnectionStateChanged(
          MachineTransportState(
            machineId: command.profile.id,
            phase: ConnectionPhase.connecting,
          ),
        ),
      );
    }
  }

  @override
  Future<void> dispose() async {
    await _events.close();
  }
}

final class _RecordingGateway implements TransportIsolateGateway {
  _RecordingGateway(this._inner);

  final TransportIsolateGateway _inner;
  final List<TransportCommand> recordedCommands = [];

  @override
  Stream<TransportEvent> get events => _inner.events;

  @override
  bool get isTerminated => _inner.isTerminated;

  @override
  void send(TransportCommand command) {
    recordedCommands.add(command);
    _inner.send(command);
  }

  @override
  Future<void> dispose() => _inner.dispose();
}
