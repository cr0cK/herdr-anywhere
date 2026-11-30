/// Thin abstraction over `dartssh2`'s `SSHClient` and `SSHSession` so
/// `MachineTransportActor` runs identically against live `dartssh2` (and our
/// in-process mock SSH server) as well as deterministic unit-test doubles.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

/// Handle to an active SSH `exec` channel.
abstract interface class HerdrSshExecChannel {
  Stream<Uint8List> get stdout;
  Stream<Uint8List> get stderr;
  StreamSink<Uint8List> get stdin;
  Future<void> get done;
  int? get exitCode;
  void close();
}

/// Handle to an active multiplexed SSH client connection.
abstract interface class HerdrSshClient {
  Future<void> get authenticated;
  Future<void> get done;
  bool get isClosed;
  bool get sawPartialSuccess;
  bool get rejectedMultiFactorPrompt;
  bool get passwordChangeRequired;
  Future<HerdrSshExecChannel> execute(String command);
  Future<void> ping();
  Future<void> close();
}

/// Factory creating [HerdrSshClient] connections.
abstract interface class HerdrSshClientFactory {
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
  });
}

/// Production [HerdrSshClientFactory] backed by `package:dartssh2`.
///
/// Keepalive probes are managed by the transport actor.
final class Dartssh2ClientFactory implements HerdrSshClientFactory {
  const Dartssh2ClientFactory();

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
  }) async {
    final socket = await SSHSocket.connect(host, port, timeout: tcpTimeout);
    final auth = _ClassicAuthHandshake();
    final resolvePassword = requestPassword ?? () => null;
    late final SSHClient client;
    client = SSHClient(
      socket,
      username: username,
      onVerifyHostKey: onVerifyHostKey,
      onUserauthBanner: authMode == AuthMode.tailscaleSsh
          ? onUserauthBanner
          : null,
      onPasswordRequest: authMode == AuthMode.password
          ? () => auth.password(resolvePassword)
          : null,
      onUserInfoRequest: authMode == AuthMode.password
          ? (request) => auth.keyboardInteractive(request, resolvePassword)
          : null,
      onChangePasswordRequest: authMode == AuthMode.password
          ? (_) async {
              auth.passwordChangeRequired = true;
              return null;
            }
          : null,
      identities: authMode == AuthMode.privateKey ? identities : null,
      hostbasedIdentities: null,
      keepAliveInterval: null,
      printTrace: authMode == AuthMode.password ? auth.inspectFailure : null,
      printDebug: authMode == AuthMode.tailscaleSsh
          ? null
          : (message) {
              // dartssh2 also logs server banners. The exact prefix is local
              // to its USERAUTH_FAILURE handler and cannot come from a banner.
              if (message?.startsWith(
                    'Authentication partially succeeded with ',
                  ) ??
                  false) {
                auth.sawPartialSuccess = true;
                unawaited(client.close());
              }
            },
    );
    return _Dartssh2Client(client, auth);
  }
}

final class _ClassicAuthHandshake {
  static final _failure = RegExp(
    r'^<- [^\r\n]+: SSH_Message_Userauth_Failure\(methodsLeft: \[([^\]]*)\], partialSuccess: (?:true|false)\)$',
  );
  static final _secondFactor = RegExp(
    r'otp|verification code|one-time|passcode|token|duo|authenticator|2fa',
    caseSensitive: false,
  );

  bool _passwordAttempted = false;
  bool _keyboardInteractiveAttempted = false;
  bool _serverAdvertisedPassword = true;
  int _emptyKbdInfo = 0;
  bool sawPartialSuccess = false;
  bool rejectedMultiFactorPrompt = false;
  bool passwordChangeRequired = false;

  void inspectFailure(String? message) {
    final match = _failure.firstMatch(message ?? '');
    if (match != null) {
      _serverAdvertisedPassword = match
          .group(1)!
          .split(', ')
          .contains('password');
    }
  }

  FutureOr<String?> password(FutureOr<String?> Function() getPassword) {
    if (_passwordAttempted || sawPartialSuccess || passwordChangeRequired) {
      return null;
    }
    _passwordAttempted = true;
    return getPassword();
  }

  Future<List<String>?> keyboardInteractive(
    SSHUserInfoRequest request,
    FutureOr<String?> Function() getPassword,
  ) async {
    if (sawPartialSuccess || passwordChangeRequired) return null;
    final prompts = request.prompts;
    if (prompts.isEmpty) {
      if (_emptyKbdInfo >= 2) return null;
      _emptyKbdInfo++;
      return const [];
    }
    if (prompts.length != 1 ||
        prompts.single.echo ||
        !prompts.single.promptText.toLowerCase().contains('password') ||
        _secondFactor.hasMatch(prompts.single.promptText)) {
      rejectedMultiFactorPrompt = true;
      return null;
    }
    if (_keyboardInteractiveAttempted ||
        (_passwordAttempted && _serverAdvertisedPassword)) {
      return null;
    }
    _keyboardInteractiveAttempted = true;
    final secret = await getPassword();
    return secret == null ? null : [secret];
  }
}

HerdrTransportError? classifyClassicAuthFailure(
  AuthMode mode,
  HerdrSshClient? client,
  Object error,
) {
  if (mode == AuthMode.tailscaleSsh) return null;
  final String message;
  if (client?.sawPartialSuccess ?? false) {
    message =
        'Multi-factor SSH authentication (partialSuccess) is not supported.';
  } else if (client?.passwordChangeRequired ?? false) {
    message =
        'Remote account password has expired and must be changed on the host.';
  } else if (client?.rejectedMultiFactorPrompt ?? false) {
    message = 'Multi-factor SSH authentication prompts are not supported.';
  } else if (isDartssh2AuthFailError(error)) {
    message = mode == AuthMode.password
        ? 'SSH password rejected by server. Verify the username and password.'
        : 'SSH public key rejected by server. Verify username and ~/.ssh/authorized_keys.';
  } else {
    return null;
  }
  return HerdrTransportError(
    kind: HerdrTransportErrorKind.authDenied,
    message: message,
    isRetryable: false,
  );
}

final class _Dartssh2Client implements HerdrSshClient {
  _Dartssh2Client(this._client, this._auth);

  final SSHClient _client;
  final _ClassicAuthHandshake _auth;

  @override
  bool get sawPartialSuccess => _auth.sawPartialSuccess;

  @override
  bool get rejectedMultiFactorPrompt => _auth.rejectedMultiFactorPrompt;

  @override
  bool get passwordChangeRequired => _auth.passwordChangeRequired;

  @override
  Future<void> get authenticated => _client.authenticated;

  @override
  Future<void> get done => _client.done;

  @override
  bool get isClosed => _client.isClosed;

  @override
  Future<HerdrSshExecChannel> execute(String command) async {
    final session = await _client.execute(command);
    return _Dartssh2ExecChannel(session);
  }

  @override
  Future<void> ping() => _client.ping();

  @override
  Future<void> close() => _client.close();
}

final class _Dartssh2ExecChannel implements HerdrSshExecChannel {
  _Dartssh2ExecChannel(this._session);

  final SSHSession _session;

  @override
  Stream<Uint8List> get stdout => _session.stdout;

  @override
  Stream<Uint8List> get stderr => _session.stderr;

  @override
  StreamSink<Uint8List> get stdin => _session.stdin;

  @override
  Future<void> get done => _session.done;

  @override
  int? get exitCode => _session.exitCode;

  @override
  void close() => _session.close();
}

/// Checks whether [error] represents an RFC 4252 authentication rejection from
/// `dartssh2`.
bool isDartssh2AuthFailError(Object error) => error is SSHAuthFailError;

/// Checks whether [error] represents an aborted pre-auth closure from
/// `dartssh2`.
bool isDartssh2AuthAbortError(Object error) => error is SSHAuthAbortError;

/// Checks whether [error] represents a network/socket failure.
bool isNetworkSocketError(Object error) =>
    error is SocketException ||
    error is TimeoutException ||
    error is SSHSocketError;
