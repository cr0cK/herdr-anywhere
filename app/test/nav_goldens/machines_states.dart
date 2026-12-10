/// NAV.html states of the `/machines`, `/keys` and Host Details families,
/// built from the app's own screens with the existing fakes.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/key_detail_screen.dart';
import 'package:herdr_anywhere/src/machines/key_file_picker.dart';
import 'package:herdr_anywhere/src/machines/key_import_screen.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import '../machines/test_harness.dart';
import 'feed_states.dart' show goldenSnapshots, serveSessionSnapshots;
import 'shot.dart';

const _fp1 = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const _fp2 = 'SHA256:9xR4mN2qV8pL0wT5kY1bF7cZ3hD6gJ8sE4uA2vP1nM0';

String _uuid(int n) =>
    '$n$n$n$n$n$n$n$n-$n$n$n$n-4$n$n$n-8$n$n$n-$n$n$n$n$n$n$n$n$n$n$n$n';

MachineProfile _m(
  int n,
  String name,
  String host,
  String user, {
  AuthMode auth = AuthMode.tailscaleSsh,
  int port = 22,
  String? keyId,
  bool remember = false,
  String? session,
  bool autoConnect = false,
}) => MachineProfile(
  id: _uuid(n),
  name: name,
  host: host,
  port: port,
  username: user,
  authMode: auth,
  keyId: keyId,
  rememberPassword: remember,
  sessionName: session,
  autoConnect: autoConnect,
  createdAt: DateTime.utc(2026, 11, 22),
);

String _encode(List<MachineProfile> machines) => jsonEncode({
  'schemaVersion': 1,
  'machines': machines.map((m) => m.toJson()).toList(),
  'quarantined': const <Object?>[],
});

String _encodePins(List<KnownHostPin> pins) => jsonEncode({
  'schemaVersion': 1,
  'nextPinRevision': pins.length + 1,
  'pins': pins.map((p) => p.toJson()).toList(),
  'quarantined': const <Object?>[],
});

ParsedSshKey? _key;
ParsedSshKey? _encKey;
const _encPass = 'correct-horse-battery';

/// Generated once in `setUpAll` (key generation needs real async).
Future<void> prepareKey() async {
  const crypto = SshKeyCryptoService();
  _key = await crypto.generateEd25519();
  _encKey = await crypto.generateEd25519(passphrase: _encPass);
}

Future<ParsedSshKey> _sshKey(WidgetTester t) async => _key!;

/// Mounts the real `MyApp` on [route] for [harness].
Future<void> _app(
  WidgetTester t,
  MachineUiHarness harness,
  String route,
  Size size,
  Brightness b,
) => pumpShot(t, harness.buildApp(initialRoute: route), size, b);

Finder _label(String l) => find.descendant(
  of: find.widgetWithText(HerdrTextField, l),
  matching: find.byType(TextFormField),
);

Future<void> _enter(WidgetTester t, String label, String v) async {
  await t.ensureVisible(_label(label));
  await t.enterText(_label(label), v);
  await t.pumpAndSettle();
}

/// Scrolls the form back to its top (`ensureVisible` scrolled it down).
Future<void> _toTop(WidgetTester t) async {
  for (final s in t.stateList<ScrollableState>(find.byType(Scrollable))) {
    s.position.jumpTo(0);
  }
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.tap(f);
  await t.pumpAndSettle();
}

/// Tap then a bounded pump (a spinner keeps `pumpAndSettle` from returning).
Future<void> _tapPump(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.tap(f);
  await t.pump(const Duration(milliseconds: 400));
  await t.pump(const Duration(milliseconds: 400));
}

Future<MachineUiHarness> _harnessWith(
  WidgetTester t, {
  List<MachineProfile> hosts = const [],
  List<KnownHostPin> pins = const [],
}) async {
  final h = MachineUiHarness(
    initialKv: {
      if (hosts.isNotEmpty) machinesStorageKey: _encode(hosts),
      if (pins.isNotEmpty) knownHostsStorageKey: _encodePins(pins),
    },
  );
  await h.controller.initialize();
  return h;
}

SshKeyEntry _entry(ParsedSshKey key, int n, String name, {bool enc = false}) =>
    SshKeyEntry(
      id: _uuid(n),
      name: name,
      keyType: key.keyType,
      fingerprintSha256: key.fingerprintSha256,
      publicKeyAuthorized: key.publicKeyAuthorized,
      isEncrypted: enc,
      hasStoredPassphrase: enc,
      origin: SshKeyOrigin.generatedEd25519,
      createdAt: DateTime.utc(2026, 11, 30, 14, 5),
    );

Future<MachineUiHarness> _withKeys(
  WidgetTester t,
  List<(int, String)> keys, {
  List<MachineProfile> hosts = const [],
  List<KnownHostPin> pins = const [],
  bool encrypted = false,
}) async {
  final key = encrypted ? _encKey! : await _sshKey(t);
  final h = MachineUiHarness(
    initialKv: {
      if (hosts.isNotEmpty) machinesStorageKey: _encode(hosts),
      if (pins.isNotEmpty) knownHostsStorageKey: _encodePins(pins),
    },
  );
  await t.runAsync(() async {
    for (final k in keys) {
      await SecureKeyRepository(store: h.kvStore).restoreRecord(
        SshKeyRecord(
          entry: _entry(key, k.$1, k.$2, enc: encrypted),
          privateKeyPem: key.privateKeyPem,
          storedPassphrase: encrypted ? _encPass : null,
        ),
      );
    }
  });
  await h.controller.initialize();
  return h;
}

/// The machines the mockup lists on SSH-MACHINES.
List<MachineProfile> _sevenHosts() => [
  _m(1, 'MacBook Pro M3', 'mbp-m3.tail91a.ts.net', 'alexis'),
  _m(2, 'Linux Devbox', 'linux-dev.tail91a.ts.net', 'alexis'),
  _m(
    3,
    'Prod API',
    'prod.example.com',
    'alice',
    auth: AuthMode.privateKey,
    port: 2222,
    keyId: _uuid(9),
  ),
  _m(
    4,
    'Staging Box',
    '10.24.8.15',
    'deploy',
    auth: AuthMode.password,
    port: 2222,
  ),
  _m(5, 'Build Rig', 'build-rig.tail91a.ts.net', 'alexis'),
  _m(
    6,
    'Bastion EU',
    'bastion.example.com',
    'ci',
    auth: AuthMode.privateKey,
    port: 2222,
    keyId: _uuid(9),
  ),
  _m(7, 'Homelab', '100.88.14.9', 'alexis'),
];

MachineTransportState _st(
  int n,
  ConnectionPhase p, {
  Duration? rtt,
  String? v,
  HerdrTransportError? e,
  HostKeyMismatchDetails? mm,
  AuthCheckState? ac,
  CredentialChallenge? cc,
}) => MachineTransportState(
  machineId: _uuid(n),
  phase: p,
  connectionGeneration: 1,
  intent: ConnectionIntent.manualActive,
  lastPingRtt: rtt,
  serverVersion: v,
  error: e,
  mismatchDetails: mm,
  authCheck: ac,
  credentialChallenge: cc,
);

MachineTransportState _connected(int n, int ms) => _st(
  n,
  ConnectionPhase.connected,
  rtt: Duration(milliseconds: ms),
  v: '0.9.0',
);
MachineTransportState _cred(
  int n, {
  CredentialKind kind = CredentialKind.password,
  String? err,
}) => _st(
  n,
  ConnectionPhase.awaitingCredential,
  cc: CredentialChallenge(
    correlationId: _uuid(n),
    handshakeId: 2,
    requestId: 1,
    kind: kind,
    allowRemember: true,
    keyId: _uuid(9),
    keyName: 'prod-ed25519',
    keyFingerprint: kind == CredentialKind.keyPassphrase ? _fp1 : null,
    errorMessage: err,
  ),
);
MachineTransportState _authCheck(int n) => _st(
  n,
  ConnectionPhase.awaitingAuthCheck,
  ac: AuthCheckState(
    handshakeId: 3,
    authUrl: 'https://login.tailscale.com/a/abc123',
    startedAt: DateTime.utc(2026, 11, 24),
  ),
);
MachineTransportState _decryptErr(int n) => _st(
  n,
  ConnectionPhase.error,
  e: const HerdrTransportError(
    kind: HerdrTransportErrorKind.keyDecryptFailed,
    message: 'Passphrase rejected',
    isRetryable: false,
  ),
);
MachineTransportState _mismatch(int n) => _st(
  n,
  ConnectionPhase.error,
  e: const HerdrTransportError(
    kind: HerdrTransportErrorKind.hostKeyMismatch,
    message: 'Mismatch',
    isRetryable: false,
  ),
  mm: HostKeyMismatchDetails(
    keyType: 'ssh-ed25519',
    fingerprintSha256: _fp2,
    expectedPinVersion: 1,
    hostPortKey: '100.88.14.9:22',
    previousKeyType: 'ssh-ed25519',
    previousFingerprintSha256: _fp1,
    previousTrustedAt: DateTime.utc(2026, 11, 22),
  ),
);

/// Host Details of host [n], optionally with its transport [state].
Future<MachineUiHarness> _details(
  WidgetTester t,
  Size size,
  Brightness b,
  int n, {
  MachineTransportState? state,
  List<KnownHostPin> pins = const [],
  bool keys = false,
}) async {
  final hosts = _sevenHosts();
  final h = keys
      ? await _withKeys(t, [(9, 'prod-ed25519')], hosts: hosts, pins: pins)
      : await _harnessWith(t, hosts: hosts, pins: pins);
  await _app(t, h, '/machines/${_uuid(n)}/diagnostics', size, b);
  if (state != null) {
    h.gateway.emitState(state);
    await t.pumpAndSettle();
  }
  return h;
}

/// Opens the security modal on the mounted Host Details of host [n].
Future<void> _openModal(
  WidgetTester t,
  MachineUiHarness h,
  int n, {
  bool mismatch = false,
}) async {
  unawaited(
    showMachineSecurityModal(
      context: t.element(find.byType(MachineDiagnosticsScreen)),
      controller: h.controller,
      machine: h.controller.machineById(_uuid(n))!,
      openedFromMismatchError: mismatch,
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _fillTailscale(WidgetTester t) async {
  await _enter(t, 'Display Name', 'Mac Studio');
  await _enter(t, 'Tailscale Host', 'studio.tail91a.ts.net');
  await _enter(t, 'SSH Username', 'alexis');
}

Future<void> _fillPassword(
  WidgetTester t, {
  String pw = 'correct-horse-battery',
}) async {
  await _tap(t, find.text('PASSWORD'));
  await _enter(t, 'Display Name', 'Staging Box');
  await _enter(t, 'Host / IP', '10.24.8.15');
  await _enter(t, 'Port', '2222');
  await _enter(t, 'SSH Username', 'deploy');
  await _enter(t, 'SSH Password', pw);
}

void _probe(MachineUiHarness h, {required bool ok, bool challenge = true}) {
  h.gateway.onCommand = (cmd, gw) {
    if (cmd is TestConnection) {
      if (ok && challenge) {
        gw.emit(
          HostKeyChallenge(
            correlationId: cmd.probeId,
            handshakeId: cmd.handshakeId,
            hostPortKey: cmd.profile.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            isMismatch: false,
            isProbe: true,
          ),
        );
      } else {
        gw.emit(
          TestConnectionCompleted(
            probeId: cmd.probeId,
            handshakeId: cmd.handshakeId,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.authDenied,
              message: 'SSH password authentication failed for deploy@10.24.8.15:2222. Verify username, password, and server PasswordAuthentication.',
              isRetryable: false,
            ),
          ),
        );
      }
    } else if (cmd is RespondHostKey && cmd.trust) {
      gw.emit(
        TestConnectionCompleted(
          probeId: cmd.correlationId,
          handshakeId: cmd.handshakeId,
          result: TestConnectionResult(
            probeId: cmd.correlationId,
            handshakeId: cmd.handshakeId,
            serverVersion: '0.9.0',
            protocolVersion: 22,
            capabilities: const ServerCapabilities(liveHandoff: true),
            pingRtt: const Duration(milliseconds: 18),
            bridgeTool: BridgeTool.python3,
            resolvedSocketPath: '~/.config/herdr/herdr.sock',
            hostPortKey: 'studio.tail91a.ts.net:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            pinStatus: TestConnectionPinStatus.stagedFirstUse,
          ),
        ),
      );
    }
  };
}

final machineStates = <NavState>[
  NavState('SSH-EMPTY', portrait, (t, b, sz) async {
    await _app(t, await _harnessWith(t), '/machines', sz, b);
  }),
  NavState('SSH-MACHINES', portrait, (t, b, sz) async {
    final h = await _harnessWith(t, hosts: _sevenHosts());
    h.coordinator.sessionCredentialCache
      ..setMachinePassword(_uuid(4), 'pw')
      ..setKeyPassphrase('k', 'pp');
    final snaps = goldenSnapshots();
    serveSessionSnapshots(h.gateway, {
      for (final n in snaps.keys) _uuid(n): snaps[n]!,
    });
    await _app(t, h, '/machines', sz, b);
    for (final s in [
      _connected(1, 18),
      _connected(2, 24),
      _connected(3, 21),
      _cred(4),
      _authCheck(5),
      _decryptErr(6),
      _mismatch(7),
    ]) {
      h.gateway.emitState(s);
    }
    // The session sync of the hosts that have one: `!2` and `BLK` on Linux Devbox.
    for (final n in snaps.keys) {
      h.gateway.emit(
        SessionSyncBoundary(
          machineId: _uuid(n),
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
    }
    // Wait for the rendered sync result (the chip), not a fixed step count.
    final blk = find.byWidgetPredicate(
      (w) => w is HerdrChip && w.label == 'BLK' && w.value == '2',
    );
    for (var i = 0; i < 400 && blk.evaluate().isEmpty; i++) {
      await Future<void>.microtask(() {});
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(blk, findsOneWidget, reason: 'session sync never rendered');
    await t.pumpAndSettle();
  }),
  NavState('SSH-FORM', portrait, (t, b, sz) async {
    await _app(t, await _harnessWith(t), '/machines/new', sz, b);
    await _fillTailscale(t);
    await _toTop(t);
  }),
  NavState('AUT-FORM-KEY', portrait, (t, b, sz) async {
    final h = await _withKeys(t, [(9, 'prod-ed25519')]);
    await pumpShot(
      t,
      themed(
        b,
        MachineFormScreen(controller: h.controller, initialKeyId: _uuid(9)),
      ),
      sz,
      b,
    );
    await _tap(t, find.text('KEY'));
    await _enter(t, 'Display Name', 'Prod API');
    await _enter(t, 'Host / IP', 'prod.example.com');
    await _enter(t, 'Port', '22');
    await _enter(t, 'SSH Username', 'alice');
    await _toTop(t);
  }),
  NavState('AUT-FORM-PASSWORD', portrait, (t, b, sz) async {
    await _app(t, await _harnessWith(t), '/machines/new', sz, b);
    await _fillPassword(t);
    await _toTop(t);
  }),
  NavState('AUT-FORM-PASSWORD-EDIT', portrait, (t, b, sz) async {
    final host = _m(
      8,
      'Build Cache',
      'cache.internal',
      'runner',
      auth: AuthMode.password,
      port: 2222,
      remember: true,
      session: 'default',
      autoConnect: true,
    );
    final h = MachineUiHarness(
      initialKv: {
        machinesStorageKey: _encode([host]),
        knownHostsStorageKey: _encodePins([
          KnownHostPin(
            hostPortKey: host.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            version: 1,
            trustedAt: DateTime.utc(2026, 11, 22),
          ),
        ]),
      },
    );
    await t.runAsync(() async {
      await SecureCredentialRepository(store: h.kvStore)
          .setPassword(host.id, 'secret');
    });
    await h.controller.initialize();
    await pumpShot(
      t,
      themed(
        b,
        MachineFormScreen(controller: h.controller, existingProfile: host),
      ),
      sz,
      b,
    );
  }),
  NavState('SSH-FORM-TEST-OK', portrait, (t, b, sz) async {
    final h = await _harnessWith(t);
    _probe(h, ok: true);
    await _app(t, h, '/machines/new', sz, b);
    await _fillTailscale(t);
    await _tapPump(t, find.widgetWithText(OutlinedButton, 'TEST CONNECTION'));
    await _tapPump(t, find.widgetWithText(FilledButton, 'Trust & Connect'));
    await _toTop(t);
  }),
  NavState('AUT-FORM-TEST-ERROR', portrait, (t, b, sz) async {
    final h = await _harnessWith(t);
    _probe(h, ok: false);
    await _app(t, h, '/machines/new', sz, b);
    await _fillPassword(t, pw: 'incorrect-password');
    await _tap(t, find.widgetWithText(OutlinedButton, 'TEST CONNECTION'));
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    await _toTop(t);
  }),
  NavState('SSH-TOFU-FIRST', portrait, (t, b, sz) async {
    final h = await _harnessWith(t);
    _probe(h, ok: true);
    await _app(t, h, '/machines/new', sz, b);
    await _fillTailscale(t);
    await _tapPump(t, find.widgetWithText(OutlinedButton, 'TEST CONNECTION'));
  }),
  NavState('SSH-TOFU-MISMATCH', portrait, (t, b, sz) async {
    final h = await _details(t, sz, b, 7, state: _mismatch(7));
    await _openModal(t, h, 7, mismatch: true);
  }),
  NavState('SSH-AUTH-CHECK', portrait, (t, b, sz) async {
    final h = await _details(t, sz, b, 1, state: _authCheck(1));
    await _openModal(t, h, 1);
  }),
  NavState('SSH-AUTH-VERIFYING', portrait, (t, b, sz) async {
    final h = await _details(t, sz, b, 1, state: _authCheck(1));
    await _openModal(t, h, 1);
    h.gateway.emitState(_st(1, ConnectionPhase.connecting));
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 300));
  }),
  NavState('AUT-CRED-PASSWORD', portrait, (t, b, sz) async {
    final h = await _details(t, sz, b, 4, state: _cred(4));
    await _openModal(t, h, 4);
  }),
  NavState('AUT-CRED-PASSPHRASE', portrait, (t, b, sz) async {
    final h = await _details(
      t,
      sz,
      b,
      6,
      state: _cred(6, kind: CredentialKind.keyPassphrase),
      keys: true,
    );
    await _openModal(t, h, 6);
  }),
  NavState('AUT-CRED-ERROR', portrait, (t, b, sz) async {
    final h = await _details(
      t,
      sz,
      b,
      6,
      state: _cred(
        6,
        kind: CredentialKind.keyPassphrase,
        err: 'Incorrect passphrase — please try again',
      ),
      keys: true,
    );
    await _openModal(t, h, 6);
  }),
  NavState('SSH-DIAG-OK', portrait, (t, b, sz) async {
    await _details(
      t,
      sz,
      b,
      1,
      state: _connected(1, 18),
      pins: [
        KnownHostPin(
          hostPortKey: 'mbp-m3.tail91a.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp1,
          version: 1,
          trustedAt: DateTime.utc(2026, 11, 22),
        ),
      ],
    );
  }),
  NavState('SSH-DIAG-DISC', portrait, (t, b, sz) async {
    await _details(t, sz, b, 2);
  }),
  NavState('SSH-DIAG-CRED', portrait, (t, b, sz) async {
    await _details(t, sz, b, 4, state: _cred(4));
  }),
  NavState('SSH-DIAG-ERR', portrait, (t, b, sz) async {
    await _details(
      t,
      sz,
      b,
      7,
      state: _mismatch(7),
      pins: [
        KnownHostPin(
          hostPortKey: '100.88.14.9:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp1,
          version: 1,
          trustedAt: DateTime.utc(2026, 11, 22),
        ),
      ],
    );
  }),
  NavState('AUT-DIAG-CONNECTED', portrait, (t, b, sz) async {
    await _details(
      t,
      sz,
      b,
      3,
      state: _connected(3, 21),
      keys: true,
      pins: [
        KnownHostPin(
          hostPortKey: 'prod.example.com:2222',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp1,
          version: 1,
          trustedAt: DateTime.utc(2026, 11, 22),
        ),
      ],
    );
  }),
  NavState('AUT-DIAG-ERROR', portrait, (t, b, sz) async {
    await _details(t, sz, b, 6, state: _decryptErr(6), keys: true);
  }),
  NavState('AUT-KEYS-EMPTY', portrait, (t, b, sz) async {
    await _app(t, await _harnessWith(t), '/keys', sz, b);
  }),
  NavState('AUT-KEYS-LIST', portrait, (t, b, sz) async {
    final h = await _withKeys(t, [
      (9, 'prod-ed25519'),
      (8, 'bastion-rsa'),
      (7, 'staging-ed25519'),
    ], hosts: _sevenHosts());
    h.coordinator.sessionCredentialCache.setKeyPassphrase('k', 'pp');
    await _app(t, h, '/keys', sz, b);
  }),
  NavState('AUT-KEYS-CORRUPT', portrait, (t, b, sz) async {
    final h = MachineUiHarness(initialKv: {keysStorageKey: '{corrupt'});
    await h.controller.initialize();
    h.pool.sessionCredentialCache.setKeyPassphrase('k', 'pp');
    await _app(t, h, '/keys', sz, b);
  }),
  NavState('AUT-KEYS-LOCKED', portrait, (t, b, sz) async {
    final h = MachineUiHarness();
    h.kvStore.simulatedKeyReadErrors[keysStorageKey] = PlatformException(
      code: 'keystore locked',
    );
    await h.controller.initialize();
    h.pool.sessionCredentialCache.setKeyPassphrase('k', 'pp');
    await _app(t, h, '/keys', sz, b);
  }),
  NavState('AUT-KEY-GENERATE', portrait, (t, b, sz) async {
    await _app(t, await _harnessWith(t), '/keys/generate', sz, b);
  }),
  NavState('AUT-KEY-GENERATED', portrait, (t, b, sz) async {
    final h = await _withKeys(t, [(9, 'edge-ed25519')]);
    await pumpShot(
      t,
      themed(
        b,
        KeyDetailScreen(
          controller: h.controller,
          keyId: _uuid(9),
          justGenerated: true,
        ),
      ),
      sz,
      b,
    );
  }),
  NavState('AUT-KEY-IMPORT-PASTE', portrait, (t, b, sz) async {
    await _app(t, await _harnessWith(t), '/keys/import', sz, b);
    await t.enterText(_label('Key Name'), 'staging-ed25519');
    await t.enterText(_label('Private Key PEM'), _encKey!.privateKeyPem);
    await t.pumpAndSettle();
    expect(
      find.text('Passphrase'),
      findsOneWidget,
      reason: 'detected encrypted',
    );
    await t.enterText(_label('Passphrase'), _encPass);
    // NAV.html shows no focus and the PEM from its start.
    final pem = find.descendant(
      of: _label('Private Key PEM'),
      matching: find.byType(Scrollable),
    );
    if (pem.evaluate().isNotEmpty) {
      t.state<ScrollableState>(pem.first).position.jumpTo(0);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
  }),
  NavState('AUT-KEY-IMPORT-FILE', portrait, (t, b, sz) async {
    final h = await _harnessWith(t);
    final bytes = Uint8List.fromList(utf8.encode(_encKey!.privateKeyPem));
    await pumpShot(
      t,
      themed(
        b,
        KeyImportScreen(
          controller: h.controller,
          picker: _FixedPicker((name: 'id_ed25519', bytes: bytes)),
          startWithFile: true,
        ),
      ),
      sz,
      b,
    );
    await _tap(t, find.text('CHOOSE KEY FILE'));
    expect(find.text('ENCRYPTED'), findsOneWidget, reason: 'file selected');
    await t.enterText(_label('Key Name'), 'id_ed25519');
    await t.enterText(_label('Passphrase'), _encPass);
    // NAV.html:983 shows the remember switch OFF.
    await _tap(t, find.byType(HerdrSwitch));
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
  }),
  NavState('AUT-KEY-IMPORT-ERROR', portrait, (t, b, sz) async {
    final h = await _harnessWith(t);
    await _app(t, h, '/keys/import', sz, b);
    await t.enterText(_label('Key Name'), 'legacy-sec1-ec');
    final field = find.descendant(
      of: find.widgetWithText(HerdrTextField, 'Private Key PEM'),
      matching: find.byType(EditableText),
    );
    await t.enterText(
      field,
      '-----BEGIN EC PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n\nAAAA\n-----END EC PRIVATE KEY-----',
    );
    await t.pumpAndSettle();
    await _tap(t, find.text('VERIFY & SAVE KEY'));
  }),
  NavState('AUT-KEY-DETAIL', portrait, (t, b, sz) async {
    final h = await _withKeys(
      t,
      [(9, 'prod-ed25519')],
      hosts: _sevenHosts(),
      encrypted: true,
    );
    await _app(t, h, '/keys/${_uuid(9)}', sz, b);
  }),
  NavState('AUT-DELETE-KEY-CONFIRM', portrait, (t, b, sz) async {
    final h = await _withKeys(t, [(9, 'staging-ed25519')]);
    await _app(t, h, '/keys/${_uuid(9)}', sz, b);
    await _tap(t, find.text('DELETE KEY'));
  }),
  NavState('AUT-DELETE-KEY-IN-USE', portrait, (t, b, sz) async {
    final h = await _withKeys(t, [(9, 'prod-ed25519')], hosts: _sevenHosts());
    await _app(t, h, '/keys/${_uuid(9)}', sz, b);
    await _tap(t, find.text('DELETE KEY'));
  }),
];

/// A picker that always returns [file] (the selected key file of the golden).
final class _FixedPicker implements KeyFilePicker {
  _FixedPicker(this.file);
  final PickedKeyFile file;

  @override
  Future<PickedKeyFile?> pick() async => file;
}
