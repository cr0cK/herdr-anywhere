import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import '../machines/test_harness.dart';
import '../support/mock_ssh_server.dart';

const _passphrase = 'test-only passphrase';
const _password = 'test-only machine password';
const _unrelatedId = '00000000-0000-4000-8000-000000000001';

final class _TracingStore implements SecureKeyValueStore {
  final memory = InMemorySecureKeyValueStore();
  final writes = <String>[];
  bool Function(String key)? shouldFail;

  @override
  Future<String?> read(String key) => memory.read(key);

  @override
  Future<void> write(String key, String value) {
    writes.add(key);
    if (shouldFail?.call(key) ?? false) {
      throw PlatformException(code: '-25308');
    }
    return memory.write(key, value);
  }

  @override
  Future<void> delete(String key) => memory.delete(key);
}

final class _Harness {
  _Harness() {
    machines = SecureMachineRepository(store: store);
    pins = SecureKnownHostRepository(store: store);
    pool = TransportPoolController(
      knownHostStore: pins,
      machineRepository: machines,
      gateway: gateway,
    );
    coordinator = MachineStorageCoordinator(
      machineRepository: machines,
      knownHostRepository: pins,
      transportPool: pool,
    );
    shell = MachineShellController(
      machineRepository: machines,
      knownHostRepository: pins,
      transportPool: pool,
      coordinator: coordinator,
    );
    addTearDown(() async {
      await shell.dispose();
      await pool.dispose();
    });
  }

  final store = _TracingStore();
  final gateway = FakeTransportGateway();
  late final SecureMachineRepository machines;
  late final SecureKnownHostRepository pins;
  late final TransportPoolController pool;
  late final MachineStorageCoordinator coordinator;
  late final MachineShellController shell;

  SecureKeyRepository get keys => coordinator.keyRepository;
  SecureCredentialRepository get credentials =>
      coordinator.credentialRepository;
  SessionCredentialCache get cache => coordinator.sessionCredentialCache;

  Future<KnownHostPin> pin(MachineProfile profile) => pins.trustFirstUse(
    hostPortKey: profile.hostPortKey,
    keyType: 'ssh-ed25519',
    fingerprintSha256: testEd25519Key1Fingerprint,
  );

  void putQuarantinedPassword(String id, Object? value) {
    store.memory.setRawValue(
      credentialsStorageKey,
      jsonEncode({
        'schemaVersion': 1,
        'passwords': {_unrelatedId: _password},
        'quarantined': [
          {'machineId': id, 'value': value},
        ],
      }),
    );
  }

  void lock(String key) {
    store.memory.simulatedKeyReadErrors[key] = PlatformException(
      code: '-25308',
    );
  }

  List<String> get connectIds => gateway.sentCommands
      .whereType<ConnectMachine>()
      .map((command) => command.profile.id)
      .toList();
}

MachineProfile _profile({
  String host = 'host.example',
  String name = 'Profile',
  AuthMode auth = AuthMode.password,
  String? keyId,
  bool remember = true,
  bool autoConnect = false,
}) => MachineProfile.validated(
  name: name,
  host: host,
  username: 'operator',
  authMode: auth,
  keyId: keyId,
  rememberPassword: remember,
  autoConnect: autoConnect,
);

Future<SshKeyRecord> _key({
  bool encrypted = false,
  String name = 'Test key',
}) async {
  final parsed = await const SshKeyCryptoService().generateEd25519(
    passphrase: encrypted ? _passphrase : null,
  );
  return SshKeyRecord(
    entry: SshKeyEntry(
      id: MachineProfile.generateUuidV4(),
      name: name,
      keyType: parsed.keyType,
      fingerprintSha256: parsed.fingerprintSha256,
      publicKeyAuthorized: parsed.publicKeyAuthorized,
      isEncrypted: encrypted,
      hasStoredPassphrase: false,
      origin: SshKeyOrigin.generatedEd25519,
      createdAt: DateTime.utc(2026, 11, 30),
    ),
    privateKeyPem: parsed.privateKeyPem,
  );
}

TestConnectionResult _staged(
  MachineProfile profile, {
  KnownHostPin? replaces,
}) => TestConnectionResult(
  probeId: 'staged-probe',
  handshakeId: 1,
  serverVersion: '0.9.0',
  protocolVersion: 22,
  capabilities: null,
  pingRtt: const Duration(milliseconds: 5),
  bridgeTool: BridgeTool.python3,
  resolvedSocketPath: '/tmp/herdr.sock',
  hostPortKey: profile.hostPortKey,
  keyType: 'ssh-ed25519',
  fingerprintSha256: testEd25519Key2Fingerprint,
  pinStatus: replaces == null
      ? TestConnectionPinStatus.stagedFirstUse
      : TestConnectionPinStatus.stagedReplacement,
  stagedExpectedPinVersion: replaces?.version,
  stagedExpectedFingerprintSha256: replaces?.fingerprintSha256,
);

void main() {
  test(
    'save preflights missing keys and staged passphrases before any write',
    () async {
      final h = _Harness();
      final key = await _key(encrypted: true);
      final profile = _profile(auth: AuthMode.privateKey, keyId: key.entry.id);
      await expectLater(
        h.coordinator.saveMachine(profile),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'keyId',
          ),
        ),
      );
      expect(h.store.writes, isEmpty);
      await h.keys.save(key);
      h.store.writes.clear();
      await expectLater(
        h.coordinator.saveMachine(
          profile,
          stagedTestResult: _staged(profile),
          stagedRememberKeyPassphrase: true,
          stagedKeyPassphrase: 'wrong passphrase',
        ),
        throwsA(
          isA<SshKeyParseException>().having(
            (e) => e.kind,
            'kind',
            SshKeyParseErrorKind.wrongPassphrase,
          ),
        ),
      );
      expect(h.store.writes, isEmpty);
      expect(await h.machines.getMachine(profile.id), isNull);
      expect(await h.pins.getPin(profile.hostPortKey), isNull);
      expect(h.pool.keyCredentialRevision(key.entry.id), 0);
    },
  );

  test(
    'save writes profile, password cleanup, key policy, then replacement pin',
    () async {
      final h = _Harness();
      final previous = _profile();
      final key = await _key(encrypted: true);
      await h.machines.save(previous);
      await h.credentials.setPassword(previous.id, _password);
      await h.keys.save(key);
      final oldPin = await h.pin(previous);
      final next = previous.copyWith(
        authMode: AuthMode.privateKey,
        keyId: () => key.entry.id,
      );
      h.cache.setMachinePassword(previous.id, _password);
      h.cache.setKeyPassphrase(key.entry.id, 'cached');
      h.cache.bypassDiskPassphrase(key.entry.id);
      h.store.writes.clear();
      (int, int)? atCommit;
      final result = await h.coordinator.saveMachine(
        next,
        stagedTestResult: _staged(next, replaces: oldPin),
        stagedRememberKeyPassphrase: true,
        stagedKeyPassphrase: _passphrase,
        onMachinesCommitted: (_) {
          atCommit = (
            h.gateway.sentCommands.length,
            h.pool.machineCredentialRevision(next.id),
          );
        },
      );
      expect(atCommit, (0, 1));
      expect(result.connectionFieldsChanged, isTrue);
      expect(
        result.persistedStagedPin?.fingerprintSha256,
        testEd25519Key2Fingerprint,
      );
      expect(h.store.writes, [
        machinesStorageKey,
        credentialsStorageKey,
        keysStorageKey,
        knownHostsStorageKey,
      ]);
      expect(
        (await h.credentials.getPassword(next.id)).kind,
        CredentialLookupKind.missing,
      );
      expect(
        (await h.keys.getSecretRecord(key.entry.id))?.storedPassphrase,
        _passphrase,
      );
      expect(h.pool.keyCredentialRevision(key.entry.id), 1);
      expect(h.cache.isNotEmpty, isFalse);
      expect(h.gateway.sentCommands, [
        isA<UpdateMachineProfile>(),
        isA<InvalidateHostKey>(),
      ]);
    },
  );

  test(
    'failed password write rolls back a new profile before dispatch',
    () async {
      final h = _Harness();
      final profile = _profile(autoConnect: true);
      h.store.shouldFail = (key) => key == credentialsStorageKey;
      await expectLater(
        h.coordinator.saveMachine(profile, pendingPassword: _password),
        throwsA(isA<CredentialStoreUnavailableException>()),
      );
      expect(h.store.writes, [
        machinesStorageKey,
        credentialsStorageKey,
        machinesStorageKey,
      ]);
      expect(await h.machines.getMachine(profile.id), isNull);
      expect(h.pool.machineCredentialRevision(profile.id), 0);
      expect(h.gateway.sentCommands, isEmpty);
    },
  );

  test(
    'failed key write rolls back the raw quarantined password and profile',
    () async {
      final h = _Harness();
      final previous = _profile();
      final key = await _key(encrypted: true);
      await h.machines.save(previous);
      final rawPassword = {
        'raw': [1, 'keep this'],
      };
      h.putQuarantinedPassword(previous.id, rawPassword);
      final rawCredentials = h.store.memory.rawValue(credentialsStorageKey);
      await h.keys.save(key);
      final pin = await h.pin(previous);
      final next = previous.copyWith(
        authMode: AuthMode.privateKey,
        keyId: () => key.entry.id,
      );
      h.store.writes.clear();
      h.store.shouldFail = (key) => key == keysStorageKey;

      await expectLater(
        h.coordinator.saveMachine(
          next,
          stagedTestResult: _staged(next, replaces: pin),
          stagedRememberKeyPassphrase: true,
          stagedKeyPassphrase: _passphrase,
        ),
        throwsA(isA<KeyStoreUnavailableException>()),
      );
      expect(h.store.writes, [
        machinesStorageKey,
        credentialsStorageKey,
        keysStorageKey,
        credentialsStorageKey,
        machinesStorageKey,
      ]);
      expect(await h.machines.getMachine(previous.id), previous);
      expect(h.store.memory.rawValue(credentialsStorageKey), rawCredentials);
      expect(await h.pins.getPin(previous.hostPortKey), pin);
      expect(h.pool.keyCredentialRevision(key.entry.id), 0);
      expect(h.gateway.sentCommands, isEmpty);
    },
  );

  test(
    'failed pin replacement restores a stale stored key passphrase',
    () async {
      final h = _Harness();
      final key = await _key(encrypted: true);
      const stalePassphrase = 'stale test passphrase';
      final priorKey = SshKeyRecord(
        entry: key.entry.copyWith(hasStoredPassphrase: true),
        privateKeyPem: key.privateKeyPem,
        storedPassphrase: stalePassphrase,
      );
      final priorVault = jsonEncode({
        'schemaVersion': 1,
        'keys': [priorKey.toJson()],
        'quarantined': <Object?>[],
      });
      h.store.memory.setRawValue(keysStorageKey, priorVault);
      final previous = _profile(auth: AuthMode.privateKey, keyId: key.entry.id);
      await h.machines.save(previous);
      final pin = await h.pin(previous);
      final next = previous.copyWith(name: 'Renamed host');
      h.store.writes.clear();
      h.store.shouldFail = (key) => key == knownHostsStorageKey;

      await expectLater(
        h.coordinator.saveMachine(
          next,
          stagedTestResult: _staged(next, replaces: pin),
          stagedRememberKeyPassphrase: true,
          stagedKeyPassphrase: _passphrase,
        ),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );

      expect(h.store.writes, [
        machinesStorageKey,
        keysStorageKey,
        knownHostsStorageKey,
        keysStorageKey,
        machinesStorageKey,
      ]);
      final restored = await h.keys.getSecretRecord(key.entry.id);
      expect(restored?.entry.hasStoredPassphrase, isTrue);
      expect(restored?.storedPassphrase, stalePassphrase);
      expect(h.store.memory.rawValue(keysStorageKey) == priorVault, isTrue);
      expect(await h.machines.getMachine(previous.id), previous);
      expect(await h.pins.getPin(previous.hostPortKey), pin);
      expect(h.pool.keyCredentialRevision(key.entry.id), 0);
      expect(h.gateway.sentCommands, isEmpty);
    },
  );

  for (final replaces in [false, true]) {
    test(
      'failed old-pin cleanup compensates auth writes after staged TOFU (replace: $replaces)',
      () async {
        final h = _Harness();
        final previous = _profile(host: 'old.example');
        final nextHost = _profile(
          host: 'new.example',
          auth: AuthMode.tailscaleSsh,
        );
        final key = await _key(encrypted: true);
        await h.machines.save(previous);
        await h.machines.save(nextHost);
        await h.keys.save(key);
        await h.credentials.setPassword(previous.id, _password);
        final priorPin = await h.pin(previous);
        final nextHostPin = replaces ? await h.pin(nextHost) : null;
        final next = previous.copyWith(
          host: nextHost.host,
          authMode: AuthMode.privateKey,
          keyId: () => key.entry.id,
        );
        h.store.writes.clear();
        var pinWrites = 0;
        h.store.shouldFail = (key) =>
            key == knownHostsStorageKey && ++pinWrites == 2;

        await expectLater(
          h.coordinator.saveMachine(
            next,
            stagedTestResult: _staged(next, replaces: nextHostPin),
            stagedRememberKeyPassphrase: true,
            stagedKeyPassphrase: _passphrase,
          ),
          throwsA(isA<KnownHostStoreUnavailableException>()),
        );
        expect(h.store.writes, [
          machinesStorageKey,
          credentialsStorageKey,
          keysStorageKey,
          knownHostsStorageKey,
          knownHostsStorageKey,
          keysStorageKey,
          credentialsStorageKey,
          machinesStorageKey,
          if (!replaces) knownHostsStorageKey,
        ]);
        expect(await h.machines.getMachine(previous.id), previous);
        expect(
          (await h.credentials.getPassword(previous.id)).password,
          _password,
        );
        expect(
          (await h.keys.getSecretRecord(key.entry.id))?.storedPassphrase,
          isNull,
        );
        expect(await h.pins.getPin(previous.hostPortKey), priorPin);
        final pin = await h.pins.getPin(next.hostPortKey);
        if (replaces) {
          expect(pin?.fingerprintSha256, testEd25519Key2Fingerprint);
          final command = h.gateway.sentCommands.single as InvalidateHostKey;
          expect(command.hostPortKey, next.hostPortKey);
          expect(command.replacementPin, pin);
        } else {
          expect(pin, isNull);
          expect(h.gateway.sentCommands, isEmpty);
        }
      },
    );
  }

  test('blocked saved password dispatch tears down before same-host sibling invalidation', () async {
    final h = _Harness();
    final profile = _profile(autoConnect: true);
    final sibling = _profile(host: profile.host, auth: AuthMode.tailscaleSsh);
    await h.machines.save(profile);
    await h.machines.save(sibling);
    final pin = await h.pin(profile);
    for (final machine in [profile, sibling]) {
      h.gateway.emitState(
        MachineTransportState(
          machineId: machine.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    h.lock(credentialsStorageKey);
    final edited = profile.copyWith(name: 'Renamed');
    final result = await h.shell.saveMachine(
      edited,
      stagedTestResult: _staged(edited, replaces: pin),
    );
    expect(result.authStoreBlocked, isTrue);
    expect(result.connectionFieldsChanged, isFalse);
    expect(await h.machines.getMachine(profile.id), edited);
    expect(h.gateway.sentCommands, [
      isA<UpdateMachineProfile>()
          .having((c) => c.teardownActiveWithoutReconnect, 'teardown', isTrue)
          .having((c) => c.reconnectIfActive, 'reconnect', isFalse),
      isA<InvalidateHostKey>()
          .having((c) => c.hostPortKey, 'host and port', profile.hostPortKey)
          .having(
            (c) => c.replacementPin,
            'replacement pin',
            result.persistedStagedPin,
          ),
    ]);
  });

  test('endpoint edits clear saved and cached passwords unless a replacement is supplied', () async {
    final h = _Harness();
    final profile = _profile();
    await h.machines.save(profile);
    await h.credentials.setPassword(profile.id, _password);
    h.cache.setMachinePassword(profile.id, 'session secret');
    final edit = profile.copyWith(username: 'different-account', port: 2222);
    final result = await h.coordinator.saveMachine(edit);
    expect(result.connectionFieldsChanged, isTrue);
    expect(
      (await h.credentials.getPassword(profile.id)).kind,
      CredentialLookupKind.missing,
    );
    expect(h.cache.machinePassword(profile.id), isNull);

    final replacement = await h.coordinator.saveMachine(
      edit.copyWith(username: 'another-account'),
      pendingPassword: 'new account password',
    );
    expect(
      (await h.credentials.getPassword(profile.id)).password,
      'new account password',
    );
    final rotated = await h.coordinator.saveMachine(
      replacement.saved,
      pendingPassword: 'rotated',
    );
    expect(rotated.connectionFieldsChanged, isTrue);
    expect((await h.credentials.getPassword(profile.id)).password, 'rotated');
    expect(
      (await h.coordinator.saveMachine(
        rotated.saved,
        clearStoredPassword: true,
      )).connectionFieldsChanged,
      isTrue,
    );
    expect(
      (await h.credentials.getPassword(profile.id)).kind,
      CredentialLookupKind.missing,
    );
    expect(h.pool.machineCredentialRevision(profile.id), 4);
  });

  test('RAM-only password handoff and cleanup respect saved policy and auto-connect', () async {
    final h = _Harness();
    final profile = _profile(autoConnect: true);
    await h.coordinator.saveMachine(profile, pendingPassword: _password);
    final asks = await h.coordinator.saveMachine(
      profile.copyWith(rememberPassword: false),
      pendingPassword: 'session password',
    );
    expect(asks.connectionFieldsChanged, isTrue);
    expect(h.cache.machinePassword(profile.id), 'session password');
    expect(
      (await h.credentials.getPassword(profile.id)).kind,
      CredentialLookupKind.missing,
    );
    final notAuto = _profile(remember: false);
    await h.coordinator.saveMachine(notAuto, pendingPassword: 'discarded');
    expect(h.cache.machinePassword(notAuto.id), isNull);

    h.lock(credentialsStorageKey);
    await h.coordinator.saveMachine(
      asks.saved.copyWith(host: 'another.example'),
    );
    expect(h.cache.machinePassword(profile.id), isNull);
    await h.coordinator.saveMachine(
      asks.saved.copyWith(authMode: AuthMode.tailscaleSsh),
    );
  });

  test(
    'ask-per-session password survives edits unrelated to credentials',
    () async {
      final h = _Harness();
      final profile = _profile(remember: false, autoConnect: true);
      await h.coordinator.saveMachine(profile, pendingPassword: _password);

      final renamed = await h.coordinator.saveMachine(
        profile.copyWith(name: 'Renamed host'),
      );
      expect(h.cache.machinePassword(profile.id), _password);
      final toggled = await h.coordinator.saveMachine(
        renamed.saved.copyWith(autoConnect: false),
      );
      expect(h.cache.machinePassword(profile.id), _password);

      final saved = toggled.saved;
      await h.coordinator.saveMachine(saved, pendingPassword: 'replacement');
      expect(h.cache.machinePassword(saved.id), isNull);

      for (final (field, edited, clear) in [
        ('host', saved.copyWith(host: 'another.example'), false),
        ('port', saved.copyWith(port: 2222), false),
        ('username', saved.copyWith(username: 'another-account'), false),
        ('authMode', saved.copyWith(authMode: AuthMode.tailscaleSsh), false),
        ('clearStoredPassword', saved, true),
      ]) {
        await h.machines.save(saved);
        h.cache.setMachinePassword(saved.id, _password);
        await h.coordinator.saveMachine(edited, clearStoredPassword: clear);
        expect(h.cache.machinePassword(saved.id), isNull, reason: field);
      }
    },
  );

  test(
    'blocked required password mutations fail before the profile write',
    () async {
      final h = _Harness();
      final previous = _profile();
      await h.machines.save(previous);
      h.store.writes.clear();
      h.lock(credentialsStorageKey);
      for (final (profile, password, clear) in [
        (previous, _password, false),
        (previous, null, true),
        (previous.copyWith(rememberPassword: false), null, false),
        (previous.copyWith(authMode: AuthMode.tailscaleSsh), null, false),
        (previous.copyWith(username: 'different'), null, false),
      ]) {
        await expectLater(
          h.coordinator.saveMachine(
            profile,
            pendingPassword: password,
            clearStoredPassword: clear,
          ),
          throwsA(isA<CredentialStoreUnavailableException>()),
        );
      }
      expect(h.store.writes, isEmpty);
      expect(await h.machines.getMachine(previous.id), previous);
    },
  );

  test(
    'deletion rolls back raw quarantined passwords after forgetPin failure',
    () async {
      final h = _Harness();
      final profile = _profile();
      await h.machines.save(profile);
      final pin = await h.pin(profile);
      h.putQuarantinedPassword(profile.id, {
        'arbitrary': ['raw', null],
      });
      final before = h.store.memory.rawValue(credentialsStorageKey);
      h.store.writes.clear();
      h.store.shouldFail = (key) => key == knownHostsStorageKey;

      await expectLater(
        h.coordinator.deleteMachine(profile.id),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      expect(h.store.writes, [
        machinesStorageKey,
        credentialsStorageKey,
        knownHostsStorageKey,
        credentialsStorageKey,
        machinesStorageKey,
      ]);
      expect(h.store.memory.rawValue(credentialsStorageKey), before);
      expect(await h.machines.getMachine(profile.id), profile);
      expect(await h.pins.getPin(profile.hostPortKey), pin);
      expect(h.pool.machineCredentialRevision(profile.id), 0);

      h.store.shouldFail = null;
      h.store.writes.clear();
      h.cache.setMachinePassword(profile.id, _password);
      final result = await h.coordinator.deleteMachine(profile.id);
      expect(result.deletedHostPin, isTrue);
      expect(h.store.writes, [
        machinesStorageKey,
        credentialsStorageKey,
        knownHostsStorageKey,
      ]);
      expect(
        (await h.credentials.getPassword(profile.id)).kind,
        CredentialLookupKind.missing,
      );
      expect(h.pool.machineCredentialRevision(profile.id), 1);
      expect(h.cache.machinePassword(profile.id), isNull);
    },
  );

  test(
    'deletion rolls back the machine if deleting a saved password fails',
    () async {
      final h = _Harness();
      final profile = _profile();
      await h.machines.save(profile);
      await h.credentials.setPassword(profile.id, _password);
      final pin = await h.pin(profile);
      h.store.writes.clear();
      h.store.shouldFail = (key) => key == credentialsStorageKey;
      await expectLater(
        h.coordinator.deleteMachine(profile.id),
        throwsA(isA<CredentialStoreUnavailableException>()),
      );
      expect(h.store.writes, [
        machinesStorageKey,
        credentialsStorageKey,
        machinesStorageKey,
      ]);
      expect(await h.machines.getMachine(profile.id), profile);
      expect(await h.pins.getPin(profile.hostPortKey), pin);
      expect((await h.credentials.getPassword(profile.id)).password, _password);
    },
  );

  test(
    'blocked password store permits deleting ask-per-session profiles only',
    () async {
      final h = _Harness();
      final remembered = _profile();
      await h.machines.save(remembered);
      h.lock(credentialsStorageKey);
      await expectLater(
        h.coordinator.deleteMachine(remembered.id),
        throwsA(isA<CredentialStoreUnavailableException>()),
      );
      h.store.memory.simulatedKeyReadErrors.clear();
      h.store.memory.setRawValue(credentialsStorageKey, 'broken envelope');
      await expectLater(
        h.coordinator.deleteMachine(remembered.id),
        throwsA(isA<CredentialStoreCorruptException>()),
      );
      expect(await h.machines.getMachine(remembered.id), remembered);

      final ask = _profile(remember: false);
      await h.machines.save(ask);
      h.cache.setMachinePassword(ask.id, _password);
      expect((await h.coordinator.deleteMachine(ask.id)).deleted, ask);
      expect(h.cache.machinePassword(ask.id), isNull);
      expect(h.store.memory.rawValue(credentialsStorageKey), 'broken envelope');
    },
  );

  test(
    'key deletion refuses valid, quarantined, and unreadable references',
    () async {
      final h = _Harness();
      final key = await _key();
      await h.keys.save(key);
      final reference = _profile(
        auth: AuthMode.privateKey,
        keyId: key.entry.id,
      );
      final unrelated = _profile(auth: AuthMode.tailscaleSsh);
      await h.machines.save(reference);
      await expectLater(
        h.coordinator.deleteKey(key.entry.id),
        throwsA(
          isA<KeyInUseException>().having(
            (e) => e.referencingProfiles,
            'references',
            [reference],
          ),
        ),
      );
      for (final row in [
        {'authMode': 'privateKey', 'keyId': key.entry.id},
        {'authMode': 'privateKey', 'keyId': 7},
        'opaque record',
      ]) {
        h.store.memory.setRawValue(
          machinesStorageKey,
          jsonEncode({
            'schemaVersion': 1,
            'machines': [unrelated.toJson()],
            'quarantined': [row],
          }),
        );
        await expectLater(
          h.coordinator.deleteKey(key.entry.id),
          throwsA(isA<KeyInUseException>()),
        );
      }
      h.store.memory.setRawValue(machinesStorageKey, 'broken envelope');
      await expectLater(
        h.coordinator.deleteKey(key.entry.id),
        throwsA(isA<StorageCorruptException>()),
      );
      h.lock(machinesStorageKey);
      await expectLater(
        h.coordinator.deleteKey(key.entry.id),
        throwsA(isA<StorageUnavailableException>()),
      );
      expect(await h.keys.getSecretRecord(key.entry.id), isNotNull);
      expect(h.pool.keyCredentialRevision(key.entry.id), 0);

      h.store.memory.simulatedKeyReadErrors.clear();
      h.store.memory.setRawValue(
        machinesStorageKey,
        jsonEncode({
          'schemaVersion': 1,
          'machines': [unrelated.toJson()],
          'quarantined': [
            {'authMode': 'privateKey', 'keyId': _unrelatedId},
          ],
        }),
      );
      h.cache.setKeyPassphrase(key.entry.id, _passphrase);
      h.cache.bypassDiskPassphrase(key.entry.id);
      expect(await h.coordinator.deleteKey(key.entry.id), isTrue);
      expect(await h.keys.getSecretRecord(key.entry.id), isNull);
      expect(h.pool.keyCredentialRevision(key.entry.id), 1);
      expect(h.cache.isNotEmpty, isFalse);
    },
  );

  test('quarantine clear and store resets invalidate the corresponding credential revisions', () async {
    final h = _Harness();
    final profile = _profile();
    final key = await _key();
    h.putQuarantinedPassword(profile.id, 'raw value');
    h.cache.setMachinePassword(profile.id, _password);
    h.cache.setMachinePassword(_unrelatedId, _password);
    h.cache.setKeyPassphrase(key.entry.id, _passphrase);
    h.cache.bypassDiskPassphrase(key.entry.id);

    expect(await h.coordinator.clearQuarantinedPassword(profile.id), isTrue);
    expect(await h.coordinator.clearQuarantinedPassword(profile.id), isFalse);
    expect(h.pool.machineCredentialRevision(profile.id), 1);
    expect(h.cache.machinePassword(profile.id), isNull);
    expect(h.cache.machinePassword(_unrelatedId), _password);

    h.store.memory.setRawValue(credentialsStorageKey, 'broken envelope');
    await h.coordinator.resetCorruptedCredentialsStore();
    await h.coordinator.resetCorruptedCredentialsStore();
    expect(h.pool.machineCredentialRevision(profile.id), 2);
    expect(h.pool.machineCredentialRevision(_unrelatedId), 1);
    expect(h.pool.keyCredentialRevision(key.entry.id), 0);
    expect(h.cache.machinePassword(_unrelatedId), isNull);
    expect(h.cache.keyPassphrase(key.entry.id), _passphrase);

    h.store.memory.setRawValue(keysStorageKey, 'broken envelope');
    await h.coordinator.resetCorruptedKeyStore();
    await h.coordinator.resetCorruptedKeyStore();
    expect(h.pool.keyCredentialRevision(key.entry.id), 1);
    expect(h.pool.keyCredentialRevision(_unrelatedId), 1);
    expect(h.pool.machineCredentialRevision(profile.id), 2);
    expect(h.cache.isNotEmpty, isFalse);
  });

  test('startup seeds after MACHINES-LOCKED and only dispatches newly unblocked IDs', () async {
    final h = _Harness();
    final key = await _key();
    final tailscale = _profile(auth: AuthMode.tailscaleSsh, autoConnect: true);
    final password = _profile(autoConnect: true);
    final cancelled = _profile(autoConnect: true);
    final ask = _profile(autoConnect: true, remember: false);
    final private = _profile(
      auth: AuthMode.privateKey,
      keyId: key.entry.id,
      autoConnect: true,
    );
    final manualOnly = _profile();
    for (final machine in [
      tailscale,
      password,
      cancelled,
      ask,
      private,
      manualOnly,
    ]) {
      await h.machines.save(machine);
    }
    await h.keys.save(key);
    for (final storage in [
      machinesStorageKey,
      knownHostsStorageKey,
      credentialsStorageKey,
      keysStorageKey,
    ]) {
      h.lock(storage);
    }
    await h.shell.initialize();
    expect(h.shell.machineLoad.status, MachineStoreStatus.locked);
    expect(h.connectIds, isEmpty);

    h.store.memory.simulatedKeyReadErrors.remove(machinesStorageKey);
    await h.shell.retryBlockedRead();
    expect(h.connectIds, isEmpty);
    expect(h.shell.areAllConnectionsBlockedByKnownHosts, isTrue);
    expect(h.shell.areAllConfiguredHostsBlockedByAuthStores, isFalse);

    h.store.memory.simulatedKeyReadErrors.remove(knownHostsStorageKey);
    await h.shell.retryBlockedRead();
    expect(h.connectIds, unorderedEquals([tailscale.id, ask.id]));
    expect(
      h.gateway.sentCommands.whereType<ConnectMachine>().every(
        (c) => c.isAutoConnect,
      ),
      isTrue,
    );
    h.shell.disconnectMachine(tailscale.id);
    h.shell.disconnectMachine(cancelled.id);
    h.store.memory.simulatedKeyReadErrors.remove(credentialsStorageKey);
    await h.shell.retryBlockedRead();
    expect(h.connectIds, unorderedEquals([tailscale.id, ask.id, password.id]));
    h.store.memory.simulatedKeyReadErrors.remove(keysStorageKey);
    await h.shell.retryBlockedRead();
    await h.shell.retryBlockedRead();
    expect(
      h.connectIds,
      unorderedEquals([tailscale.id, ask.id, password.id, private.id]),
    );
  });

  test(
    'refreshing recovered known hosts checks current auth-store health',
    () async {
      final h = _Harness();
      final machine = _profile(autoConnect: true);
      await h.machines.save(machine);
      h.lock(knownHostsStorageKey);
      await h.shell.initialize();
      expect(h.connectIds, isEmpty);

      h.lock(credentialsStorageKey);
      h.store.memory.simulatedKeyReadErrors.remove(knownHostsStorageKey);
      await h.shell.refreshKnownHostsOnly();
      expect(h.shell.areAllConnectionsBlockedByKnownHosts, isFalse);
      expect(h.shell.areCredentialConnectionsBlocked, isTrue);
      expect(h.connectIds, isEmpty);

      h.store.memory.simulatedKeyReadErrors.remove(credentialsStorageKey);
      await h.shell.retryBlockedRead();
      expect(h.connectIds, [machine.id]);
    },
  );

  test('interactive connects, retries, reconnect-all, and probes gate affected modes', () async {
    final h = _Harness();
    final private = _profile(
      auth: AuthMode.privateKey,
      keyId: MachineProfile.generateUuidV4(),
    );
    final remembered = _profile();
    final ask = _profile(remember: false);
    final tailscale = _profile(auth: AuthMode.tailscaleSsh);
    for (final machine in [private, remembered]) {
      await h.machines.save(machine);
    }
    h.store.memory.setRawValue(keysStorageKey, 'broken envelope');
    h.lock(credentialsStorageKey);
    await h.shell.initialize();
    expect(h.shell.areAllConfiguredHostsBlockedByAuthStores, isTrue);
    expect(h.shell.canReconnectAll, isFalse);
    for (final (machine, error) in [
      (private, HerdrTransportErrorKind.credentialStoreCorrupt),
      (remembered, HerdrTransportErrorKind.storageUnavailable),
    ]) {
      h.shell.connectInteractive(machine);
      h.shell.retryInteractive(machine);
      expect(
        () => h.shell.startTestConnection(machine),
        throwsA(
          isA<HerdrTransportError>().having((e) => e.kind, 'kind', error),
        ),
      );
    }
    h.shell.reconnectAll();
    expect(h.gateway.sentCommands, isEmpty);

    for (final machine in [ask, tailscale]) {
      await h.machines.save(machine);
    }
    await h.shell.retryBlockedRead();
    expect(h.shell.canReconnectAll, isTrue);
    expect(h.shell.areAllConfiguredHostsBlockedByAuthStores, isFalse);
    h.shell.reconnectAll();
    expect(
      h.gateway.sentCommands.whereType<RetryMachine>().map((c) => c.machineId),
      unorderedEquals([ask.id, tailscale.id]),
    );
    expect(h.shell.isConnectionBlocked(ask), isFalse);
    expect(h.shell.isConnectionBlocked(tailscale), isFalse);
  });

  test(
    'a new auth-blocked auto-connect resumes after reset, unless cancelled',
    () async {
      final h = _Harness();
      h.store.memory.setRawValue(credentialsStorageKey, 'broken envelope');
      await h.shell.initialize();
      final first = _profile(autoConnect: true);
      final cancelled = _profile(autoConnect: true);
      for (final machine in [first, cancelled]) {
        expect((await h.shell.saveMachine(machine)).authStoreBlocked, isTrue);
      }
      expect(h.connectIds, isEmpty);
      h.shell.disconnectMachine(cancelled.id);
      await h.shell.resetCorruptedCredentialsStore();
      await h.shell.retryBlockedRead();
      expect(h.connectIds, [first.id]);
    },
  );

  test(
    'a staged ask-per-session key passphrase is cached for auto-connect only',
    () async {
      final h = _Harness();
      final key1 = await _key(encrypted: true);
      final key2 = await _key(name: 'Other key');
      await h.keys.save(key1);
      await h.keys.save(key2);
      final profile = _profile(
        auth: AuthMode.privateKey,
        keyId: key1.entry.id,
        autoConnect: true,
      );
      await h.coordinator.saveMachine(
        profile,
        stagedRememberKeyPassphrase: false,
        stagedKeyPassphrase: _passphrase,
      );
      expect(h.cache.keyPassphrase(key1.entry.id), _passphrase);
      expect(
        (await h.keys.getSecretRecord(key1.entry.id))?.storedPassphrase,
        isNull,
      );
      expect(h.connectIds, [profile.id]);
      final result = await h.coordinator.saveMachine(
        profile.copyWith(keyId: () => key2.entry.id),
      );
      expect(result.connectionFieldsChanged, isTrue);
      final update = h.gateway.sentCommands
          .whereType<UpdateMachineProfile>()
          .single;
      expect(update.reconnectIfActive, isTrue);
    },
  );
}
