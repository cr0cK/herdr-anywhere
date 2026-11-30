/// Background Dart Isolate transport runtime (`TransportIsolate`) and pure
/// actor dispatcher (`TransportEngine`) per `SSH.md` §3.1.
library;

import 'dart:async';
import 'dart:isolate';

import 'package:herdr_anywhere/src/protocol/protocol.dart';

import 'machine_transport_actor.dart';
import 'ssh_session_client.dart';
import 'transport_messages.dart';

/// Gateway abstraction between `TransportPoolController` (UI Isolate) and
/// `TransportEngine` (either in a background `Isolate.spawn` or in-process for
/// deterministic fake-clock tests).
abstract interface class TransportIsolateGateway {
  Stream<TransportEvent> get events;
  bool get isTerminated;
  void send(TransportCommand command);
  Future<void> dispose();
}

/// Pure actor router managing all per-machine and `TestConnection` probe actors.
final class TransportEngine {
  TransportEngine({
    required this.clientFactory,
    required this.emit,
    this.config = const TransportConfig(),
    this._now,
    this._jitterRandom,
    this._onUnknownEvent,
  });

  final HerdrSshClientFactory clientFactory;
  final TransportEmitEvent emit;
  final TransportConfig config;
  final DateTime Function()? _now;
  final double Function()? _jitterRandom;
  final void Function(String eventName)? _onUnknownEvent;

  final Map<String, MachineTransportActor> _machines = {};
  final Map<String, TestConnectionActor> _probes = {};
  TransportAppLifecycle _latestLifecycle = TransportAppLifecycle.resumed;
  bool _disposed = false;

  void dispatch(TransportCommand command) {
    if (_disposed) return;
    switch (command) {
      case ConnectMachine():
        final actor = _machines.putIfAbsent(command.profile.id, () {
          final created = MachineTransportActor(
            profile: command.profile,
            clientFactory: clientFactory,
            emit: emit,
            config: config,
            now: _now,
            jitterRandom: _jitterRandom,
            onUnknownEvent: _onUnknownEvent,
          );
          if (_latestLifecycle != TransportAppLifecycle.resumed) {
            created.handleAppLifecycle(_latestLifecycle);
          }
          return created;
        });
        actor.connect(
          profile: command.profile,
          bufferUntilSyncComplete: command.bufferUntilSyncComplete,
          isAutoConnect: command.isAutoConnect,
        );

      case DisconnectMachine():
        _machines[command.machineId]?.disconnect();

      case RetryMachine():
        final actor = _machines[command.machineId];
        if (actor != null) {
          if (command.expectedHandshakeId != null &&
              command.expectedHandshakeId != actor.activeHandshakeId) {
            return;
          }
          actor.retry(
            profile: command.profile,
            bufferUntilSyncComplete: command.bufferUntilSyncComplete,
            bypassStoredPassphrase: command.bypassStoredPassphrase,
          );
        } else if (command.profile != null &&
            command.expectedHandshakeId == null) {
          final created = _machines.putIfAbsent(
            command.machineId,
            () => MachineTransportActor(
              profile: command.profile!,
              clientFactory: clientFactory,
              emit: emit,
              config: config,
              now: _now,
              jitterRandom: _jitterRandom,
              onUnknownEvent: _onUnknownEvent,
            ),
          );
          created.handleAppLifecycle(_latestLifecycle);
          created.retry(
            profile: command.profile,
            bufferUntilSyncComplete: command.bufferUntilSyncComplete,
            bypassStoredPassphrase: command.bypassStoredPassphrase,
          );
        }

      case CredentialReply():
        _machines[command.correlationId]?.handleCredentialReply(command);
        _probes[command.correlationId]?.handleCredentialReply(command);

      case CredentialDecision():
        _machines[command.correlationId]?.handleCredentialDecision(command);
        _probes[command.correlationId]?.handleCredentialDecision(command);

      case VerifyHostKeyReply():
        _machines[command.correlationId]?.handleVerifyHostKeyReply(command);
        _probes[command.correlationId]?.handleVerifyHostKeyReply(command);

      case RespondHostKey():
        _machines[command.correlationId]?.handleRespondHostKey(command);
        _probes[command.correlationId]?.handleRespondHostKey(command);

      case InvalidateHostKey():
        for (final actor in _machines.values) {
          actor.handleInvalidateHostKey(
            hostPortKey: command.hostPortKey,
            replacementPin: command.replacementPin,
          );
        }

      case CancelAuthCheck():
        _machines[command.correlationId]?.handleCancelAuthCheck(
          command.handshakeId,
        );
        final probe = _probes[command.correlationId];
        if (probe != null && probe.handshakeId == command.handshakeId) {
          probe.handleCancel();
        }

      case ResumeAuthCheck():
        _machines[command.correlationId]?.handleResumeAuthCheck(
          command.handshakeId,
        );
        final probe = _probes[command.correlationId];
        if (probe != null && probe.handshakeId == command.handshakeId) {
          probe.handleResumeAuthCheck();
        }

      case SendRpc():
        final actor = _machines[command.machineId];
        if (actor == null) {
          emit(
            RpcResponse(
              callId: command.callId,
              machineId: command.machineId,
              transportError: const HerdrTransportError(
                kind: HerdrTransportErrorKind.notConnected,
                message: 'Machine is not registered in transport pool.',
                isRetryable: false,
                isOutcomeUnknown: false,
              ),
            ),
          );
          return;
        }
        actor.sendRpc(command);

      case FetchSessionSnapshot():
        final actor = _machines[command.machineId];
        if (actor == null) {
          emit(
            SessionSnapshotResponse(
              callId: command.callId,
              machineId: command.machineId,
              transportError: const HerdrTransportError(
                kind: HerdrTransportErrorKind.notConnected,
                message: 'Machine is not registered in transport pool.',
                isRetryable: false,
                isOutcomeUnknown: false,
              ),
            ),
          );
          return;
        }
        actor.fetchSessionSnapshot(command);

      case ReadPaneOutput():
        final actor = _machines[command.machineId];
        if (actor == null) {
          emit(
            PaneReadResponse(
              callId: command.callId,
              machineId: command.machineId,
              transportError: const HerdrTransportError(
                kind: HerdrTransportErrorKind.notConnected,
                message: 'Machine is not registered in transport pool.',
                isRetryable: false,
                isOutcomeUnknown: false,
              ),
            ),
          );
          return;
        }
        actor.readPaneOutput(command);

      case CompleteSessionSync():
        final actor = _machines[command.machineId];
        if (actor == null) {
          emit(
            SessionSyncCompleted(
              callId: command.callId,
              result: CompleteSessionSyncResult(
                machineId: command.machineId,
                connectionGeneration: command.connectionGeneration,
                overflow: false,
                flushedCount: 0,
              ),
            ),
          );
          return;
        }
        actor.completeSessionSync(command);

      case ResetSessionSyncBuffer():
        _machines[command.machineId]?.resetSessionSyncBuffer(command);

      case OpenPaneSubscription():
        final actor = _machines[command.machineId];
        if (actor == null) {
          emit(
            PaneSubscriptionOpenResult(
              callId: command.callId,
              machineId: command.machineId,
              connectionGeneration: command.expectedConnectionGeneration ?? 0,
              streamGeneration: command.streamGeneration,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.notConnected,
                message: 'Machine is not registered in transport pool.',
                isRetryable: false,
              ),
            ),
          );
          return;
        }
        actor.openPaneSubscription(command);

      case ClosePaneSubscription():
        _machines[command.machineId]?.closePaneSubscription(
          command.streamGeneration,
        );

      case TestConnection():
        _probes.remove(command.probeId)?.handleCancel();
        late final TestConnectionActor probe;
        probe = TestConnectionActor(
          probeId: command.probeId,
          handshakeId: command.handshakeId,
          request: command.request,
          clientFactory: clientFactory,
          config: config,
          now: _now,
          emit: (event) {
            if (event is TestConnectionCompleted &&
                _probes[command.probeId] == probe) {
              _probes.remove(command.probeId);
            }
            emit(event);
          },
        );
        _probes[command.probeId] = probe;
        probe.start();

      case CancelTestConnection():
        final probe = _probes[command.probeId];
        if (probe != null && probe.handshakeId == command.handshakeId) {
          _probes.remove(command.probeId);
          probe.handleCancel();
        }

      case SetAppLifecycle():
        _latestLifecycle = command.lifecycle;
        for (final actor in List<MachineTransportActor>.of(_machines.values)) {
          actor.handleAppLifecycle(command.lifecycle);
        }
        for (final probe in List<TestConnectionActor>.of(_probes.values)) {
          probe.handleAppLifecycle(command.lifecycle);
        }

      case UpdateMachineProfile():
        _machines[command.profile.id]?.updateProfile(
          command.profile,
          reconnectIfActive: command.reconnectIfActive,
          teardownActiveWithoutReconnect:
              command.teardownActiveWithoutReconnect,
        );

      case RemoveMachine():
        _machines.remove(command.machineId)?.dispose();

      case ShutdownIsolate():
        dispose();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final probe in _probes.values.toList()) {
      probe.handleCancel();
    }
    _probes.clear();
    for (final actor in _machines.values.toList()) {
      actor.dispose();
    }
    _machines.clear();
  }
}

/// Real background `Isolate.spawn` transport host (§3.1).
final class TransportIsolate implements TransportIsolateGateway {
  TransportIsolate._({
    required this._isolate,
    required this._receivePort,
    required this._errorPort,
    required this._commandPort,
    required this._sub,
    required this._errorSub,
    required this._eventsController,
  });

  final Isolate _isolate;
  final ReceivePort _receivePort;
  final ReceivePort _errorPort;
  final SendPort _commandPort;
  final StreamSubscription<dynamic> _sub;
  final StreamSubscription<dynamic> _errorSub;
  final StreamController<TransportEvent> _eventsController;
  bool _disposed = false;
  bool _terminated = false;

  @override
  bool get isTerminated => _terminated;

  /// Spawns the background `TransportIsolate` using [Dartssh2ClientFactory].
  static Future<TransportIsolate> start({
    TransportConfig config = const TransportConfig(),
  }) async {
    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final readyCompleter = Completer<SendPort>();
    final eventsController = StreamController<TransportEvent>.broadcast();

    late final StreamSubscription<dynamic> sub;
    sub = receivePort.listen((message) {
      if (message is SendPort && !readyCompleter.isCompleted) {
        readyCompleter.complete(message);
      } else if (message is TransportEvent && !eventsController.isClosed) {
        eventsController.add(message);
      }
    });

    TransportIsolate? instance;
    late final StreamSubscription<dynamic> errorSub;
    errorSub = errorPort.listen((message) {
      final err = HerdrTransportError(
        kind: HerdrTransportErrorKind.sshError,
        message: 'Transport isolate terminated unexpectedly: $message',
        isRetryable: false,
      );
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(err);
      }
      if (instance != null) {
        instance._terminated = true;
      }
      if (!eventsController.isClosed) {
        eventsController.addError(err);
      }
    });

    final isolate = await Isolate.spawn(
      _transportIsolateEntry,
      _IsolateBootArgs(replyPort: receivePort.sendPort, config: config),
      debugName: 'HerdrTransportIsolate',
      onError: errorPort.sendPort,
      onExit: errorPort.sendPort,
    );

    final SendPort commandPort;
    try {
      commandPort = await readyCompleter.future;
    } catch (_) {
      await sub.cancel();
      await errorSub.cancel();
      receivePort.close();
      errorPort.close();
      isolate.kill(priority: Isolate.beforeNextEvent);
      await eventsController.close();
      rethrow;
    }
    instance = TransportIsolate._(
      isolate: isolate,
      receivePort: receivePort,
      errorPort: errorPort,
      commandPort: commandPort,
      sub: sub,
      errorSub: errorSub,
      eventsController: eventsController,
    );
    return instance;
  }

  @override
  Stream<TransportEvent> get events => _eventsController.stream;

  @override
  void send(TransportCommand command) {
    if (_disposed || _terminated) return;
    _commandPort.send(command);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _commandPort.send(const ShutdownIsolate());
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await _sub.cancel();
    await _errorSub.cancel();
    _receivePort.close();
    _errorPort.close();
    _isolate.kill(priority: Isolate.beforeNextEvent);
    await _eventsController.close();
  }
}

final class _IsolateBootArgs {
  const _IsolateBootArgs({required this.replyPort, required this.config});

  final SendPort replyPort;
  final TransportConfig config;
}

void _transportIsolateEntry(_IsolateBootArgs args) {
  final commandPort = ReceivePort();
  final engine = TransportEngine(
    clientFactory: const Dartssh2ClientFactory(),
    config: args.config,
    emit: (event) => args.replyPort.send(event),
  );

  commandPort.listen((message) {
    if (message is ShutdownIsolate) {
      engine.dispose();
      commandPort.close();
      return;
    }
    if (message is TransportCommand) {
      engine.dispatch(message);
    }
  });

  args.replyPort.send(commandPort.sendPort);
}

/// In-process [TransportIsolateGateway] wrapping [TransportEngine] for
/// deterministic fake-clock / fake-SSH unit tests.
final class InProcessTransportGateway implements TransportIsolateGateway {
  InProcessTransportGateway({
    required HerdrSshClientFactory clientFactory,
    TransportConfig config = const TransportConfig(),
    DateTime Function()? now,
    double Function()? jitterRandom,
    void Function(String eventName)? onUnknownEvent,
  }) {
    _engine = TransportEngine(
      clientFactory: clientFactory,
      config: config,
      now: now,
      jitterRandom: jitterRandom,
      onUnknownEvent: onUnknownEvent,
      emit: (event) {
        if (!_eventsController.isClosed) {
          _eventsController.add(event);
        }
      },
    );
  }

  late final TransportEngine _engine;
  final StreamController<TransportEvent> _eventsController =
      StreamController<TransportEvent>.broadcast();
  bool _disposed = false;

  @override
  Stream<TransportEvent> get events => _eventsController.stream;

  @override
  bool get isTerminated => _disposed;

  @override
  void send(TransportCommand command) {
    if (_disposed) return;
    _engine.dispatch(command);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _engine.dispose();
    await _eventsController.close();
  }
}
