import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/core_models.dart';
import '../protocol/errors.dart';
import '../protocol/event_models.dart';
import '../session/session.dart';
import '../transport/transport.dart';
import 'ansi_parser.dart';
import 'terminal_prompt.dart';

enum TerminalMode {
  readable(ReadSource.recentUnwrapped),
  raw(ReadSource.visible);

  const TerminalMode(this.source);
  final ReadSource source;
}

const terminalInitialDepth = 400;
const terminalHistoryCap = 1000;

typedef TerminalParser = Future<List<AnsiLine>> Function(String text);

Future<List<AnsiLine>> parseTerminalOutput(String text) =>
    compute(_parseTerminalOutput, text);

List<AnsiLine> _parseTerminalOutput(String text) =>
    parseAnsi(text).map(_linkify).toList(growable: false);

final _urlPattern = RegExp(r'https?://[^\s<>"\x27]+', caseSensitive: false);
final _urlEnd = RegExp(r'[.,;:!?)\]]+$');

String _trimUrl(String url) {
  final suffix = _urlEnd.firstMatch(url);
  if (suffix == null) return url;

  var parens = 0;
  var brackets = 0;
  for (var index = 0; index < suffix.start; index++) {
    switch (url[index]) {
      case '(':
        parens++;
      case ')':
        if (parens > 0) parens--;
      case '[':
        brackets++;
      case ']':
        if (brackets > 0) brackets--;
    }
  }
  var end = suffix.start;
  for (var index = suffix.start; index < url.length; index++) {
    if (url[index] == ')' && parens > 0) {
      parens--;
      end = index + 1;
    } else if (url[index] == ']' && brackets > 0) {
      brackets--;
      end = index + 1;
    }
  }
  return url.substring(0, end);
}

AnsiLine _linkify(AnsiLine line) {
  final text = line.text;
  final links = <(int, int, String)>[];
  for (final match in _urlPattern.allMatches(text)) {
    final url = _trimUrl(match[0]!);
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) {
      links.add((match.start, match.start + url.length, url));
    }
  }
  if (links.isEmpty) return line;

  final runs = <AnsiRun>[];
  var runStart = 0;
  var linkIndex = 0;
  for (final run in line.runs) {
    final runEnd = runStart + run.text.length;
    var start = runStart;
    while (start < runEnd) {
      while (linkIndex < links.length && links[linkIndex].$2 <= start) {
        linkIndex++;
      }
      final link = linkIndex < links.length ? links[linkIndex] : null;
      var end = runEnd;
      String? literal;
      if (link != null && link.$1 < runEnd && run.link == null) {
        if (start < link.$1) {
          end = link.$1;
        } else {
          end = link.$2 < runEnd ? link.$2 : runEnd;
          literal = link.$3;
        }
      }
      runs.add(
        AnsiRun(
          text.substring(start, end),
          style: run.style,
          link: run.link ?? literal,
        ),
      );
      start = end;
    }
    runStart = runEnd;
  }
  return AnsiLine(runs);
}

final class TerminalDocument {
  const TerminalDocument({
    required this.mode,
    required this.text,
    required this.lines,
    required this.depth,
    required this.truncated,
    required this.revision,
    this.prompt,
  });

  final TerminalMode mode;
  final String text;
  final List<AnsiLine> lines;
  final int? depth;
  final bool truncated;
  final int revision;
  final TerminalPrompt? prompt;

  bool get showsHistoryLimit => depth == terminalHistoryCap && truncated;
}

/// Owns the requests for one mounted terminal. NAV supplies visibility, stream
/// ownership and the authoritative pane revision.
final class TerminalOutput extends ChangeNotifier {
  TerminalOutput({
    required this.key,
    required this.session,
    required this.transport,
    required this.coordinator,
    required this.isLive,
    required this.mode,
    this.parser = parseTerminalOutput,
  }) {
    _events = transport.paneSubscriptionEvents.listen(_onEvent);
    coordinator?.addListener(sync);
  }

  final PaneKey key;
  final SessionStoreController session;
  final TransportPoolController transport;
  final PaneStreamCoordinator? coordinator;
  final bool Function() isLive;
  final TerminalParser parser;

  late final StreamSubscription<PaneSubscriptionEvent> _events;
  TerminalMode mode;
  TerminalDocument? document;
  Object? error;
  bool selecting = false;
  TerminalDocument? _held;
  TerminalPrompt? _latestPrompt;
  bool _replyCurrent = false;
  bool _blocked = false;

  TerminalPrompt? get latestPrompt => _replyCurrent ? _latestPrompt : null;

  TerminalPrompt? get displayedPrompt {
    final shown = document;
    if (!_blocked || shown == null || shown.mode != mode) return null;
    if (mode == TerminalMode.readable) return shown.prompt;
    final prompt = _latestPrompt;
    return prompt != null && prompt.isVisibleIn(shown.lines) ? prompt : null;
  }

  bool canReply(TerminalPrompt prompt) =>
      isLive() &&
      latestPrompt?.text == prompt.text &&
      (mode == TerminalMode.readable ||
          prompt.isVisibleIn((_held ?? document)?.lines ?? const []));
  (String, PreviewParseError)? _lastParseFailure;
  int _depth = terminalInitialDepth;
  int _epoch = 0;
  int? _generation;
  int? _revision;
  int? _activeStream;
  Timer? _timer;
  Timer? _coalescing;
  final _localReads = <ReadSource, Future<PaneReadResult>>{};
  bool _queued = false;
  bool _inFlight = false;
  bool _disposed = false;

  void sync() {
    if (_disposed) return;
    final state = session.stateFor(key.machineId);
    final pane = state?.snapshot?.paneById(key.paneId);
    final revision = pane?.revision;
    final blocked = pane?.agentStatus == AgentStatus.blocked;
    final statusChanged = _blocked != blocked;
    _blocked = blocked;
    if (statusChanged) _replyCurrent = false;
    final generation = isLive() && revision != null
        ? state?.connectionGeneration
        : null;
    final stream = coordinator?.slotStateFor(key);
    final activeStream = stream?.isLive == true
        ? stream?.streamGeneration
        : null;
    final needsInitial = _generation != generation;
    final changed =
        _revision != null && revision != null && revision > _revision!;
    final recovered = activeStream != null && _activeStream != activeStream;
    _revision = revision;
    _activeStream = activeStream;
    if (needsInitial) {
      _generation = generation;
      _held = null;
      _invalidate();
    }
    if (generation == null) return;
    if (needsInitial) {
      _startRead();
    } else if (statusChanged) {
      _invalidate();
      _startRead();
    } else if (changed || recovered) {
      _trigger();
    }
  }

  void setMode(TerminalMode nextMode) {
    if (mode == nextMode) return;
    mode = nextMode;
    _held = null;
    selecting = false;
    _invalidate();
    _startRead();
  }

  void growHistory() {
    if (_generation == null ||
        !isLive() ||
        mode != TerminalMode.readable ||
        document?.mode != mode ||
        document?.depth != terminalInitialDepth ||
        _depth == terminalHistoryCap) {
      return;
    }
    _depth = terminalHistoryCap;
    _invalidate();
    _startRead();
  }

  void setSelecting(bool value) {
    selecting = value;
    if (!value && _held != null) {
      document = _held;
      _held = null;
      notifyListeners();
    }
  }

  void refresh() {
    if (_inFlight) {
      _queued = true;
    } else {
      _startRead();
    }
  }

  void _onEvent(PaneSubscriptionEvent event) {
    if (event is! PaneSubscriptionData ||
        event.machineId != key.machineId ||
        event.connectionGeneration != _generation ||
        (coordinator != null &&
            !coordinator!.isOwnedStream(
              event.machineId,
              event.connectionGeneration,
              event.streamGeneration,
            ))) {
      return;
    }
    final paneId = switch (event.envelope.data) {
      PaneScrollChangedEvent(:final paneId) => paneId,
      PaneAgentStatusChangedSubscriptionEvent(:final paneId) => paneId,
      _ => null,
    };
    if (paneId == key.paneId) _trigger();
  }

  void _invalidate() {
    _epoch++;
    _replyCurrent = false;
    _timer?.cancel();
    _timer = null;
    _coalescing?.cancel();
    _coalescing = null;
    _inFlight = false;
    _queued = false;
  }

  void _trigger() {
    if (_generation == null || !isLive()) return;
    if (_inFlight) {
      _queued = true;
      return;
    }
    _coalescing ??= Timer(const Duration(milliseconds: 100), _startRead);
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, _startRead);
  }

  bool _owns(int epoch, int generation) =>
      !_disposed &&
      _epoch == epoch &&
      _generation == generation &&
      isLive() &&
      session.stateFor(key.machineId)?.connectionGeneration == generation;

  void _startRead() {
    final generation = _generation;
    if (generation == null || !isLive() || _disposed || _inFlight) return;
    _timer?.cancel();
    _timer = null;
    _coalescing?.cancel();
    _coalescing = null;
    _inFlight = true;
    unawaited(_read(_epoch, generation, mode, _revision ?? 0));
  }

  Future<void> _read(
    int epoch,
    int generation,
    TerminalMode mode,
    int revision,
  ) async {
    final depth = mode == TerminalMode.readable ? _depth : null;
    final source = mode.source;
    final rawTail = mode == TerminalMode.raw && _blocked
        ? _readRawTail(epoch, generation)
        : null;
    try {
      final result = await _request(source, depth, epoch, generation);
      if (result == null) return;

      final last = _held ?? document;
      final hadCurrentPrompt = _replyCurrent;
      final previousPrompt = _latestPrompt;
      final List<AnsiLine> lines;
      if (last != null && result.text == last.text) {
        lines = last.lines;
      } else {
        _replyCurrent = false;
        if (_lastParseFailure case (final text, final failure)
            when text == result.text) {
          throw failure;
        }
        try {
          lines = await parser(result.text);
        } catch (error) {
          final failure = PreviewParseError('Invalid terminal output', error);
          if (_owns(epoch, generation)) {
            _lastParseFailure = (result.text, failure);
          }
          throw failure;
        }
      }
      if (!_owns(epoch, generation)) return;
      final prompt = mode == TerminalMode.readable
          ? (identical(last?.lines, lines) && last?.mode == mode
                ? last?.prompt
                : detectTerminalPrompt(lines))
          : null;
      final livePrompt = rawTail == null ? prompt : await rawTail;
      if (!_owns(epoch, generation)) return;
      _latestPrompt = livePrompt;
      _replyCurrent = _blocked;
      final next = TerminalDocument(
        mode: mode,
        text: result.text,
        lines: lines,
        depth: depth,
        truncated: result.truncated,
        revision: revision,
        prompt: prompt,
      );
      final changed =
          error != null ||
          hadCurrentPrompt != _replyCurrent ||
          previousPrompt?.text != livePrompt?.text ||
          last?.mode != next.mode ||
          !identical(last?.lines, lines) ||
          last?.showsHistoryLimit != next.showsHistoryLimit;
      error = null;
      if (selecting) {
        _held = next;
      } else {
        document = next;
      }
      if (changed) notifyListeners();
    } catch (failure) {
      if (!_owns(epoch, generation)) return;
      _replyCurrent = false;
      if (failure is HerdrRpcError &&
          (failure.code == 'pane_not_found' || failure.code == 'not_found')) {
        _generation = null;
        _invalidate();
        session.markPaneClosed(key);
        return;
      }
      if (!identical(error, failure)) {
        error = failure;
        notifyListeners();
      }
    } finally {
      await rawTail;
      if (_epoch == epoch) {
        _inFlight = false;
        if (_owns(epoch, generation)) {
          final delay = _queued
              ? const Duration(milliseconds: 100)
              : const Duration(seconds: 2);
          _queued = false;
          _schedule(delay);
        }
      }
    }
  }

  Future<TerminalPrompt?> _readRawTail(int epoch, int generation) async {
    try {
      final result = await _request(
        ReadSource.recentUnwrapped,
        40,
        epoch,
        generation,
      );
      if (result == null) return null;
      final prompt = detectTerminalPrompt(parseAnsi(result.text));
      if (_latestPrompt?.text != prompt?.text) _replyCurrent = false;
      return prompt;
    } catch (_) {
      if (_owns(epoch, generation)) _replyCurrent = false;
      return null;
    }
  }

  Future<PaneReadResult?> _request(
    ReadSource source,
    int? depth,
    int epoch,
    int generation,
  ) async {
    const format = ReadFormat.ansi;
    // A prior viewport, generation or depth owns any request still on the wire.
    Future<PaneReadResult>? pending() =>
        coordinator?.pendingReadFor(key, source: source, format: format) ??
        _localReads[source];
    var previous = pending();
    while (previous != null) {
      try {
        await previous;
      } catch (_) {
        // Its error belongs to the previous request's owner.
      }
      if (!_owns(epoch, generation)) return null;
      previous = pending();
    }
    if (!_owns(epoch, generation)) return null;

    Future<PaneReadResult> invoke() => transport.readPaneOutput(
      key.machineId,
      paneId: key.paneId,
      source: source,
      format: format,
      lines: depth,
      stripAnsi: false,
    );
    final result =
        await (coordinator?.runSingleFlightRead(
              key,
              invoke,
              source: source,
              format: format,
            ) ??
            _runLocalRead(source, invoke));
    if (!_owns(epoch, generation) ||
        result.paneId != key.paneId ||
        result.source != source ||
        result.format != format) {
      return null;
    }
    return result;
  }

  Future<PaneReadResult> _runLocalRead(
    ReadSource source,
    Future<PaneReadResult> Function() invoke,
  ) async {
    final active = _localReads[source] = invoke();
    try {
      return await active;
    } finally {
      unawaited(_localReads.remove(source));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _invalidate();
    coordinator?.removeListener(sync);
    unawaited(_events.cancel());
    super.dispose();
  }
}
