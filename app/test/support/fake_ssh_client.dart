import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

/// Deterministic fake [HerdrSshExecChannel] for unit testing pool, bridge,
/// framing, and timeout behavior.
final class FakeSshExecChannel implements HerdrSshExecChannel {
  FakeSshExecChannel({
    required this.command,
    this.closeRemoteOnLocalClose = true,
  });

  final String command;
  final bool closeRemoteOnLocalClose;
  final StreamController<Uint8List> _stdout = StreamController<Uint8List>();
  final StreamController<Uint8List> _stderr = StreamController<Uint8List>();
  final StreamController<Uint8List> _stdinIn = StreamController<Uint8List>();
  final Completer<void> _done = Completer<void>();

  final List<String> stdinLines = [];
  bool closed = false;
  int? _exitCode;

  void Function(String line)? onStdinLine;

  late final StreamSink<Uint8List> _stdinSink = _FakeStdinSink(
    this,
    onAdd: (bytes) {
      final text = utf8.decode(bytes, allowMalformed: true);
      for (final line in text.split('\n')) {
        if (line.isNotEmpty) {
          stdinLines.add(line);
          onStdinLine?.call(line);
        }
      }
    },
  );

  bool stdinClosed = false;

  @override
  Stream<Uint8List> get stdout => _stdout.stream;

  @override
  Stream<Uint8List> get stderr => _stderr.stream;

  @override
  StreamSink<Uint8List> get stdin => _stdinSink;

  @override
  Future<void> get done => _done.future;

  @override
  int? get exitCode => _exitCode;

  void emitStdout(String text) {
    if (!closed && !_stdout.isClosed) {
      _stdout.add(Uint8List.fromList(utf8.encode(text)));
    }
  }

  void emitStdoutBytes(Uint8List bytes) {
    if (!closed && !_stdout.isClosed) {
      _stdout.add(bytes);
    }
  }

  void emitStdoutError(Object error) {
    if (!closed && !_stdout.isClosed) {
      _stdout.addError(error);
    }
  }

  void closeStdoutOnly() {
    if (!_stdout.isClosed) {
      unawaited(_stdout.close());
    }
  }

  void emitStderr(String text) {
    if (!closed && !_stderr.isClosed) {
      _stderr.add(Uint8List.fromList(utf8.encode(text)));
    }
  }

  void completeRemote({int exitCode = 0}) {
    _exitCode = exitCode;
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
    if (!_done.isCompleted) _done.complete();
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    stdinClosed = true;
    unawaited(_stdinSink.close());
    if (!_stdinIn.isClosed) unawaited(_stdinIn.close());
    if (closeRemoteOnLocalClose) {
      if (!_stdout.isClosed) unawaited(_stdout.close());
      if (!_stderr.isClosed) unawaited(_stderr.close());
      if (!_done.isCompleted) _done.complete();
    }
  }
}

final class _FakeStdinSink implements StreamSink<Uint8List> {
  _FakeStdinSink(this.channel, {required this.onAdd});

  final FakeSshExecChannel channel;
  final void Function(Uint8List data) onAdd;
  final Completer<void> _done = Completer<void>();

  @override
  void add(Uint8List event) {
    if (!channel.stdinClosed) onAdd(event);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<Uint8List> stream) async {
    await stream.forEach(add);
  }

  @override
  Future<void> close() async {
    channel.stdinClosed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
}

/// Deterministic fake [HerdrSshClient].
final class FakeSshClient implements HerdrSshClient {
  FakeSshClient({
    required this.onVerifyHostKey,
    required this.onUserauthBanner,
  });

  final FutureOr<bool> Function(String type, Uint8List fingerprint)
  onVerifyHostKey;
  final void Function(String banner) onUserauthBanner;

  final Completer<void> _authenticated = Completer<void>();
  final Completer<void> _done = Completer<void>();
  final List<FakeSshExecChannel> openedChannels = [];

  bool _closed = false;
  @override
  bool sawPartialSuccess = false;
  @override
  bool rejectedMultiFactorPrompt = false;
  @override
  bool passwordChangeRequired = false;
  FutureOr<String?> Function()? requestPassword;
  List<SSHKeyPair>? identities;

  int pingCount = 0;
  Future<void> Function()? onPing;
  void Function(FakeSshExecChannel channel)? onExecute;
  Future<HerdrSshExecChannel> Function(String command)? onExecuteAsync;

  @override
  Future<void> get authenticated => _authenticated.future;

  @override
  Future<void> get done => _done.future;

  @override
  bool get isClosed => _closed;

  Future<bool> triggerHostKey(String keyType, String fingerprintSha256) {
    return Future<bool>.value(
      onVerifyHostKey(
        keyType,
        Uint8List.fromList(utf8.encode(fingerprintSha256)),
      ),
    );
  }

  void triggerBanner(String banner) => onUserauthBanner(banner);

  void completeAuth() {
    if (!_authenticated.isCompleted) _authenticated.complete();
  }

  void failAuth(Object error) {
    if (!_authenticated.isCompleted) _authenticated.completeError(error);
  }

  void dropTransport([Object? error]) {
    if (_closed) return;
    _closed = true;
    if (!_authenticated.isCompleted) {
      _authenticated.completeError(
        error ?? SSHAuthAbortError('Connection closed before authentication'),
      );
    }
    for (final ch in openedChannels) {
      ch.close();
    }
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<HerdrSshExecChannel> execute(String command) async {
    // SSHStateError in dartssh2 does not extend Error or Exception.
    // ignore: only_throw_errors
    if (_closed) throw SSHStateError('Client closed');
    if (onExecuteAsync != null) {
      return onExecuteAsync!(command);
    }
    final ch = FakeSshExecChannel(command: command);
    openedChannels.add(ch);
    onExecute?.call(ch);
    return ch;
  }

  @override
  Future<void> ping() async {
    pingCount++;
    if (onPing != null) {
      await onPing!();
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final ch in openedChannels) {
      ch.close();
    }
    if (!_authenticated.isCompleted) {
      _authenticated.completeError(SSHStateError('Closed'));
    }
    if (!_done.isCompleted) _done.complete();
  }
}

/// Scriptable [HerdrSshClientFactory] yielding deterministic [FakeSshClient]s.
final class FakeSshClientFactory implements HerdrSshClientFactory {
  FakeSshClientFactory(this.onConnect);

  final Future<FakeSshClient> Function({
    required String host,
    required int port,
    required String username,
    required Duration tcpTimeout,
    required FutureOr<bool> Function(String type, Uint8List fingerprint)
    onVerifyHostKey,
    required void Function(String banner) onUserauthBanner,
  })
  onConnect;

  final List<FakeSshClient> clients = [];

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
    final client = await onConnect(
      host: host,
      port: port,
      username: username,
      tcpTimeout: tcpTimeout,
      onVerifyHostKey: onVerifyHostKey,
      onUserauthBanner: onUserauthBanner,
    );
    client.requestPassword = requestPassword;
    client.identities = identities;
    clients.add(client);
    return client;
  }
}
