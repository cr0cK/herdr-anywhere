import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import '../machines/test_harness.dart' show FakeTransportGateway;
import '../support/mock_ssh_server.dart';
import 'mock_ssh_integration_test.dart'
    show realShellExecHandler, startMockHerdrSocket;

const _password = 'test-only-password';
const _passphrase = 'test-only-passphrase';
const _rejected = 'test-only-rejected-secret';
const _wait = Duration(seconds: 8);
const _banner =
    'Authentication partially succeeded with password (partialSuccess: true)\n'
    'https://login.tailscale.com/a/example https://example.invalid/login';
const _classicConfig = TransportConfig(
  connectTimeout: Duration(seconds: 3),
  keepaliveInterval: Duration(milliseconds: 40),
);

final class _Stores {
  final store = InMemorySecureKeyValueStore();
  late final machines = SecureMachineRepository(store: store);
  late final keys = SecureKeyRepository(store: store);
  late final passwords = SecureCredentialRepository(store: store);
  late final pins = SecureKnownHostRepository(store: store);
}

final class _Harness {
  _Harness(this.server);

  final MockSshServer server;
  final stores = _Stores();
  late final TransportPoolController pool;
  late final String socketPath;

  Future<void> start({bool spawn = false, bool withHerdr = true}) async {
    await server.start();
    addTearDown(server.close);
    if (withHerdr) {
      final directory = await Directory.systemTemp.createTemp('aut-classic-');
      addTearDown(() => directory.delete(recursive: true));
      socketPath = '${directory.path}/herdr.sock';
      final herdr = await startMockHerdrSocket(socketPath);
      addTearDown(herdr.close);
      server.onExec ??= realShellExecHandler();
    } else {
      socketPath = '/tmp/aut-p2-unused-herdr.sock';
    }
    pool = spawn
        ? await TransportPoolController.create(
            knownHostStore: stores.pins,
            machineRepository: stores.machines,
            credentialRepository: stores.passwords,
            keyRepository: stores.keys,
          )
        : TransportPoolController(
            knownHostStore: stores.pins,
            machineRepository: stores.machines,
            credentialRepository: stores.passwords,
            keyRepository: stores.keys,
            gateway: InProcessTransportGateway(
              clientFactory: const Dartssh2ClientFactory(),
              config: _classicConfig,
            ),
          );
    addTearDown(pool.dispose);
  }

  MachineProfile profile({String? keyId, bool remember = false}) =>
      MachineProfile.validated(
        name: 'Loopback',
        host: '127.0.0.1',
        port: server.port,
        username: 'operator',
        customSocketPath: socketPath,
        authMode: keyId == null ? AuthMode.password : AuthMode.privateKey,
        keyId: keyId,
        rememberPassword: keyId != null || remember,
        autoConnect: false,
      );

  Future<KnownHostPin> pin(MachineProfile profile) => stores.pins.trustFirstUse(
    hostPortKey: profile.hostPortKey,
    keyType: 'ssh-ed25519',
    fingerprintSha256: server.hostKeyFingerprint,
  );

  Future<KnownHostPin> replacePin(
    KnownHostPin previous,
    ParsedSshKey key,
  ) async {
    server.hostKey = key;
    final next = await stores.pins.replacePin(
      hostPortKey: previous.hostPortKey,
      keyType: 'ssh-ed25519',
      fingerprintSha256: key.fingerprintSha256,
      expectedPinVersion: previous.version,
      expectedFingerprintSha256: previous.fingerprintSha256,
    );
    pool.invalidateHostKey(previous.hostPortKey, replacementPin: next);
    return next;
  }

  Future<MachineTransportState> phase(
    MachineProfile profile,
    ConnectionPhase phase,
  ) => pool.stateChanges
      .firstWhere((s) => s.machineId == profile.id && s.phase == phase)
      .timeout(_wait);

  Future<CredentialChallenge> challenge(MachineProfile profile) => pool
      .credentialChallenges
      .firstWhere((c) => c.correlationId == profile.id)
      .timeout(_wait);

  void respond(
    CredentialChallenge challenge,
    String secret, {
    bool remember = false,
  }) => pool.respondCredential(
    correlationId: challenge.correlationId,
    handshakeId: challenge.handshakeId,
    requestId: challenge.requestId,
    secret: secret,
    remember: remember,
  );

  void cancel(CredentialChallenge challenge) => pool.cancelCredential(
    correlationId: challenge.correlationId,
    handshakeId: challenge.handshakeId,
    requestId: challenge.requestId,
  );

  Future<void> settleStores() => pool.storeLock.run(() async {});
}

MockSshServer _passwordServer({
  List<String> methods = const ['password'],
  List<List<SSHUserInfoPrompt>>? rounds,
  String? partial,
  bool expired = false,
  String? banner,
}) => MockSshServer(
  authMethods: methods,
  password: _password,
  keyboardInteractiveRounds: rounds,
  partialSuccessMethod: partial,
  passwordChangeRequired: expired,
  holdUserauthBanner: banner,
);

SshKeyRecord _record(ParsedSshKey parsed, {String? storedPassphrase}) =>
    SshKeyRecord(
      entry: SshKeyEntry(
        id: MachineProfile.generateUuidV4(),
        name: 'Fixture key',
        keyType: parsed.keyType,
        fingerprintSha256: parsed.fingerprintSha256,
        publicKeyAuthorized: parsed.publicKeyAuthorized,
        isEncrypted: parsed.isEncrypted,
        hasStoredPassphrase: storedPassphrase != null,
        origin: SshKeyOrigin.generatedEd25519,
        createdAt: DateTime.utc(2026, 12, 1),
      ),
      privateKeyPem: parsed.privateKeyPem,
      storedPassphrase: storedPassphrase,
    );

Matcher _errorKind(HerdrTransportErrorKind kind) =>
    isA<HerdrTransportError>().having((e) => e.kind, 'kind', kind);

void main() {
  const crypto = SshKeyCryptoService();
  late ParsedSshKey plain;
  late ParsedSshKey encrypted;

  setUpAll(() async {
    plain = await crypto.generateEd25519();
    encrypted = await crypto.generateEd25519(passphrase: _passphrase);
  });

  test(
    'spawned transport commits the authenticated password before ping',
    () async {
      final pingOpened = Completer<void>();
      final allowPing = Completer<void>();
      final realExec = realShellExecHandler();
      final server = _passwordServer(banner: _banner)
        ..onExec = (command, stdin, out, err, close) async {
          if (!pingOpened.isCompleted) pingOpened.complete();
          await allowPing.future;
          return realExec(command, stdin, out, err, close);
        };
      final h = _Harness(server);
      await h.start(spawn: true);
      addTearDown(() {
        if (!allowPing.isCompleted) allowPing.complete();
      });
      final profile = h.profile();
      await h.stores.machines.save(profile);
      final firstUse = h.pool.hostKeyChallenges.first.timeout(_wait);
      final prompt = h.challenge(profile);
      final connected = h.phase(profile, ConnectionPhase.connected);
      h.pool.connectMachine(profile);
      final tofu = await firstUse;
      expect(server.authMethodsReceived, isEmpty);
      await h.pool.respondToHostKeyChallenge(
        correlationId: tofu.correlationId,
        handshakeId: tofu.handshakeId,
        trust: true,
      );
      final challenge = await prompt;
      expect(
        (await h.stores.passwords.getPassword(profile.id)).password,
        isNull,
      );
      expect(h.pool.sessionCredentialCache.machinePassword(profile.id), isNull);
      final committed = h.pool.credentialCommits.first.timeout(_wait);
      h.respond(challenge, _password, remember: true);
      await pingOpened.future.timeout(_wait);
      await committed;
      expect(
        h.pool.stateFor(profile.id).subStage,
        ConnectionSubStage.protocolPing,
      );
      expect(server.succeededAuthMethod, 'password');
      expect(
        (await h.stores.passwords.getPassword(profile.id)).password,
        _password,
      );
      expect(
        (await h.stores.machines.getMachine(profile.id))!.rememberPassword,
        isTrue,
      );
      expect(
        h.pool.sessionCredentialCache.machinePassword(profile.id),
        _password,
      );
      allowPing.complete();
      await connected;
    },
  );

  test(
    'PAM-only server with informational packet reuses the one modal answer',
    () async {
      final server = _passwordServer(
        methods: const ['keyboard-interactive'],
        rounds: [
          [],
          [SSHUserInfoPrompt('Password:', false)],
        ],
      );
      final h = _Harness(server);
      await h.start();
      final profile = h.profile();
      await h.stores.machines.save(profile);
      await h.pin(profile);
      final prompt = h.challenge(profile);
      final connected = h.phase(profile, ConnectionPhase.connected);
      h.pool.connectMachine(profile);
      h.respond(await prompt, _password);
      await connected;
      await h.settleStores();
      expect(server.succeededAuthMethod, 'keyboard-interactive');
      expect(server.authMethodsReceived, ['password', 'keyboard-interactive']);
      expect(server.keyboardInteractiveResponseCounts, [0, 1]);
      expect(
        h.pool.sessionCredentialCache.machinePassword(profile.id),
        _password,
      );
      expect(
        (await h.stores.passwords.getPassword(profile.id)).password,
        isNull,
      );
    },
  );

  for (final isProbe in [false, true]) {
    test(
      'quarantined password blocks ${isProbe ? 'an edit-mode probe' : 'a live connect'} despite a cached password',
      () async {
        final server = _passwordServer();
        final h = _Harness(server);
        await h.start();
        final profile = h.profile(remember: true);
        await h.stores.machines.save(profile);
        await h.pin(profile);
        final rawCredentials = jsonEncode({
          'schemaVersion': 1,
          'passwords': {
            MachineProfile.generateUuidV4(): _password,
            profile.id: 42,
          },
          'quarantined': <Object?>[],
        });
        h.stores.store.setRawValue(credentialsStorageKey, rawCredentials);
        expect(
          (await h.stores.passwords.getPassword(profile.id)).kind,
          CredentialLookupKind.quarantinedForMachine,
        );
        h.pool.sessionCredentialCache.setMachinePassword(profile.id, _password);

        final corrupt = _errorKind(
          HerdrTransportErrorKind.credentialStoreCorrupt,
        );
        if (isProbe) {
          final probe = h.pool.startTestConnection(profile, isEditing: true);
          await expectLater(probe.future.timeout(_wait), throwsA(corrupt));
        } else {
          final failed = h.phase(profile, ConnectionPhase.error);
          h.pool.connectMachine(profile);
          expect((await failed).error, corrupt);
        }

        expect(server.authMethodsReceived, isEmpty);
        expect(h.stores.store.rawValue(credentialsStorageKey), rawCredentials);
      },
    );
  }

  for (final scenario in [
    (
      name: 'wrong password with both methods advertised',
      server: () =>
          _passwordServer(methods: ['password', 'keyboard-interactive']),
      secret: _rejected,
      hint: 'password',
      bannedHint: 'ulti-factor',
    ),
    (
      name: 'OTP prompt',
      server: () => _passwordServer(
        methods: ['keyboard-interactive'],
        rounds: [
          [SSHUserInfoPrompt('Password and OTP:', false)],
        ],
      ),
      secret: _password,
      hint: 'ulti-factor',
      bannedHint: _password,
    ),
    (
      name: 'multiple prompts',
      server: () => _passwordServer(
        methods: ['keyboard-interactive'],
        rounds: [
          [
            SSHUserInfoPrompt('Password:', false),
            SSHUserInfoPrompt('Code:', false),
          ],
        ],
      ),
      secret: _password,
      hint: 'ulti-factor',
      bannedHint: _password,
    ),
    (
      name: 'password partial success',
      server: () => _passwordServer(
        methods: ['password', 'keyboard-interactive'],
        partial: 'password',
      ),
      secret: _password,
      hint: 'partialSuccess',
      bannedHint: _password,
    ),
    (
      name: 'expired password',
      server: () => _passwordServer(
        methods: ['password', 'keyboard-interactive'],
        expired: true,
      ),
      secret: _password,
      hint: 'expired',
      bannedHint: _password,
    ),
  ]) {
    test('${scenario.name} is fatal, clears RAM, and preserves disk', () async {
      final server = scenario.server();
      final h = _Harness(server);
      await h.start(withHerdr: false);
      final profile = h.profile(remember: true);
      await h.stores.machines.save(profile);
      await h.stores.passwords.setPassword(
        profile.id,
        'existing-disk-password',
      );
      await h.pin(profile);
      h.pool.sessionCredentialCache.setMachinePassword(
        profile.id,
        scenario.secret,
      );
      final failed = h.phase(profile, ConnectionPhase.error);
      h.pool.connectMachine(profile);
      final state = await failed;
      final error = state.error!;
      expect(error.kind, HerdrTransportErrorKind.authDenied);
      expect(error.isRetryable, isFalse);
      expect(error.message, contains(scenario.hint));
      expect(error.toString(), isNot(contains(scenario.bannedHint)));
      expect(error.toString(), isNot(contains(scenario.secret)));
      expect(state.toString(), isNot(contains(scenario.secret)));
      await h.settleStores();
      expect(h.pool.sessionCredentialCache.machinePassword(profile.id), isNull);
      expect(
        (await h.stores.passwords.getPassword(profile.id)).password,
        'existing-disk-password',
      );
      expect(
        server.authMethodsReceived.where((method) => method == 'password'),
        hasLength(1),
      );
      expect(server.keyboardInteractiveResponseCounts, isEmpty);
    });
  }

  test(
    'denied modal password never enters RAM or disk even with remember',
    () async {
      final h = _Harness(_passwordServer());
      await h.start(withHerdr: false);
      final profile = h.profile();
      await h.stores.machines.save(profile);
      await h.pin(profile);
      final prompt = h.challenge(profile);
      final failed = h.phase(profile, ConnectionPhase.error);
      h.pool.connectMachine(profile);
      h.respond(await prompt, _rejected, remember: true);
      final state = await failed;
      expect(state.error, _errorKind(HerdrTransportErrorKind.authDenied));
      await h.settleStores();
      expect(h.pool.sessionCredentialCache.machinePassword(profile.id), isNull);
      expect(
        (await h.stores.passwords.getPassword(profile.id)).password,
        isNull,
      );
      expect(
        (await h.stores.machines.getMachine(profile.id))!.rememberPassword,
        isFalse,
      );
    },
  );

  for (final stored in [false, true]) {
    test(
      'key auth with ${stored ? 'saved passphrase' : 'unencrypted key'} ignores login banner',
      () async {
        final key = stored ? encrypted : plain;
        final record = _record(
          key,
          storedPassphrase: stored ? _passphrase : null,
        );
        final server = MockSshServer(
          authMethods: ['publickey'],
          authorizedKey: key.keyPair.toPublicKey(),
          holdUserauthBanner: _banner,
        );
        final h = _Harness(server);
        await h.start();
        final profile = h.profile(keyId: record.entry.id);
        await h.stores.keys.save(record);
        await h.stores.machines.save(profile);
        await h.pin(profile);
        final prompts = <CredentialChallenge>[];
        final sub = h.pool.credentialChallenges.listen(prompts.add);
        addTearDown(sub.cancel);
        final connected = h.phase(profile, ConnectionPhase.connected);
        h.pool.connectMachine(profile);
        await connected;
        expect(server.succeededAuthMethod, 'publickey');
        expect(server.verifiedPublicKeySignatures, 1);
        expect(prompts, isEmpty);
      },
    );
  }

  test(
    'key partial success fails once and retains valid decryption cache',
    () async {
      final record = _record(encrypted);
      final server = MockSshServer(
        authMethods: ['publickey'],
        authorizedKey: encrypted.keyPair.toPublicKey(),
        partialSuccessMethod: 'publickey',
      );
      final h = _Harness(server);
      await h.start(withHerdr: false);
      final profile = h.profile(keyId: record.entry.id);
      await h.stores.keys.save(record);
      await h.stores.machines.save(profile);
      await h.pin(profile);
      h.pool.sessionCredentialCache.setKeyPassphrase(
        record.entry.id,
        _passphrase,
      );
      final failed = h.phase(profile, ConnectionPhase.error);
      h.pool.connectMachine(profile);
      final state = await failed;
      expect(state.error, _errorKind(HerdrTransportErrorKind.authDenied));
      expect(state.error!.message, contains('partialSuccess'));
      expect(state.error!.isRetryable, isFalse);
      expect(server.verifiedPublicKeySignatures, 1);
      expect(
        h.pool.sessionCredentialCache.keyPassphrase(record.entry.id),
        _passphrase,
      );
    },
  );

  test(
    'local unlock retries wrong passphrase in place and rejects stale answers',
    () async {
      final record = _record(encrypted);
      final server = MockSshServer(
        authMethods: ['publickey'],
        authorizedKey: encrypted.keyPair.toPublicKey(),
      );
      final h = _Harness(server);
      await h.start();
      final profile = h.profile(keyId: record.entry.id);
      await h.stores.keys.save(record);
      await h.stores.machines.save(profile);
      await h.pin(profile);
      final prompt = h.challenge(profile);
      h.pool.connectMachine(profile);
      final first = await prompt;
      expect(first.kind, CredentialKind.keyPassphrase);
      expect(server.connectionsAccepted, 0);
      final retry = h.challenge(profile);
      h.respond(first, _rejected, remember: true);
      final second = await retry;
      expect(second.requestId, greaterThan(first.requestId));
      expect(second.handshakeId, first.handshakeId);
      expect(second.errorMessage, contains('Incorrect passphrase'));
      expect(second.toString(), isNot(contains(_rejected)));
      expect(server.connectionsAccepted, 0);
      expect(
        h.pool.sessionCredentialCache.keyPassphrase(record.entry.id),
        isNull,
      );
      expect(
        (await h.stores.keys.getSecretRecord(record.entry.id))!
            .storedPassphrase,
        isNull,
      );
      h.respond(first, _passphrase, remember: true);
      expect(
        h.pool.stateFor(profile.id).credentialChallenge?.requestId,
        second.requestId,
      );
      final connected = h.phase(profile, ConnectionPhase.connected);
      final committed = h.pool.credentialCommits.first.timeout(_wait);
      h.respond(second, _passphrase, remember: true);
      await connected;
      await committed;
      expect(
        (await h.stores.keys.getSecretRecord(record.entry.id))!
            .storedPassphrase,
        _passphrase,
      );
    },
  );

  test('wrong saved passphrase bypass survives local pin invalidation, retry, and probe', () async {
    final record = _record(encrypted, storedPassphrase: _rejected);
    final server = MockSshServer(
      authMethods: ['publickey'],
      authorizedKey: encrypted.keyPair.toPublicKey(),
    );
    final h = _Harness(server);
    await h.start();
    final profile = h.profile(keyId: record.entry.id);
    await h.stores.keys.restoreRecord(record);
    await h.stores.machines.save(profile);
    final pin = await h.pin(profile);
    final failed = h.phase(profile, ConnectionPhase.error);
    h.pool.connectMachine(profile);
    final state = await failed;
    expect(state.error, _errorKind(HerdrTransportErrorKind.keyDecryptFailed));
    expect(state.keyDecryptIsWrongStoredPassphrase, isTrue);
    expect(state.error.toString(), isNot(contains(_rejected)));
    expect(server.connectionsAccepted, 0);

    final unlock = h.challenge(profile);
    h.pool.retryMachine(profile.id, bypassStoredPassphrase: true);
    final first = await unlock;
    expect(
      h.pool.sessionCredentialCache.bypassesDiskPassphrase(record.entry.id),
      isTrue,
    );
    final newUnlock = h.challenge(profile);
    await h.replacePin(pin, plain);
    final second = await newUnlock;
    expect(second.requestId, greaterThan(first.requestId));
    expect(server.connectionsAccepted, 0);
    h.respond(first, _passphrase);
    expect(
      h.pool.stateFor(profile.id).credentialChallenge?.requestId,
      second.requestId,
    );

    final probe = h.pool.startTestConnection(profile, isEditing: true);
    final probePrompt = await probe.credentialBridge.challenges.first.timeout(
      _wait,
    );
    expect(probePrompt.requestId, greaterThan(second.requestId));
    expect(probePrompt.correlationId, probe.probeId);
    probe.credentialBridge.respond(
      probePrompt.requestId,
      _passphrase,
      remember: true,
    );
    final staged = await probe.future.timeout(_wait);
    expect(staged.stagedKeyPassphrase, _passphrase);
    expect(staged.stagedRememberKeyPassphrase, isTrue);
    expect(staged.toString(), isNot(contains(_passphrase)));
    expect(
      (await h.stores.keys.getSecretRecord(record.entry.id))!.storedPassphrase,
      _rejected,
    );
    expect(
      h.pool.sessionCredentialCache.keyPassphrase(record.entry.id),
      isNull,
    );

    final connected = h.phase(profile, ConnectionPhase.connected);
    h.respond(second, _passphrase);
    await connected;
    await h.settleStores();
    expect(
      h.pool.sessionCredentialCache.bypassesDiskPassphrase(record.entry.id),
      isTrue,
    );
    expect(
      h.pool.sessionCredentialCache.keyPassphrase(record.entry.id),
      _passphrase,
    );
    final fromCache = await h.pool
        .startTestConnection(profile, isEditing: true)
        .future
        .timeout(_wait);
    expect(fromCache.stagedKeyPassphrase, isNull);
    expect(fromCache.stagedRememberKeyPassphrase, isNull);

    final override = await h.pool
        .startTestConnection(
          profile,
          isEditing: true,
          overrideKeyPassphrase: _passphrase,
        )
        .future
        .timeout(_wait);
    expect(override.stagedKeyPassphrase, _passphrase);
    await expectLater(
      h.pool
          .startTestConnection(profile, overrideKeyPassphrase: _rejected)
          .future,
      throwsA(_errorKind(HerdrTransportErrorKind.keyDecryptFailed)),
    );
    await h.settleStores();
    expect(
      h.pool.sessionCredentialCache.keyPassphrase(record.entry.id),
      _passphrase,
    );
    expect(
      (await h.stores.keys.getSecretRecord(record.entry.id))!.storedPassphrase,
      _rejected,
    );
  });

  for (final pause in [false, true]) {
    test(
      '${pause ? 'pause' : 'socket drop'} holds the prompt and submits on a new socket',
      () async {
        final server = _passwordServer();
        final h = _Harness(server);
        await h.start();
        final profile = h.profile();
        await h.stores.machines.save(profile);
        await h.pin(profile);
        final prompt = h.challenge(profile);
        h.pool.connectMachine(profile);
        final challenge = await prompt;
        expect(server.connectionsAccepted, 1);
        expect(server.authMethodsReceived, isEmpty);
        if (pause) {
          h.pool.setAppLifecycle(TransportAppLifecycle.paused);
        } else {
          server.dropConnections();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        final connected = h.phase(profile, ConnectionPhase.connected);
        h.respond(challenge, _password);
        if (pause) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          expect(server.connectionsAccepted, 1);
          expect(server.globalKeepaliveCount, 0);
          h.pool.setAppLifecycle(TransportAppLifecycle.resumed);
        }
        await connected;
        expect(server.connectionsAccepted, 2);
        expect(server.authMethodsReceived, ['password']);
      },
    );
  }

  test(
    'post-latch attempt rechecks TOFU and discards password on mismatch',
    () async {
      final server = _passwordServer();
      final h = _Harness(server);
      await h.start();
      final profile = h.profile();
      await h.stores.machines.save(profile);
      await h.pin(profile);
      final prompt = h.challenge(profile);
      h.pool.connectMachine(profile);
      final first = await prompt;
      h.pool.setAppLifecycle(TransportAppLifecycle.paused);
      server.hostKey = plain;
      h.pool.setAppLifecycle(TransportAppLifecycle.resumed);
      final mismatch = h.pool.hostKeyChallenges.first.timeout(_wait);
      h.respond(first, _password, remember: true);
      final tofu = await mismatch;
      expect(tofu.isMismatch, isTrue);
      expect(tofu.fingerprintSha256, plain.fingerprintSha256);
      expect(server.authMethodsReceived, isEmpty);
      expect(server.connectionsAccepted, 2);
      expect(h.pool.sessionCredentialCache.machinePassword(profile.id), isNull);
      expect(
        (await h.stores.passwords.getPassword(profile.id)).password,
        isNull,
      );

      final next = h.challenge(profile);
      await h.pool.respondToHostKeyChallenge(
        correlationId: tofu.correlationId,
        handshakeId: tofu.handshakeId,
        trust: true,
      );
      final second = await next;
      expect(second.requestId, greaterThan(first.requestId));
      expect(server.authMethodsReceived, isEmpty);
      expect(server.connectionsAccepted, 3);
      h.cancel(second);
    },
  );

  test('credential wait stops connect deadline and keepalive; cancel skips reconnect-all', () async {
    final server = _passwordServer();
    final h = _Harness(server);
    await h.start(withHerdr: false);
    final profile = h.profile();
    await h.stores.machines.save(profile);
    await h.pin(profile);
    final prompt = h.challenge(profile);
    h.pool.connectMachine(profile);
    final challenge = await prompt;
    h.pool.reconnectAll([profile]);
    await Future<void>.delayed(
      _classicConfig.connectTimeout + const Duration(milliseconds: 80),
    );
    expect(
      h.pool.stateFor(profile.id).phase,
      ConnectionPhase.awaitingCredential,
    );
    expect(
      h.pool.stateFor(profile.id).credentialChallenge?.requestId,
      challenge.requestId,
    );
    expect(server.connectionsAccepted, 1);
    expect(server.globalKeepaliveCount, 0);

    final disconnected = h.phase(profile, ConnectionPhase.disconnected);
    h.cancel(challenge);
    final state = await disconnected;
    expect(state.diagnosticsNote, 'credentialCancelled');
    expect(state.credentialChallenge, isNull);
    h.pool.reconnectAll([profile]);
    h.respond(challenge, _password, remember: true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.connectionsAccepted, 1);
    expect(server.authMethodsReceived, isEmpty);
    expect((await h.stores.passwords.getPassword(profile.id)).password, isNull);
  });

  test('matching pin keeps the active password callback', () async {
    final server = _passwordServer();
    final h = _Harness(server);
    await h.start();
    final profile = h.profile();
    await h.stores.machines.save(profile);
    final pin = await h.pin(profile);
    final prompt = h.challenge(profile);
    h.pool.connectMachine(profile);
    final challenge = await prompt;
    h.pool.invalidateHostKey(profile.hostPortKey, replacementPin: pin);
    final connected = h.phase(profile, ConnectionPhase.connected);
    h.respond(challenge, _password);
    await connected;
    expect(server.connectionsAccepted, 1);
    expect(server.authMethodsReceived, ['password']);
  });

  test(
    'rotating or forgetting a pin retires its live password challenge',
    () async {
      final server = _passwordServer();
      final h = _Harness(server);
      await h.start(withHerdr: false);
      final profile = h.profile();
      await h.stores.machines.save(profile);
      final pin = await h.pin(profile);
      final prompt = h.challenge(profile);
      h.pool.connectMachine(profile);
      final first = await prompt;

      final next = h.challenge(profile);
      final replacement = await h.replacePin(pin, plain);
      final second = await next;
      expect(second.requestId, greaterThan(first.requestId));
      expect(second.handshakeId, isNot(first.handshakeId));
      expect(server.connectionsAccepted, 2);
      h.respond(first, _password);
      expect(
        h.pool.stateFor(profile.id).credentialChallenge?.requestId,
        second.requestId,
      );
      expect(replacement.fingerprintSha256, plain.fingerprintSha256);
      expect(server.authMethodsReceived, isEmpty);

      final disconnected = h.phase(profile, ConnectionPhase.disconnected);
      expect(await h.pool.forgetHostKey(profile.hostPortKey), isTrue);
      final state = await disconnected;
      expect(state.intent, ConnectionIntent.userDisconnected);
      expect(state.credentialChallenge, isNull);
      h.respond(second, _password, remember: true);
      expect(server.authMethodsReceived, isEmpty);
    },
  );

  test('overlapping probe bridges route independently and only stage supplied credentials', () async {
    final server = _passwordServer();
    final h = _Harness(server);
    await h.start();
    final profile = h.profile(remember: true);
    await h.stores.machines.save(profile);
    await h.pin(profile);
    await h.stores.passwords.setPassword(profile.id, _password);
    h.pool.sessionCredentialCache.setMachinePassword(profile.id, _password);

    final silent = await h.pool
        .startTestConnection(profile, isEditing: true)
        .future
        .timeout(_wait);
    expect(silent.stagedPassword, isNull);
    expect(silent.stagedRememberPassword, isNull);
    final edited = profile.copyWith(username: 'new-operator');
    final changed = h.pool.startTestConnection(edited, isEditing: true);
    final explicitClear = h.pool.startTestConnection(
      profile,
      isEditing: true,
      suppressStoredAndCachedPassword: true,
    );
    final changedPrompt = changed.credentialBridge.challenges.first.timeout(
      _wait,
    );
    final clearPrompt = explicitClear.credentialBridge.challenges.first.timeout(
      _wait,
    );
    final first = await changedPrompt;
    final second = await clearPrompt;
    expect(first.correlationId, changed.probeId);
    expect(second.correlationId, explicitClear.probeId);
    expect(changed.credentialBridge.currentChallenge, same(first));
    expect(explicitClear.credentialBridge.currentChallenge, same(second));
    expect(first.requestId, isNot(second.requestId));
    changed.credentialBridge.respond(second.requestId, _rejected);

    final cancelled = expectLater(
      explicitClear.future,
      throwsA(_errorKind(HerdrTransportErrorKind.credentialCancelled)),
    );
    explicitClear.credentialBridge.cancel(second.requestId);
    changed.credentialBridge.respond(
      first.requestId,
      _password,
      remember: true,
    );
    await cancelled;
    final result = await changed.future.timeout(_wait);
    expect(result.stagedPassword, _password);
    expect(result.stagedRememberPassword, isTrue);
    expect(result.toString(), isNot(contains(_password)));
    expect(server.authMethodsReceived, ['password', 'password']);
    expect(
      (await h.stores.passwords.getPassword(profile.id)).password,
      _password,
    );
    expect(
      (await h.stores.machines.getMachine(profile.id))!.username,
      profile.username,
    );
  });

  test(
    'probe stages explicit override and first-use pin with zero store writes',
    () async {
      final server = _passwordServer();
      final h = _Harness(server);
      await h.start();
      final draft = h.profile(remember: true);
      final firstUse = h.pool.hostKeyChallenges.first.timeout(_wait);
      final probe = h.pool.startTestConnection(
        draft,
        overridePassword: _password,
      );
      final tofu = await firstUse;
      expect(tofu.correlationId, probe.probeId);
      expect(server.authMethodsReceived, isEmpty);
      await h.pool.respondToHostKeyChallenge(
        correlationId: tofu.correlationId,
        handshakeId: tofu.handshakeId,
        trust: true,
      );
      final result = await probe.future.timeout(_wait);
      expect(result.stagedPassword, _password);
      expect(result.stagedRememberPassword, isTrue);
      expect(result.pinStatus, TestConnectionPinStatus.stagedFirstUse);
      expect(await h.stores.pins.getPin(draft.hostPortKey), isNull);
      expect(await h.stores.machines.getMachine(draft.id), isNull);
      expect((await h.stores.passwords.getPassword(draft.id)).password, isNull);
      expect(h.pool.sessionCredentialCache.machinePassword(draft.id), isNull);
    },
  );

  for (final excessive in [false, true]) {
    test(
      '${excessive ? 'excessive KDF rounds' : 'structural key damage'} fails before TCP or prompting',
      () async {
        final profile = MachineProfile.validated(
          name: 'Never connected',
          host: '127.0.0.1',
          username: 'operator',
          authMode: AuthMode.privateKey,
          keyId: MachineProfile.generateUuidV4(),
        );
        final pem = excessive
            ? OpenSSHKeyPairs(
                cipherName: 'aes256-ctr',
                kdfName: 'bcrypt',
                kdfOptions: OpenSSHBcryptKdfOptions(Uint8List(16), 129),
                publicKeys: [plain.keyPair.toPublicKey().encode()],
                privateKeyBlob: Uint8List(16),
              ).toPem()
            : 'invalid key payload';
        final failed = Completer<MachineTransportState>();
        final events = <TransportEvent>[];
        late final MachineTransportActor actor;
        actor = MachineTransportActor(
          profile: profile,
          clientFactory: const Dartssh2ClientFactory(),
          emit: (event) {
            events.add(event);
            if (event is CredentialRequested) {
              actor.handleCredentialReply(
                CredentialReply(
                  correlationId: event.correlationId,
                  handshakeId: event.handshakeId,
                  lookupSeq: event.lookupSeq,
                  requestId: 1,
                  machineCredentialRevision: 0,
                  keyCredentialRevision: 0,
                  privateKeyPem: pem,
                  isEncrypted: true,
                  needsPrompt: true,
                ),
              );
            }
            if (event is ConnectionStateChanged &&
                event.state.phase == ConnectionPhase.error) {
              failed.complete(event.state);
            }
          },
        );
        addTearDown(actor.dispose);
        actor.connect();
        final state = await failed.future.timeout(_wait);
        expect(
          state.error,
          _errorKind(HerdrTransportErrorKind.keyDecryptFailed),
        );
        expect(state.keyDecryptIsWrongStoredPassphrase, isFalse);
        expect(state.error!.isRetryable, isFalse);
        expect(events.whereType<CredentialChallenge>(), isEmpty);
        expect(events.whereType<HostKeyPresented>(), isEmpty);
        expect(events.whereType<CredentialRejected>(), hasLength(1));
        expect(state.error.toString(), isNot(contains(pem)));
      },
    );
  }

  for (final cause in [
    'machine revision',
    'key revision',
    'profile',
    'generation',
    'write failure',
    'write failure with prior entry',
  ]) {
    test('post-auth commit handles $cause', () async {
      final stores = _Stores();
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: stores.pins,
        machineRepository: stores.machines,
        credentialRepository: stores.passwords,
        keyRepository: stores.keys,
        gateway: gateway,
      );
      addTearDown(pool.dispose);
      final key = cause == 'key revision' ? _record(encrypted) : null;
      if (key != null) await stores.keys.save(key);
      final profile = MachineProfile.validated(
        name: 'Saved profile',
        host: 'test.invalid',
        username: 'operator',
        authMode: key == null ? AuthMode.password : AuthMode.privateKey,
        keyId: key?.entry.id,
        rememberPassword: key != null,
      );
      await stores.machines.save(profile);
      final writeFailure = cause.startsWith('write failure');
      final priorPassword = cause.endsWith('prior entry') ? _rejected : null;
      if (priorPassword != null) {
        await stores.passwords.setPassword(profile.id, priorPassword);
      }

      final observed = pool.stateChanges.first.timeout(_wait);
      gateway.emitState(
        MachineTransportState(
          machineId: profile.id,
          phase: ConnectionPhase.connecting,
          connectionGeneration: 7,
        ),
      );
      await observed;
      if (cause == 'machine revision') await pool.clearSessionSecrets();
      if (key != null) pool.bumpKeyCredentialRevision(key.entry.id);
      if (cause == 'profile') {
        await stores.machines.save(profile.copyWith(username: 'edited'));
      }
      if (writeFailure) {
        stores.store.simulatedKeyWriteErrors[machinesStorageKey] =
            PlatformException(code: '-25308');
      }
      gateway.emit(
        CredentialsAuthenticated(
          correlationId: profile.id,
          handshakeId: 11,
          connectionGeneration: cause == 'generation' ? 5 : 7,
          expectedHostPortKey: profile.hostPortKey,
          expectedUsername: profile.username,
          expectedAuthMode: profile.authMode,
          expectedKeyId: key?.entry.id,
          expectedMachineCredentialRevision: 0,
          expectedKeyCredentialRevision: key == null ? null : 0,
          secret: key == null ? _password : _passphrase,
          rememberRequested: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await pool.storeLock.run(() async {});

      expect(
        (await stores.passwords.getPassword(profile.id)).password,
        priorPassword,
      );
      if (key != null) {
        expect(
          (await stores.keys.getSecretRecord(key.entry.id))!.storedPassphrase,
          isNull,
        );
        expect(pool.sessionCredentialCache.keyPassphrase(key.entry.id), isNull);
      } else {
        expect(
          (await stores.machines.getMachine(profile.id))!.rememberPassword,
          isFalse,
        );
        expect(
          pool.sessionCredentialCache.machinePassword(profile.id),
          writeFailure ? _password : isNull,
        );
      }
      expect(gateway.sentCommands.whereType<UpdateMachineProfile>(), isEmpty);
    });
  }

  for (final prompts in [
    [SSHUserInfoPrompt('Password and OTP:', false)],
    [SSHUserInfoPrompt('Password:', false), SSHUserInfoPrompt('Code:', false)],
  ]) {
    test(
      'private-key mode cannot fall back to ${prompts.length} keyboard prompts',
      () async {
        final record = _record(plain);
        final server = MockSshServer(
          authMethods: ['keyboard-interactive', 'password'],
          keyboardInteractiveRounds: [prompts],
          password: _password,
        );
        final h = _Harness(server);
        await h.start(withHerdr: false);
        final profile = h.profile(keyId: record.entry.id);
        await h.stores.keys.save(record);
        await h.stores.machines.save(profile);
        await h.pin(profile);
        final failed = h.phase(profile, ConnectionPhase.error);
        h.pool.connectMachine(profile);
        final state = await failed;
        expect(state.error, _errorKind(HerdrTransportErrorKind.authDenied));
        expect(state.error!.message, contains('public key'));
        expect(server.authMethodsReceived, ['publickey']);
        expect(server.keyboardInteractiveResponseCounts, isEmpty);
        expect(state.credentialChallenge, isNull);
      },
    );
  }
}
