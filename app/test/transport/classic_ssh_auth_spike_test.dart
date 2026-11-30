import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';

import '../support/mock_ssh_server.dart';

const _password = 'test-only-password';
const _passphrase = 'test-only-passphrase';
const _banner =
    'Authentication partially succeeded with password (partialSuccess: true)\n'
    'https://login.tailscale.com/a/example https://example.invalid/login';
const _deadline = Duration(seconds: 5);

final class _SpikeClient {
  _SpikeClient(
    SSHSocket socket, {
    String? password,
    List<SSHKeyPair>? identities,
  }) {
    client = SSHClient(
      socket,
      username: 'test-user',
      keepAliveInterval: null,
      identities: identities,
      onPasswordRequest: password == null
          ? null
          : () {
              if (_passwordAttempted || sawPartialSuccess) return null;
              _passwordAttempted = true;
              return password;
            },
      onUserInfoRequest: password == null
          ? null
          : (request) => _keyboardInteractive(request, password),
      onChangePasswordRequest: password == null
          ? null
          : (_) async {
              passwordChangeRequired = true;
              return null;
            },
      printTrace: (message) {
        final failure = _userauthFailure.firstMatch(message ?? '');
        if (failure != null) {
          final methods = failure.group(1)!.split(', ');
          _serverAdvertisedPassword = methods.contains('password');
        }
      },
      printDebug: (message) {
        if (message?.startsWith('Authentication partially succeeded with ') ??
            false) {
          sawPartialSuccess = true;
          unawaited(client.close());
        }
      },
    );
    addTearDown(client.close);
  }

  static final _userauthFailure = RegExp(
    r'^<- [^\r\n]+: SSH_Message_Userauth_Failure\(methodsLeft: \[([^\]]*)\], partialSuccess: (?:true|false)\)$',
  );
  static final _unsupportedPrompt = RegExp(
    r'otp|verification code|one-time|passcode|token|duo|authenticator|2fa',
    caseSensitive: false,
  );

  late final SSHClient client;
  bool _passwordAttempted = false;
  bool _keyboardInteractiveAttempted = false;
  bool _serverAdvertisedPassword = true;
  int _emptyKbdInfo = 0;
  bool rejectedMultiFactorPrompt = false;
  bool passwordChangeRequired = false;
  bool sawPartialSuccess = false;

  List<String>? _keyboardInteractive(
    SSHUserInfoRequest request,
    String password,
  ) {
    if (sawPartialSuccess) return null;
    final prompts = request.prompts;
    if (prompts.isEmpty) {
      if (_emptyKbdInfo >= 2) return null;
      _emptyKbdInfo++;
      return [];
    }
    if (prompts.length != 1 ||
        prompts.single.echo ||
        !prompts.single.promptText.toLowerCase().contains('password') ||
        _unsupportedPrompt.hasMatch(prompts.single.promptText)) {
      rejectedMultiFactorPrompt = true;
      return null;
    }
    if (_keyboardInteractiveAttempted ||
        (_passwordAttempted && _serverAdvertisedPassword)) {
      return null;
    }
    _keyboardInteractiveAttempted = true;
    return [password];
  }

  Future<void> get authenticated => client.authenticated.timeout(_deadline);

  Future<void> expectPartialSuccessAbort() async {
    try {
      await authenticated;
      fail('A partial authentication must never authenticate the client.');
    } on SSHAuthError catch (error) {
      // Check the independently recorded server decision before the close.
      expect(sawPartialSuccess, isTrue);
      expect(error, isA<SSHAuthAbortError>());
    }
    await client.done.timeout(_deadline);
  }
}

Future<_SpikeClient> _connect(
  MockSshServer server, {
  String? password,
  List<SSHKeyPair>? identities,
}) async {
  await server.start();
  addTearDown(server.close);
  final socket = await SSHSocket.connect(
    InternetAddress.loopbackIPv4.address,
    server.port,
    timeout: _deadline,
  );
  return _SpikeClient(socket, password: password, identities: identities);
}

void main() {
  const crypto = SshKeyCryptoService();

  group('Criterion 1 — Password and keyboard-interactive', () {
    test('password authenticates on an explicitly bound non-22 port', () async {
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      expect(port, isNot(22));

      final server = MockSshServer(
        bindPort: port,
        authMethods: const ['password', 'keyboard-interactive'],
        password: _password,
      );
      final connection = await _connect(server, password: _password);
      await connection.authenticated;
      expect(server.port, port);
      expect(server.succeededAuthMethod, 'password');
      expect(server.authMethodsReceived, ['password']);
    });

    for (final informational in [false, true]) {
      test(
        'PAM-only fallback authenticates (informational: $informational)',
        () async {
          final server = MockSshServer(
            authMethods: const ['keyboard-interactive'],
            password: _password,
            keyboardInteractiveRounds: [
              if (informational) [],
              [SSHUserInfoPrompt('Password:', false)],
            ],
          );
          final connection = await _connect(server, password: _password);
          await connection.authenticated;
          expect(server.succeededAuthMethod, 'keyboard-interactive');
          expect(server.authMethodsReceived, [
            'password',
            'keyboard-interactive',
          ]);
          expect(server.keyboardInteractiveResponseCounts, [
            if (informational) 0,
            1,
          ]);
        },
      );
    }

    test(
      'wrong password is not resent when password stays advertised',
      () async {
        final server = MockSshServer(
          authMethods: const ['password', 'keyboard-interactive'],
          password: 'a-different-test-password',
        );
        final connection = await _connect(server, password: _password);
        await expectLater(
          connection.authenticated,
          throwsA(isA<SSHAuthFailError>()),
        );
        expect(connection.rejectedMultiFactorPrompt, isFalse);
        expect(server.keyboardInteractiveResponseCounts, isEmpty);
        expect(server.succeededAuthMethod, isNull);
      },
    );

    for (final (label, prompts) in [
      ('OTP', [SSHUserInfoPrompt('Password or OTP:', false)]),
      ('echoed password', [SSHUserInfoPrompt('Password:', true)]),
      (
        'multi-prompt',
        [
          SSHUserInfoPrompt('Password:', false),
          SSHUserInfoPrompt('Verification code:', false),
        ],
      ),
    ]) {
      test('rejects $label without sending a PAM response', () async {
        final server = MockSshServer(
          authMethods: const ['keyboard-interactive'],
          password: _password,
          keyboardInteractiveRounds: [prompts],
        );
        final connection = await _connect(server, password: _password);
        await expectLater(
          connection.authenticated,
          throwsA(isA<SSHAuthFailError>()),
        );
        expect(connection.rejectedMultiFactorPrompt, isTrue);
        expect(server.keyboardInteractiveResponseCounts, isEmpty);
        expect(server.succeededAuthMethod, isNull);
      });
    }

    test('answers at most two informational PAM packets', () async {
      final server = MockSshServer(
        authMethods: const ['keyboard-interactive'],
        password: _password,
        keyboardInteractiveRounds: [
          [],
          [],
          [],
          [SSHUserInfoPrompt('Password:', false)],
        ],
      );
      final connection = await _connect(server, password: _password);
      await expectLater(
        connection.authenticated,
        throwsA(isA<SSHAuthFailError>()),
      );
      expect(connection.rejectedMultiFactorPrompt, isFalse);
      expect(server.keyboardInteractiveResponseCounts, [0, 0]);
    });

    test('partial password success closes before a second factor', () async {
      final server = MockSshServer(
        authMethods: const ['password', 'keyboard-interactive'],
        password: _password,
        partialSuccessMethod: 'password',
      );
      final connection = await _connect(server, password: _password);
      await connection.expectPartialSuccessAbort();
      expect(server.authMethodsReceived, ['password']);
      expect(server.succeededAuthMethod, isNull);
    });

    test('PASSWD_CHANGEREQ reaches the nullable change callback', () async {
      final server = MockSshServer(
        authMethods: const ['password'],
        password: _password,
        passwordChangeRequired: true,
      );
      final connection = await _connect(server, password: _password);
      await expectLater(
        connection.authenticated,
        throwsA(isA<SSHAuthFailError>()),
      );
      expect(connection.passwordChangeRequired, isTrue);
      expect(
        server.authMethodsReceived.where((method) => method == 'password'),
        hasLength(1),
      );
      expect(server.succeededAuthMethod, isNull);
    });
  });

  group('Criterion 2 — Public key', () {
    late SSHKeyPair ed25519;
    setUpAll(() async {
      final generated = await crypto.generateEd25519(passphrase: _passphrase);
      ed25519 = (await crypto.parse(
        generated.privateKeyPem,
        passphrase: _passphrase,
      )).keyPair;
    });

    test(
      'decrypted Ed25519 identity authenticates without callbacks',
      () async {
        expect(ed25519, isA<OpenSSHEd25519KeyPair>());
        final server = MockSshServer(
          authMethods: const ['publickey'],
          authorizedKey: ed25519.toPublicKey(),
        );
        final connection = await _connect(server, identities: [ed25519]);
        await connection.authenticated;
        expect(connection.client.onPasswordRequest, isNull);
        expect(connection.client.onUserInfoRequest, isNull);
        expect(server.authMethodsReceived, everyElement('publickey'));
        expect(server.verifiedPublicKeySignatures, 1);
        expect(server.succeededAuthMethod, 'publickey');
      },
    );

    test(
      'partial public-key success closes without offering the key again',
      () async {
        final server = MockSshServer(
          authMethods: const ['publickey'],
          authorizedKey: ed25519.toPublicKey(),
          partialSuccessMethod: 'publickey',
        );
        final connection = await _connect(server, identities: [ed25519]);
        await connection.expectPartialSuccessAbort();
        expect(server.authMethodsReceived, ['publickey']);
        expect(server.verifiedPublicKeySignatures, 1);
        expect(server.succeededAuthMethod, isNull);
      },
    );

    test(
      'checks the signature of a dynamically generated RSA identity',
      () async {
        final dir = await Directory.systemTemp.createTemp('herdr-rsa-spike-');
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}/identity.pem';
        final openssl = await Process.run('openssl', [
          'genrsa',
          '-traditional',
          '-out',
          path,
          '2048',
        ]);
        expect(openssl.exitCode, 0, reason: 'OpenSSL RSA generation failed');
        final key = (await crypto.parse(await File(path).readAsString()))
            .keyPair;
        final server = MockSshServer(
          authMethods: const ['publickey'],
          authorizedKey: key.toPublicKey(),
        );
        final connection = await _connect(server, identities: [key]);
        await connection.authenticated;
        expect(server.verifiedPublicKeySignatures, 1);
        expect(server.succeededAuthMethod, 'publickey');
      },
    );
  });

  group('Criterion 3 — Classic SSH banners', () {
    test('password ignores URLs and partial-success text', () async {
      final server = MockSshServer(
        authMethods: const ['password'],
        password: _password,
        holdUserauthBanner: _banner,
      );
      final connection = await _connect(server, password: _password);
      await connection.authenticated;
      expect(connection.sawPartialSuccess, isFalse);
      expect(server.succeededAuthMethod, 'password');
    });

    test('public key ignores URLs and partial-success text', () async {
      final key = (await crypto.generateEd25519()).keyPair;
      final server = MockSshServer(
        authMethods: const ['publickey'],
        authorizedKey: key.toPublicKey(),
        holdUserauthBanner: _banner,
      );
      final connection = await _connect(server, identities: [key]);
      await connection.authenticated;
      expect(connection.sawPartialSuccess, isFalse);
      expect(server.succeededAuthMethod, 'publickey');
    });
  });
}
