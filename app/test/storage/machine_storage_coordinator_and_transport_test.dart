import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import '../support/fake_ssh_client.dart';
import '../support/mock_ssh_server.dart';

final class _DelayedTraceKvStore implements SecureKeyValueStore {
  final Map<String, String> _entries = <String, String>{};
  final List<String> trace = <String>[];

  @override
  Future<String?> read(String key) async {
    trace.add('read:$key');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return _entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    trace.add('write:$key');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    trace.add('delete:$key');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _entries.remove(key);
  }
}

final class _GatedKvStore implements SecureKeyValueStore {
  _GatedKvStore({
    required this.inner,
    required this.onWrite,
  });

  final SecureKeyValueStore inner;
  final void Function(String key) onWrite;

  @override
  Future<String?> read(String key) => inner.read(key);

  @override
  Future<void> write(String key, String value) {
    onWrite(key);
    return inner.write(key, value);
  }

  @override
  Future<void> delete(String key) => inner.delete(key);
}

MachineProfile _profile({
  String id = '11111111-1111-4111-8111-111111111111',
  String name = 'MacBook',
  String host = 'mac.tail1234.ts.net',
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

FakeSshClientFactory _scriptedFactory({
  String Function(String host)? fingerprintForHost,
  void Function(FakeSshClient client, String host)? onClientCreated,
}) {
  return FakeSshClientFactory(({
    required host,
    required port,
    required username,
    required tcpTimeout,
    required onVerifyHostKey,
    required onUserauthBanner,
  }) async {
    final client = FakeSshClient(
      onVerifyHostKey: onVerifyHostKey,
      onUserauthBanner: onUserauthBanner,
    );
    onClientCreated?.call(client, host);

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
            '{"id":"$id","result":{"type":"pong","version":"0.9.0","protocol":22}}\n',
          );
          ch.completeRemote(exitCode: 0);
        } else if (method == 'events.subscribe') {
          ch.emitStdout(
            '{"id":"$id","result":{"type":"subscription_started"}}\n',
          );
        }
      };
    };

    final fp = fingerprintForHost?.call(host) ?? testEd25519Key1Fingerprint;
    unawaited(
      Future<void>.microtask(() async {
        final ok = await client.triggerHostKey('ssh-ed25519', fp);
        if (ok) {
          client.completeAuth();
        }
      }),
    );
    return client;
  });
}

void main() {
  group('TransportPoolController + Secure repositories wiring', () {
    test('persists TOFU trust, updates lastConnectedAt preserving quarantined, and reconnects silently after cold restart', () async {
      final kv = InMemorySecureKeyValueStore({
        machinesStorageKey: jsonEncode({
          'schemaVersion': 1,
          'machines': <Object?>[],
          'quarantined': <Object?>[
            {'corrupt': 'legacy-entry'},
          ],
        }),
      });
      final machineRepo = SecureMachineRepository(store: kv);
      final khRepo = SecureKnownHostRepository(store: kv);

      final p = _profile();
      await machineRepo.save(p);

      final factory = _scriptedFactory();
      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(clientFactory: factory),
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );

      final challengeFuture = pool.hostKeyChallenges.first;
      final connectedFuture = pool.stateChanges.firstWhere(
        (s) => s.machineId == p.id && s.phase == ConnectionPhase.connected,
      );

      pool.connectMachine(p, bufferUntilSyncComplete: false);
      final challenge = await challengeFuture;
      expect(challenge.isMismatch, isFalse);

      await pool.respondToHostKeyChallenge(
        correlationId: p.id,
        handshakeId: challenge.handshakeId,
        trust: true,
      );
      final connectedState = await connectedFuture;
      await pool.flushPendingStorageWrites();

      final persistedPin = await khRepo.getPin(p.hostPortKey);
      expect(persistedPin, isNotNull);
      expect(persistedPin!.version, 1);
      expect(persistedPin.fingerprintSha256, testEd25519Key1Fingerprint);

      final loadAfterConnect = await coordinator.loadAll();
      expect(loadAfterConnect.machines.status, MachineStoreStatus.partialError);
      expect(loadAfterConnect.machines.quarantined, [
        {'corrupt': 'legacy-entry'},
      ]);
      expect(
        loadAfterConnect.machines.machines.single.lastConnectedAt,
        connectedState.lastConnectedAt,
      );

      await pool.dispose();

      // Cold restart: new repository & pool instances reading same KV store.
      final machineRepo2 = SecureMachineRepository(store: kv);
      final khRepo2 = SecureKnownHostRepository(store: kv);
      final pool2 = TransportPoolController(
        knownHostStore: khRepo2,
        machineRepository: machineRepo2,
        gateway: InProcessTransportGateway(clientFactory: _scriptedFactory()),
      );
      addTearDown(pool2.dispose);

      var sawChallenge = false;
      final sub = pool2.hostKeyChallenges.listen((_) => sawChallenge = true);
      addTearDown(sub.cancel);

      final connected2 = pool2.stateChanges.firstWhere(
        (s) => s.machineId == p.id && s.phase == ConnectionPhase.connected,
      );
      pool2.connectAutoMachines(
        await machineRepo2.listMachines(),
        bufferUntilSyncComplete: false,
      );
      await connected2;
      expect(sawChallenge, isFalse);
    });

    test('fails closed on per-record quarantine and whole-blob corrupt/locked known_hosts', () async {
      final goodMachine = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Good',
        host: 'good.ts.net',
      );
      final badMachine = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Bad',
        host: 'bad.ts.net',
      );
      final goodPin = KnownHostPin(
        hostPortKey: goodMachine.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
        version: 1,
        trustedAt: DateTime.utc(2026, 11, 22),
      );

      final kv = InMemorySecureKeyValueStore({
        knownHostsStorageKey: jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 3,
          'pins': [
            goodPin.toJson(),
            {
              'hostPortKey': badMachine.hostPortKey,
              'keyType': 'ssh-ed25519',
              'fingerprintSha256': 'corrupt-fp',
              'version': 2,
              'trustedAt': '2026-11-22T00:00:00.000Z',
            },
          ],
        }),
      });
      final machineRepo = SecureMachineRepository(store: kv);
      await machineRepo.save(goodMachine);
      await machineRepo.save(badMachine);
      final khRepo = SecureKnownHostRepository(store: kv);

      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(clientFactory: _scriptedFactory()),
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );
      addTearDown(pool.dispose);

      final goodConnected = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == goodMachine.id &&
            s.phase == ConnectionPhase.connected,
      );
      final badFailed = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == badMachine.id && s.phase == ConnectionPhase.error,
      );

      pool.connectMachine(goodMachine, bufferUntilSyncComplete: false);
      pool.connectMachine(badMachine, bufferUntilSyncComplete: false);

      await goodConnected;
      final badErrState = await badFailed;
      expect(
        badErrState.error?.kind,
        HerdrTransportErrorKind.knownHostStoreCorrupt,
      );
      expect(badErrState.error?.isRetryable, isFalse);

      // Clear corrupt pin -> disconnects badMachine, then retry allows TOFU.
      final badDiscFuture = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == badMachine.id &&
            s.phase == ConnectionPhase.disconnected,
      );
      expect(
        await coordinator.clearCorruptPin(badMachine.hostPortKey),
        isTrue,
      );
      await badDiscFuture;
      final badChallengeFuture = pool.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == badMachine.id,
      );
      pool.retryMachine(badMachine.id, profile: badMachine);
      final badChallenge = await badChallengeFuture;
      expect(badChallenge.isMismatch, isFalse);

      // Simulate -25308 transient lock on known_hosts: third host must fail closed
      // with storageUnavailable (never TOFU-FIRST-USE).
      final third = _profile(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'Third',
        host: 'third.ts.net',
      );
      kv.simulatedKeyReadErrors[knownHostsStorageKey] = PlatformException(
        code: 'Unexpected security result code',
        message: 'Code: -25308',
        details: -25308,
      );
      final thirdLocked = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == third.id &&
            s.error?.kind == HerdrTransportErrorKind.storageUnavailable,
      );
      pool.connectMachine(third, bufferUntilSyncComplete: false);
      final thirdState = await thirdLocked;
      expect(thirdState.error?.isRetryable, isTrue);
      expect(thirdState.phase, isNot(ConnectionPhase.awaitingHostKey));
    });
  });

  group('Shared-pin revocation, conditional cleanup & staged TOFU on Save', () {
    test('deleteMachine preserves pin when sibling shares host:port, deletes pin when last profile removed, and forgetHostKey disconnects all with userDisconnected', () async {
      final kv = InMemorySecureKeyValueStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final khRepo = SecureKnownHostRepository(store: kv);

      final m1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Mac Primary',
        host: 'shared.ts.net',
      );
      final m2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Mac Secondary',
        host: 'shared.ts.net',
      );
      await machineRepo.save(m1);
      await machineRepo.save(m2);
      await khRepo.trustFirstUse(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(clientFactory: _scriptedFactory()),
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );
      addTearDown(pool.dispose);

      final m1Connected = pool.stateChanges.firstWhere(
        (s) => s.machineId == m1.id && s.phase == ConnectionPhase.connected,
      );
      final m2Connected = pool.stateChanges.firstWhere(
        (s) => s.machineId == m2.id && s.phase == ConnectionPhase.connected,
      );
      pool.connectAutoMachines([m1, m2], bufferUntilSyncComplete: false);
      await Future.wait([m1Connected, m2Connected]);

      // Delete M1 while M2 shares shared.ts.net:22 -> pin kept, M2 stays connected.
      final del1 = await coordinator.deleteMachine(m1.id);
      expect(del1.deleted?.id, m1.id);
      expect(del1.deletedHostPin, isFalse);
      expect(await khRepo.getPin(m2.hostPortKey), isNotNull);
      expect(pool.stateFor(m2.id).phase, ConnectionPhase.connected);

      // Re-add M1 and connect both, then forgetHostKey -> disconnects both with userDisconnected.
      final m1Reconnected = pool.stateChanges.firstWhere(
        (s) => s.machineId == m1.id && s.phase == ConnectionPhase.connected,
      );
      await coordinator.saveMachine(m1, bufferUntilSyncComplete: false);
      await m1Reconnected;

      final m1Disc = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == m1.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      final m2Disc = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == m2.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      expect(await coordinator.forgetHostKey(m1.hostPortKey), isTrue);
      await Future.wait([m1Disc, m2Disc]);
      expect(await khRepo.getPin(m1.hostPortKey), isNull);

      // Re-trust, then delete both M1 and M2 -> pin deleted only after last profile deleted.
      await khRepo.trustFirstUse(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      await coordinator.deleteMachine(m1.id);
      expect(await khRepo.getPin(m2.hostPortKey), isNotNull);
      final del2 = await coordinator.deleteMachine(m2.id);
      expect(del2.deletedHostPin, isTrue);
      expect(await khRepo.getPin(m2.hostPortKey), isNull);
    });

    test('host edit in saveMachine conditionally cleans old pin and reconnects active machine to new host without losing intent', () async {
      final kv = InMemorySecureKeyValueStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final khRepo = SecureKnownHostRepository(store: kv);

      final m1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Mac',
        host: 'old.ts.net',
      );
      await khRepo.trustFirstUse(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      await khRepo.trustFirstUse(
        hostPortKey: 'new.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
      );

      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(
          clientFactory: _scriptedFactory(
            fingerprintForHost: (host) => host == 'new.ts.net'
                ? testEd25519Key2Fingerprint
                : testEd25519Key1Fingerprint,
          ),
        ),
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );
      addTearDown(pool.dispose);

      // Save M1 & wait for connected on old.ts.net.
      final connectedOld = pool.stateChanges.firstWhere(
        (s) => s.machineId == m1.id && s.phase == ConnectionPhase.connected,
      );
      await coordinator.saveMachine(m1, bufferUntilSyncComplete: false);
      await connectedOld;

      // Edit M1 host from old.ts.net -> new.ts.net.
      // Old pin must be deleted, and M1 must reconnect to new.ts.net (NOT marked userDisconnected!).
      final connectedNew = pool.stateChanges
          .where((s) => s.machineId == m1.id)
          .skipWhile((s) => s.phase == ConnectionPhase.connected)
          .firstWhere((s) => s.phase == ConnectionPhase.connected);

      final edited = m1.copyWith(host: 'new.ts.net');
      final editRes = await coordinator.saveMachine(
        edited,
        bufferUntilSyncComplete: false,
      );
      expect(editRes.deletedPreviousHostPin, isTrue);
      expect(await khRepo.getPin('old.ts.net:22'), isNull);
      await connectedNew;
      expect(pool.stateFor(m1.id).intent, ConnectionIntent.auto);

      // Editing a userDisconnected machine updates profile without auto-connecting.
      pool.disconnectMachine(m1.id);
      await pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == m1.id &&
            s.phase == ConnectionPhase.disconnected &&
            s.intent == ConnectionIntent.userDisconnected,
      );
      await coordinator.saveMachine(
        edited.copyWith(username: 'bob'),
        bufferUntilSyncComplete: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pool.stateFor(m1.id).phase, ConnectionPhase.disconnected);
      expect(pool.stateFor(m1.id).intent, ConnectionIntent.userDisconnected);
    });

    test('TestConnection stages first-use & replacement in memory and persists/invalidates siblings only on saveMachine', () async {
      final kv = InMemorySecureKeyValueStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final khRepo = SecureKnownHostRepository(store: kv);

      // 1. Staged first-use via TestConnection on unsaved profile.
      var serverFp = testEd25519Key1Fingerprint;
      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(
          clientFactory: _scriptedFactory(
            fingerprintForHost: (_) => serverFp,
          ),
        ),
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );
      addTearDown(pool.dispose);

      final draft = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Draft',
        host: 'staged.ts.net',
      );
      final challenge1Future = pool.hostKeyChallenges.first;
      final handle1 = pool.startTestConnection(draft);
      final ch1 = await challenge1Future;
      expect(ch1.isProbe, isTrue);
      expect(ch1.isMismatch, isFalse);

      await pool.respondToHostKeyChallenge(
        correlationId: ch1.correlationId,
        handshakeId: ch1.handshakeId,
        trust: true,
      );
      final probeRes1 = await handle1.future;
      expect(probeRes1.pinStatus, TestConnectionPinStatus.stagedFirstUse);
      // Probe MUST NOT persist to known_hosts until Save!
      expect(await khRepo.getPin(draft.hostPortKey), isNull);

      final connectedDraft = pool.stateChanges.firstWhere(
        (s) => s.machineId == draft.id && s.phase == ConnectionPhase.connected,
      );
      final save1 = await coordinator.saveMachine(
        draft,
        stagedTestResult: probeRes1,
        bufferUntilSyncComplete: false,
      );
      expect(save1.persistedStagedPin?.version, 1);
      expect(await khRepo.getPin(draft.hostPortKey), save1.persistedStagedPin);
      await connectedDraft;

      // 2. Sibling M2 shares staged.ts.net:22 and is connected with key 1.
      final sibling = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Sibling',
        host: 'staged.ts.net',
      );
      final siblingConnected = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == sibling.id && s.phase == ConnectionPhase.connected,
      );
      await coordinator.saveMachine(sibling, bufferUntilSyncComplete: false);
      await siblingConnected;

      // Host key rotates to key 2; TestConnection on draft2 stages replacement
      // without disturbing live sibling until Save!
      serverFp = testEd25519Key2Fingerprint;
      final draft2 = _profile(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'Draft 2',
        host: 'staged.ts.net',
        autoConnect: false,
      );
      final challenge2Future = pool.hostKeyChallenges.first;
      final handle2 = pool.startTestConnection(draft2);
      final ch2 = await challenge2Future;
      expect(ch2.isProbe, isTrue);
      expect(ch2.isMismatch, isTrue);

      await pool.respondToHostKeyChallenge(
        correlationId: ch2.correlationId,
        handshakeId: ch2.handshakeId,
        trust: true,
      );
      final probeRes2 = await handle2.future;
      expect(probeRes2.pinStatus, TestConnectionPinStatus.stagedReplacement);
      expect(probeRes2.stagedExpectedPinVersion, 1);
      // Pin on disk and live sibling must remain untouched until Save.
      expect((await khRepo.getPin(draft2.hostPortKey))?.version, 1);
      expect(pool.stateFor(sibling.id).phase, ConnectionPhase.connected);

      // Watch sibling invalidate & reconnect with key 2 on Save!
      final siblingReconnected = pool.stateChanges
          .where((s) => s.machineId == sibling.id)
          .skipWhile((s) => s.phase == ConnectionPhase.connected)
          .firstWhere((s) => s.phase == ConnectionPhase.connected);

      final save2 = await coordinator.saveMachine(
        draft2,
        stagedTestResult: probeRes2,
        bufferUntilSyncComplete: false,
      );
      expect(save2.persistedStagedPin?.version, 2);
      expect(
        save2.persistedStagedPin?.fingerprintSha256,
        testEd25519Key2Fingerprint,
      );
      await siblingReconnected;

      // 3. Staged replacement with stale version (pin forgotten concurrently)
      // saves profile WITHOUT overwriting a newly trusted key (§5).
      await coordinator.forgetHostKey(draft2.hostPortKey);
      final concurrentPin = await khRepo.trustFirstUse(
        hostPortKey: draft2.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      expect(concurrentPin.version, 3);

      final draft3 = _profile(
        id: '44444444-4444-4444-8444-444444444444',
        name: 'Draft 3',
        host: 'staged.ts.net',
        autoConnect: false,
      );
      final save3 = await coordinator.saveMachine(
        draft3,
        stagedTestResult: probeRes2,
        bufferUntilSyncComplete: false,
      );
      expect(save3.persistedStagedPin, isNull);
      expect(await khRepo.getPin(draft3.hostPortKey), concurrentPin);
    });

    test('cross-store coordinatorLock & shared pool.storeLock serialize delayed deleteMachine/saveMachine and TOFU trust writes without interleaving', () async {
      final kv = _DelayedTraceKvStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final khRepo = SecureKnownHostRepository(store: kv);
      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(clientFactory: _scriptedFactory()),
      );
      addTearDown(pool.dispose);
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );

      final m1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'M1',
        host: 'race.ts.net',
        autoConnect: false,
      );
      final m2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'M2',
        host: 'race.ts.net',
        autoConnect: false,
      );

      await coordinator.saveMachine(m1);
      await khRepo.trustFirstUse(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      // Verify deleteMachine(m1) and saveMachine(m2) sharing host:port do NOT
      // interleave their machines and known_hosts I/O across await points.
      kv.trace.clear();
      final probeForM2 = TestConnectionResult(
        probeId: 'probe-1',
        handshakeId: 1,
        serverVersion: '0.9.0',
        protocolVersion: 22,
        capabilities: null,
        pingRtt: const Duration(milliseconds: 5),
        bridgeTool: BridgeTool.python3,
        resolvedSocketPath: '/tmp/herdr.sock',
        hostPortKey: m2.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
        pinStatus: TestConnectionPinStatus.stagedFirstUse,
      );

      await Future.wait([
        coordinator.deleteMachine(m1.id),
        coordinator.saveMachine(m2, stagedTestResult: probeForM2),
      ]);

      // deleteMachine completes its full machines + known_hosts cycle before
      // saveMachine begins reading machines, so the last write to known_hosts
      // is saveMachine's trustFirstUse (never clobbered by deleteMachine!).
      final deleteKnownWriteIdx = kv.trace.indexOf('write:$knownHostsStorageKey');
      final saveMachineWriteIdx = kv.trace.lastIndexOf('write:$machinesStorageKey');
      final saveKnownWriteIdx = kv.trace.lastIndexOf('write:$knownHostsStorageKey');
      expect(deleteKnownWriteIdx, greaterThanOrEqualTo(0));
      expect(saveMachineWriteIdx, greaterThan(deleteKnownWriteIdx));
      expect(saveKnownWriteIdx, greaterThan(saveMachineWriteIdx));

      final finalMachines = await machineRepo.listMachines();
      expect(finalMachines.map((m) => m.id), [m2.id]);
      final finalPin = await khRepo.getPin(m2.hostPortKey);
      expect(finalPin, isNotNull);
      expect(finalPin!.fingerprintSha256, testEd25519Key1Fingerprint);

      // Also verify pool.respondToHostKeyChallenge shares pool.storeLock with
      // coordinator.deleteMachine so trustFirstUse and conditional cleanup
      // execute strictly in sequence.
      final m3 = _profile(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'M3',
        host: 'poolrace.ts.net',
        autoConnect: false,
      );
      await coordinator.saveMachine(m3);
      final chFuture = pool.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == m3.id,
      );
      pool.connectMachine(m3, bufferUntilSyncComplete: false);
      final ch = await chFuture;

      kv.trace.clear();
      await Future.wait([
        pool.respondToHostKeyChallenge(
          correlationId: m3.id,
          handshakeId: ch.handshakeId,
          trust: true,
        ),
        coordinator.deleteMachine(m2.id),
      ]);
      // Pool trustFirstUse finishes writing known_hosts before coordinator.deleteMachine
      // starts reading machines.
      final trustWriteIdx = kv.trace.indexOf('write:$knownHostsStorageKey');
      final delM2ReadIdx = kv.trace.indexOf('read:$machinesStorageKey');
      expect(trustWriteIdx, greaterThanOrEqualTo(0));
      expect(delM2ReadIdx, greaterThan(trustWriteIdx));
    });

    test('coordinator rolls back machines when known_hosts write fails during saveMachine or deleteMachine', () async {
      final kv = InMemorySecureKeyValueStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final khRepo = SecureKnownHostRepository(store: kv);
      final pool = TransportPoolController(
        knownHostStore: khRepo,
        machineRepository: machineRepo,
        gateway: InProcessTransportGateway(clientFactory: _scriptedFactory()),
      );
      addTearDown(pool.dispose);
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: khRepo,
        transportPool: pool,
      );

      final existing = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Existing',
        host: 'old.ts.net',
        autoConnect: false,
      );
      await coordinator.saveMachine(existing);
      final oldPin = await khRepo.trustFirstUse(
        hostPortKey: existing.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      // 1. Fail known_hosts write during saveMachine(edit host -> new.ts.net)
      // after load() passes -> machines must roll back to `existing`.
      kv.simulatedKeyWriteErrors[knownHostsStorageKey] = PlatformException(
        code: 'Unexpected security result code',
        details: -25308,
      );
      await expectLater(
        () => coordinator.saveMachine(existing.copyWith(host: 'new.ts.net')),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      expect(await machineRepo.listMachines(), [existing]);
      expect(await khRepo.getPin(existing.hostPortKey), oldPin);

      // 2. Fail known_hosts write during saveMachine(new machine with stagedFirstUse)
      // -> new machine must be rolled back (not left in machines!).
      final draft = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Draft',
        host: 'draft.ts.net',
        autoConnect: true,
      );
      final stagedProbe = TestConnectionResult(
        probeId: 'probe-rb',
        handshakeId: 1,
        serverVersion: '0.9.0',
        protocolVersion: 22,
        capabilities: null,
        pingRtt: const Duration(milliseconds: 5),
        bridgeTool: BridgeTool.python3,
        resolvedSocketPath: '/tmp/herdr.sock',
        hostPortKey: draft.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
        pinStatus: TestConnectionPinStatus.stagedFirstUse,
      );
      await expectLater(
        () => coordinator.saveMachine(draft, stagedTestResult: stagedProbe),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      expect(await machineRepo.listMachines(), [existing]);
      expect(pool.states.containsKey(draft.id), isFalse);

      // 3. Fail known_hosts write during deleteMachine -> `existing` must be rolled back.
      await expectLater(
        () => coordinator.deleteMachine(existing.id),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      expect(await machineRepo.listMachines(), [existing]);

      // 4. Edit host A -> B with stagedReplacement on B succeeds, then forgetPin(A)
      // fails -> machines rolls back to A AND live sibling on B still receives
      // InvalidateHostKey(B, replacementPin) per §5!
      kv.simulatedKeyWriteErrors.remove(knownHostsStorageKey);
      var bFingerprint = testEd25519Key1Fingerprint;
      // Wrapper store that fails ONLY on the 2nd write to knownHostsStorageKey
      // (after replacePin(B) commits, during forgetPin(A)).
      var failOnSecondKhWrite = false;
      var khWrites = 0;
      final kvSplit = InMemorySecureKeyValueStore();
      final gatedStore = _GatedKvStore(
        inner: kvSplit,
        onWrite: (key) {
          if (failOnSecondKhWrite && key == knownHostsStorageKey) {
            khWrites++;
            if (khWrites == 2) {
              throw PlatformException(
                code: 'Unexpected security result code',
                details: -25308,
              );
            }
          }
        },
      );
      final mRepoSplit = SecureMachineRepository(store: gatedStore);
      final khRepoSplit = SecureKnownHostRepository(store: gatedStore);
      final poolSplit = TransportPoolController(
        knownHostStore: khRepoSplit,
        machineRepository: mRepoSplit,
        gateway: InProcessTransportGateway(
          clientFactory: _scriptedFactory(
            fingerprintForHost: (_) => bFingerprint,
          ),
        ),
      );
      addTearDown(poolSplit.dispose);
      final gatedCoordinator = MachineStorageCoordinator(
        machineRepository: mRepoSplit,
        knownHostRepository: khRepoSplit,
        transportPool: poolSplit,
      );

      final hostAMachine = _profile(
        id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        name: 'A',
        host: 'a.ts.net',
        autoConnect: false,
      );
      final hostBSibling = _profile(
        id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        name: 'B Sibling',
        host: 'b.ts.net',
        autoConnect: true,
      );
      await gatedCoordinator.saveMachine(hostAMachine);
      await khRepoSplit.trustFirstUse(
        hostPortKey: hostAMachine.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      await khRepoSplit.trustFirstUse(
        hostPortKey: hostBSibling.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final bConnected = poolSplit.stateChanges.firstWhere(
        (s) =>
            s.machineId == hostBSibling.id &&
            s.phase == ConnectionPhase.connected,
      );
      poolSplit.connectMachine(hostBSibling, bufferUntilSyncComplete: false);
      await bConnected;

      // Rotate key on B and stage replacement.
      bFingerprint = testEd25519Key2Fingerprint;
      final stagedReplaceB = TestConnectionResult(
        probeId: 'probe-replace-b',
        handshakeId: 1,
        serverVersion: '0.9.0',
        protocolVersion: 22,
        capabilities: null,
        pingRtt: const Duration(milliseconds: 5),
        bridgeTool: BridgeTool.python3,
        resolvedSocketPath: '/tmp/herdr.sock',
        hostPortKey: hostBSibling.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
        pinStatus: TestConnectionPinStatus.stagedReplacement,
        stagedExpectedPinVersion: 2,
        stagedExpectedFingerprintSha256: testEd25519Key1Fingerprint,
      );

      final bReconnected = poolSplit.stateChanges
          .where((s) => s.machineId == hostBSibling.id)
          .skipWhile((s) => s.phase == ConnectionPhase.connected)
          .firstWhere((s) => s.phase == ConnectionPhase.connected);

      failOnSecondKhWrite = true;
      await expectLater(
        () => gatedCoordinator.saveMachine(
          hostAMachine.copyWith(host: 'b.ts.net'),
          stagedTestResult: stagedReplaceB,
        ),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );

      // Profile A rolled back to a.ts.net, B's replacement pin is persisted,
      // AND sibling on B invalidated & reconnected with key 2!
      final restoredA = await mRepoSplit.getMachine(hostAMachine.id);
      expect(restoredA?.host, 'a.ts.net');
      expect(
        (await khRepoSplit.getPin(hostBSibling.hostPortKey))?.fingerprintSha256,
        testEd25519Key2Fingerprint,
      );
      await bReconnected.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw TimeoutException(
          'Expected sibling on B to receive InvalidateHostKey and reconnect',
        ),
      );
    });

    test('TransportPoolController respondToHostKeyChallenge surfaces storageUnavailable & knownHostStoreCorrupt on trust/replace write failure', () async {
      final kv = InMemorySecureKeyValueStore();
      final khRepo = SecureKnownHostRepository(store: kv);
      final pool = TransportPoolController(
        knownHostStore: khRepo,
        gateway: InProcessTransportGateway(clientFactory: _scriptedFactory()),
      );
      addTearDown(pool.dispose);

      // 1. First-use trustFirstUse write locked -> reconnecting(storageUnavailable)
      final m1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        host: 'locktrust.ts.net',
      );
      final ch1Future = pool.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == m1.id && !c.isMismatch,
      );
      pool.connectMachine(m1, bufferUntilSyncComplete: false);
      final ch1 = await ch1Future;

      kv.simulatedKeyWriteErrors[knownHostsStorageKey] = PlatformException(
        code: 'Unexpected security result code',
        details: -25308,
      );
      final lockedStateFuture = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == m1.id &&
            s.phase == ConnectionPhase.reconnecting &&
            s.error?.kind == HerdrTransportErrorKind.storageUnavailable,
      );
      await pool.respondToHostKeyChallenge(
        correlationId: m1.id,
        handshakeId: ch1.handshakeId,
        trust: true,
      );
      await lockedStateFuture;
      pool.disconnectMachine(m1.id);

      // 2. Mismatch replacePin write crypto-corrupt -> error(knownHostStoreCorrupt)
      kv.simulatedKeyWriteErrors.remove(knownHostsStorageKey);
      final m2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        host: 'corruptreplace.ts.net',
      );
      await khRepo.trustFirstUse(
        hostPortKey: m2.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
      );
      final mismatchFuture = pool.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == m2.id && c.isMismatch,
      );
      pool.connectMachine(m2, bufferUntilSyncComplete: false);
      final mismatch = await mismatchFuture;

      kv.simulatedKeyWriteErrors[knownHostsStorageKey] = PlatformException(
        code: 'Exception encountered',
        details: 'javax.crypto.BadPaddingException',
      );
      final corruptStateFuture = pool.stateChanges.firstWhere(
        (s) =>
            s.machineId == m2.id &&
            s.phase == ConnectionPhase.error &&
            s.error?.kind == HerdrTransportErrorKind.knownHostStoreCorrupt,
      );
      await pool.respondToHostKeyChallenge(
        correlationId: m2.id,
        handshakeId: mismatch.handshakeId,
        trust: true,
      );
      await corruptStateFuture;
    });

    test('handles concurrent TransportPoolController TOFU PinVersionConflictException idempotently vs mismatch re-challenge', () async {
      final kv = InMemorySecureKeyValueStore();
      final khRepo = SecureKnownHostRepository(store: kv);

      var serverFp = testEd25519Key1Fingerprint;
      final pool = TransportPoolController(
        knownHostStore: khRepo,
        gateway: InProcessTransportGateway(
          clientFactory: _scriptedFactory(
            fingerprintForHost: (_) => serverFp,
          ),
        ),
      );
      addTearDown(pool.dispose);

      final m1 = _profile(
        id: '11111111-1111-4111-8111-111111111111',
        host: 'idem.ts.net',
      );
      final chFuture = pool.hostKeyChallenges.first;
      final connectedFuture = pool.stateChanges.firstWhere(
        (s) => s.machineId == m1.id && s.phase == ConnectionPhase.connected,
      );
      pool.connectMachine(m1, bufferUntilSyncComplete: false);
      final ch = await chFuture;

      // Another actor trusts the exact same key concurrently before user taps Trust.
      await khRepo.trustFirstUse(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      await pool.respondToHostKeyChallenge(
        correlationId: m1.id,
        handshakeId: ch.handshakeId,
        trust: true,
      );
      await connectedFuture;

      // Now test conflicting concurrent key (different fingerprint) triggers fresh mismatch challenge!
      final m2 = _profile(
        id: '22222222-2222-4222-8222-222222222222',
        host: 'conflict.ts.net',
      );
      serverFp = testEd25519Key1Fingerprint;
      final ch2Future = pool.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == m2.id && !c.isMismatch,
      );
      pool.connectMachine(m2, bufferUntilSyncComplete: false);
      final ch2 = await ch2Future;

      // Concurrent write with key 2 before user taps Trust for key 1.
      await khRepo.trustFirstUse(
        hostPortKey: m2.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key2Fingerprint,
      );

      final mismatchFuture = pool.hostKeyChallenges.firstWhere(
        (c) => c.correlationId == m2.id && c.isMismatch,
      );
      await pool.respondToHostKeyChallenge(
        correlationId: m2.id,
        handshakeId: ch2.handshakeId,
        trust: true,
      );
      final mismatch = await mismatchFuture;
      expect(mismatch.previousPin?.fingerprintSha256, testEd25519Key2Fingerprint);
      expect(mismatch.fingerprintSha256, testEd25519Key1Fingerprint);
    });
  });
}
