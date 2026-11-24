/// Thin abstraction over `dartssh2`'s `SSHClient` and `SSHSession` so
/// `MachineTransportActor` runs identically against live `dartssh2` (and our
/// in-process mock SSH server) as well as deterministic unit-test doubles.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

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
  });
}

/// Production [HerdrSshClientFactory] backed by `package:dartssh2`.
///
/// Configures `onUserInfoRequest: null` so RFC 4252 `"none"` authentication is
/// attempted directly without falling behind `keyboard-interactive`, and sets
/// `keepAliveInterval: null` so the transport actor owns timed keepalive
/// probes (`15s` / 3 misses, paused during `awaitingAuthCheck`).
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
  }) async {
    final socket = await SSHSocket.connect(
      host,
      port,
      timeout: tcpTimeout,
    );
    final client = SSHClient(
      socket,
      username: username,
      onVerifyHostKey: onVerifyHostKey,
      onUserauthBanner: onUserauthBanner,
      onUserInfoRequest: null,
      onPasswordRequest: null,
      identities: null,
      hostbasedIdentities: null,
      keepAliveInterval: null,
    );
    return _Dartssh2Client(client);
  }
}

final class _Dartssh2Client implements HerdrSshClient {
  _Dartssh2Client(this._client);

  final SSHClient _client;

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
