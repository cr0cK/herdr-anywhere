import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/connection_state.dart';
import '../protocol/core_models.dart';
import '../protocol/errors.dart';
import '../protocol/framing.dart';
import '../session/session.dart';
import '../transport/transport.dart';
import 'terminal_keys.dart';
import 'terminal_prompt.dart';

enum TerminalSendFailure { notSent, maybeSent }

final class PaneTerminalInput extends ChangeNotifier {
  PaneTerminalInput(this._key, this.session, this.transport) {
    _sync();
    session.addListener(_sync);
    _transportChanges = transport.stateChanges
        .where((state) => state.machineId == _key.machineId)
        .listen((_) => _sync());
  }

  PaneKey _key;
  final SessionStoreController session;
  final TransportPoolController transport;
  late final StreamSubscription<MachineTransportState> _transportChanges;
  final _waiting = Queue<_Input>();
  _Input? _active;
  _Input? _failedDraft;
  TerminalSendFailure? failure;
  String _draft = '';
  int _draftRevision = 0;
  int _sentCount = 0;
  int _views = 0;
  int? _liveGeneration;
  bool _disposed = false;
  bool _blocked = false;
  int _blockedEpisode = 0;
  bool _replyDispatched = false;
  bool _maybeReplied = false;
  TerminalPrompt? _answered;
  TerminalPrompt? _latestPrompt;

  String get draft => _draft;
  int get sentCount => _sentCount;
  bool get enabled => _liveGeneration != null && _currentGeneration != null;
  bool get blocked => _blocked;
  bool get hasRetry => _failedDraft != null;
  bool get sendingDraft =>
      _active?.draft != null || _waiting.any((input) => input.draft != null);

  int? get _currentGeneration {
    final connection = transport.stateFor(_key.machineId);
    final state = session.stateFor(_key.machineId);
    final snapshot = state?.snapshot;
    if (connection.phase != ConnectionPhase.connected ||
        state?.isLive != true ||
        state?.connectionGeneration != connection.connectionGeneration ||
        snapshot?.paneById(_key.paneId) == null ||
        snapshot!.exitedPaneIds.contains(_key.paneId) ||
        session.closedPaneTombstones.containsKey(_key)) {
      return null;
    }
    return connection.connectionGeneration;
  }

  void _sync() {
    final previous = _liveGeneration;
    final wasBlocked = _blocked;
    final snapshot = session.stateFor(_key.machineId)?.snapshot;
    _liveGeneration = _currentGeneration;
    _blocked =
        snapshot?.paneById(_key.paneId)?.agentStatus == AgentStatus.blocked;
    if (!_blocked && wasBlocked) {
      _blockedEpisode++;
      _answered = null;
      _maybeReplied = false;
      _latestPrompt = null;
    }
    if (previous != _liveGeneration) _waiting.clear();
    if (previous != _liveGeneration || wasBlocked != _blocked) {
      notifyListeners();
    }
  }

  void attachView() => _views++;

  void detachView() {
    if (--_views == 0) _clearFailure();
  }

  void moveTo(PaneKey key) {
    _key = key;
    _waiting.clear();
    _clearFailure();
    _blockedEpisode++;
    _answered = null;
    _maybeReplied = false;
    _latestPrompt = null;
    _sync();
  }

  void edit(String text) {
    if (_draft == text) return;
    _draft = text;
    _draftRevision++;
    notifyListeners();
  }

  bool replyLocked(TerminalPrompt prompt) =>
      _replyDispatched || _maybeReplied || _answered?.text == prompt.text;

  void observePrompt(TerminalPrompt? prompt) {
    if (!_blocked || prompt == null || _latestPrompt?.text == prompt.text) {
      return;
    }
    _latestPrompt = prompt;
    if (_answered != null && _answered!.text != prompt.text) {
      _answered = null;
      notifyListeners();
    }
  }

  void pressKey(TerminalKey key) {
    final escape = key.escape;
    final accepted = escape == null
        ? _accept('pane.send_keys', {
            'keys': [key.name],
          })
        : _accept('pane.send_text', {'text': escape});
    if (accepted) unawaited(HapticFeedback.lightImpact());
  }

  void sendDraft() {
    if (_draft.trim().isEmpty || sendingDraft) return;
    _submitDraft(_draft, _draftRevision);
  }

  void retry() {
    final failed = _failedDraft;
    if (failed == null || sendingDraft) return;
    _submitDraft(failed.draft!, failed.draftRevision!);
  }

  void _submitDraft(String text, int revision) => _accept(
    'pane.send_input',
    {
      'text': text.replaceAll(RegExp(r'\r\n|\r|\n'), ' '),
      'keys': ['enter'],
    },
    draft: text,
    draftRevision: revision,
  );

  void reply(TerminalPrompt prompt, int number) {
    final generation = _currentGeneration;
    if (generation == null ||
        !_blocked ||
        replyLocked(prompt) ||
        _active != null ||
        _waiting.isNotEmpty) {
      return;
    }
    _latestPrompt = prompt;
    _start(
      _makeInput(
        'pane.send_keys',
        {
          'keys': [number.toString()],
        },
        generation,
        prompt: prompt,
      ),
    );
  }

  bool _accept(
    String method,
    Map<String, Object> params, {
    String? draft,
    int? draftRevision,
  }) {
    final generation = _currentGeneration;
    if (generation == null || _waiting.length >= 8) return false;
    final input = _makeInput(
      method,
      params,
      generation,
      draft: draft,
      draftRevision: draftRevision,
    );
    _clearFailure();
    if (_active != null) {
      _waiting.add(input);
    } else {
      _start(input);
    }
    notifyListeners();
    return true;
  }

  _Input _makeInput(
    String method,
    Map<String, Object> params,
    int generation, {
    String? draft,
    int? draftRevision,
    TerminalPrompt? prompt,
  }) => _Input(
    request: HerdrRequest(
      id: 'terminal-input',
      method: method,
      params: {'pane_id': _key.paneId, ...params},
    ),
    key: _key,
    generation: generation,
    draft: draft,
    draftRevision: draftRevision,
    prompt: prompt,
    blockedEpisode: _blockedEpisode,
  );

  void _start(_Input input) {
    _active = input;
    unawaited(_dispatch(input));
  }

  Future<void> _dispatch(_Input input) async {
    final prompt = input.prompt;
    try {
      if (prompt == null) {
        await transport.sendRpc(
          input.key.machineId,
          input.request,
          expectedGeneration: input.generation,
        );
      } else {
        final response = await transport.tryDispatchRpc(
          input.key.machineId,
          input.request,
          expectedGeneration: input.generation,
          onDispatched: () {
            if (_disposed) return;
            _replyDispatched = true;
            _clearFailure();
            unawaited(HapticFeedback.lightImpact());
            notifyListeners();
          },
        );
        if (response == null) return;
      }
      if (_disposed) return;
      if (input.draft != null &&
          _draftRevision == input.draftRevision &&
          _draft == input.draft) {
        _draft = '';
        _draftRevision++;
      }
      if (prompt != null &&
          input.blockedEpisode == _blockedEpisode &&
          _latestPrompt?.text == prompt.text) {
        _answered = prompt;
      }
      _sentCount++;
    } catch (error) {
      if (_disposed || input.key != _key) return;
      _waiting.clear();
      if (error is HerdrRpcError && error.code == 'pane_not_found') {
        if (transport.stateFor(_key.machineId).connectionGeneration ==
            input.generation) {
          session.markPaneClosed(_key);
        }
        return;
      }
      final maybeSent = error is! HerdrTransportError || error.isOutcomeUnknown;
      if (maybeSent &&
          prompt != null &&
          input.blockedEpisode == _blockedEpisode) {
        _maybeReplied = true;
      }
      if (_views > 0) {
        failure = maybeSent
            ? TerminalSendFailure.maybeSent
            : TerminalSendFailure.notSent;
        _failedDraft = !maybeSent && input.draft != null ? input : null;
      }
    } finally {
      if (!_disposed) {
        _active = null;
        _replyDispatched = false;
        final generation = _currentGeneration;
        if (_waiting.isNotEmpty) {
          if (_waiting.first.generation == generation) {
            _start(_waiting.removeFirst());
          } else {
            _waiting.clear();
          }
        }
        notifyListeners();
      }
    }
  }

  void _clearFailure() {
    failure = null;
    _failedDraft = null;
  }

  @override
  void dispose() {
    _disposed = true;
    session.removeListener(_sync);
    unawaited(_transportChanges.cancel());
    _waiting.clear();
    super.dispose();
  }
}

final class _Input {
  const _Input({
    required this.request,
    required this.key,
    required this.generation,
    required this.blockedEpisode,
    this.draft,
    this.draftRevision,
    this.prompt,
  });

  final HerdrRequest request;
  final PaneKey key;
  final int generation;
  final int blockedEpisode;
  final String? draft;
  final int? draftRevision;
  final TerminalPrompt? prompt;
}
