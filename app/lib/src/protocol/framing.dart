/// Protocol 22 NDJSON framing, size guards, correlation, and two-phase streams.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'errors.dart';
import 'event_models.dart';
import 'methods.dart';
import 'subscription.dart';

/// Generates monotonic per-connection string request IDs (`"req-1"`, `"req-2"`, ...).
final class HerdrRequestIdGenerator {
  int _counter = 0;

  String next() {
    _counter += 1;
    return 'req-$_counter';
  }
}

/// Outgoing Protocol 22 request matching `#/schemas/request`.
final class HerdrRequest {
  HerdrRequest({
    required this.id,
    required this.method,
    Map<String, dynamic> params = const {},
  }) : params = Map<String, dynamic>.unmodifiable(params) {
    if (id.isEmpty) {
      throw const HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidConfig,
        message: 'Request id must be a non-empty string.',
        isRetryable: false,
      );
    }
    if (method.isEmpty) {
      throw const HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidConfig,
        message: 'Request method must be non-empty.',
        isRetryable: false,
      );
    }
  }

  /// Convenience factory for `events.subscribe` with validated selectors.
  factory HerdrRequest.subscribe({
    required String id,
    required List<HerdrSubscription> subscriptions,
  }) {
    return HerdrRequest(
      id: id,
      method: 'events.subscribe',
      params: {'subscriptions': subscriptions.map((s) => s.toJson()).toList()},
    );
  }

  /// Convenience factory for the Protocol 22 `ping` handshake request.
  factory HerdrRequest.ping({required String id}) {
    return HerdrRequest(id: id, method: 'ping');
  }

  final String id;
  final String method;
  final Map<String, dynamic> params;

  bool get isMutating => HerdrMethods.isMutating(method);

  Map<String, dynamic> toJson() => {
    'id': id,
    'method': method,
    'params': params,
  };
}

/// Decoded RPC response frame matching `#/schemas/success_response` or
/// `#/schemas/error_response`.
sealed class HerdrResponse {
  const HerdrResponse();

  String get id;
}

final class HerdrSuccessResponse extends HerdrResponse {
  HerdrSuccessResponse({required this.id, required Map<String, dynamic> result})
    : result = _freezeJsonMap(result);

  @override
  final String id;
  final Map<String, dynamic> result;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HerdrSuccessResponse &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          _deepMapEquals(result, other.result);

  @override
  int get hashCode => Object.hash(id, _deepHash(result));
}

final class HerdrErrorResponse extends HerdrResponse {
  const HerdrErrorResponse({required this.id, required this.error});

  @override
  final String id;
  final HerdrRpcError error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HerdrErrorResponse &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          error == other.error;

  @override
  int get hashCode => Object.hash(id, error);
}

bool _deepValueEquals(Object? a, Object? b) {
  final stack = <(Object?, Object?)>[(a, b)];
  while (stack.isNotEmpty) {
    final (va, vb) = stack.removeLast();
    if (identical(va, vb)) continue;
    if (va is Map && vb is Map) {
      if (va.length != vb.length) return false;
      for (final entry in va.entries) {
        if (!vb.containsKey(entry.key)) return false;
        stack.add((entry.value, vb[entry.key]));
      }
    } else if (va is List && vb is List) {
      if (va.length != vb.length) return false;
      for (var i = 0; i < va.length; i++) {
        stack.add((va[i], vb[i]));
      }
    } else if (va != vb) {
      return false;
    }
  }
  return true;
}

bool _deepMapEquals(Map<String, dynamic> a, Map<String, dynamic> b) =>
    _deepValueEquals(a, b);

int _deepHash(Object? root) {
  if (root is! Map && root is! List) {
    return root.hashCode;
  }
  final rootObj = root as Object;
  final nodes = <Object>[];
  final stack = <Object>[rootObj];
  while (stack.isNotEmpty) {
    final current = stack.removeLast();
    nodes.add(current);
    if (current is Map) {
      for (final v in current.values) {
        if (v is Map) {
          stack.add(v);
        } else if (v is List) {
          stack.add(v);
        }
      }
    } else if (current is List) {
      for (final v in current) {
        if (v is Map) {
          stack.add(v);
        } else if (v is List) {
          stack.add(v);
        }
      }
    }
  }

  final hashes = Map<Object, int>.identity();
  int hashOf(Object? v) {
    if (v is Map || v is List) {
      return hashes[v]!;
    }
    return v.hashCode;
  }

  for (var i = nodes.length - 1; i >= 0; i--) {
    final node = nodes[i];
    if (node is Map) {
      // Order-independent entry XOR so reordered JSON object members hash equal.
      var h = node.length;
      for (final entry in node.entries) {
        h ^= Object.hash(entry.key, hashOf(entry.value));
      }
      hashes[node] = h;
    } else if (node is List) {
      hashes[node] = Object.hashAll(node.map(hashOf));
    }
  }
  return hashes[root]!;
}

Map<String, dynamic> _freezeJsonMap(Map<String, dynamic> root) {
  final rootCopy = <String, dynamic>{};
  final containers = <Object>[rootCopy];
  final stack = <(Object, Object)>[(root, rootCopy)];

  while (stack.isNotEmpty) {
    final (src, dst) = stack.removeLast();
    if (src is Map && dst is Map<String, dynamic>) {
      for (final entry in src.entries) {
        final key = entry.key as String;
        final v = entry.value;
        if (v is Map) {
          final child = <String, dynamic>{};
          dst[key] = child;
          containers.add(child);
          stack.add((v, child));
        } else if (v is List) {
          final child = List<Object?>.filled(v.length, null);
          dst[key] = child;
          containers.add(child);
          stack.add((v, child));
        } else {
          dst[key] = v;
        }
      }
    } else if (src is List && dst is List<Object?>) {
      for (var i = 0; i < src.length; i++) {
        final v = src[i];
        if (v is Map) {
          final child = <String, dynamic>{};
          dst[i] = child;
          containers.add(child);
          stack.add((v, child));
        } else if (v is List) {
          final child = List<Object?>.filled(v.length, null);
          dst[i] = child;
          containers.add(child);
          stack.add((v, child));
        } else {
          dst[i] = v;
        }
      }
    }
  }

  for (var i = containers.length - 1; i >= 0; i--) {
    final container = containers[i];
    if (container is Map<String, dynamic>) {
      for (final key in container.keys.toList()) {
        final v = container[key];
        if (v is Map<String, dynamic>) {
          container[key] = Map<String, dynamic>.unmodifiable(v);
        } else if (v is List<Object?>) {
          container[key] = List<Object?>.unmodifiable(v);
        }
      }
    } else if (container is List<Object?>) {
      for (var j = 0; j < container.length; j++) {
        final v = container[j];
        if (v is Map<String, dynamic>) {
          container[j] = Map<String, dynamic>.unmodifiable(v);
        } else if (v is List<Object?>) {
          container[j] = List<Object?>.unmodifiable(v);
        }
      }
    }
  }

  return Map<String, dynamic>.unmodifiable(rootCopy);
}

/// Incremental UTF-8 NDJSON line splitter enforcing [maxInboundLineBytes] before
/// decoding UTF-8 or JSON.
///
/// Tolerates `\r\n` and `\n` line terminators. Rejects lines exceeding
/// [maxInboundLineBytes] immediately with [HerdrTransportErrorKind.frameTooLarge]
/// and flags trailing incomplete bytes on [close] as
/// [HerdrTransportErrorKind.unexpectedEof].
final class NdjsonLineSplitter
    extends StreamTransformerBase<List<int>, String> {
  const NdjsonLineSplitter({
    this.maxLineBytes = maxInboundLineBytes,
    this.isOutcomeUnknown = false,
  });

  final int maxLineBytes;
  final bool isOutcomeUnknown;

  @override
  Stream<String> bind(Stream<List<int>> stream) {
    late StreamController<String> controller;
    StreamSubscription<List<int>>? subscription;
    _NdjsonLineSink? lineSink;

    void startListening() {
      final sink = _NdjsonLineSink(
        controller,
        maxLineBytes,
        isOutcomeUnknown,
        null,
        () => _ignoreCancelError(subscription?.cancel()),
      );
      lineSink = sink;
      try {
        subscription = stream.listen(
          sink.add,
          onError: sink.addError,
          onDone: sink.close,
          cancelOnError: false,
        );
        if (sink._failed) {
          _ignoreCancelError(subscription?.cancel());
        }
      } catch (e, st) {
        sink._failed = true;
        controller.addError(e, st);
        controller.close();
      }
    }

    Future<void>? stopListening() {
      lineSink?._failed = true;
      lineSink = null;
      final sub = subscription;
      subscription = null;
      return _ignoreCancelError(sub?.cancel());
    }

    if (stream.isBroadcast) {
      controller = StreamController<String>.broadcast(
        sync: true,
        onListen: startListening,
        onCancel: stopListening,
      );
    } else {
      controller = StreamController<String>(
        sync: true,
        onListen: startListening,
        onPause: () => subscription?.pause(),
        onResume: () => subscription?.resume(),
        onCancel: stopListening,
      );
    }
    return controller.stream;
  }
}

Future<void>? _ignoreCancelError(Future<void>? future) =>
    future?.catchError((Object _) {});

final class _NdjsonLineSink implements EventSink<List<int>> {
  _NdjsonLineSink(
    this._output,
    this._maxLineBytes,
    this._isOutcomeUnknown,
    this._isInvalidFrameRetryable, [
    this._onCancelUpstream,
  ]);

  final EventSink<String> _output;
  final int _maxLineBytes;
  final bool _isOutcomeUnknown;
  final bool Function()? _isInvalidFrameRetryable;
  final void Function()? _onCancelUpstream;
  final BytesBuilder _buffer = BytesBuilder();
  bool _failed = false;

  @override
  void add(List<int> chunk) {
    if (_failed) return;
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      final byte = chunk[i];
      if (byte == 0x0A) {
        final sliceLength = i - start;
        if (sliceLength > 0) {
          _buffer.add(chunk.sublist(start, i));
        }
        final rawBytes = _buffer.takeBytes();
        final lineLength =
            rawBytes.isNotEmpty && rawBytes[rawBytes.length - 1] == 0x0D
            ? rawBytes.length - 1
            : rawBytes.length;
        if (lineLength > _maxLineBytes) {
          _fail(
            HerdrTransportError(
              kind: HerdrTransportErrorKind.frameTooLarge,
              message:
                  'Inbound NDJSON line exceeded $_maxLineBytes bytes ($lineLength bytes).',
              isRetryable: false,
              isOutcomeUnknown: _isOutcomeUnknown,
            ),
          );
          return;
        }
        final view = lineLength == rawBytes.length
            ? rawBytes
            : Uint8List.sublistView(rawBytes, 0, lineLength);
        try {
          _output.add(utf8.decode(view, allowMalformed: false));
          if (_failed) return;
        } on FormatException catch (e) {
          _fail(
            HerdrTransportError(
              kind: HerdrTransportErrorKind.invalidFrame,
              message: 'Invalid UTF-8 in inbound NDJSON line: ${e.message}',
              isRetryable: _isInvalidFrameRetryable?.call() ?? false,
              isOutcomeUnknown: _isOutcomeUnknown,
            ),
          );
          return;
        }
        start = i + 1;
      } else {
        // Allow 1 extra byte temporarily only if this byte is '\r' at the
        // exact boundary (awaiting potential '\n' next). Any byte past
        // maxLineBytes + 1, or past maxLineBytes when not '\r', fails early.
        final pendingLength = _buffer.length + (i - start) + 1;
        if (pendingLength > _maxLineBytes + 1 ||
            (pendingLength == _maxLineBytes + 1 && byte != 0x0D)) {
          _buffer.clear();
          _fail(
            HerdrTransportError(
              kind: HerdrTransportErrorKind.frameTooLarge,
              message: 'Inbound NDJSON line exceeded $_maxLineBytes bytes.',
              isRetryable: false,
              isOutcomeUnknown: _isOutcomeUnknown,
            ),
          );
          return;
        }
      }
    }
    if (start < chunk.length) {
      _buffer.add(chunk.sublist(start));
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (_failed) return;
    _output.addError(error, stackTrace);
  }

  @override
  void close() {
    if (!_failed && _buffer.isNotEmpty) {
      final bufferedLen = _buffer.length;
      _buffer.clear();
      if (bufferedLen > _maxLineBytes) {
        _fail(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.frameTooLarge,
            message:
                'Inbound NDJSON line exceeded $_maxLineBytes bytes ($bufferedLen bytes at EOF).',
            isRetryable: false,
            isOutcomeUnknown: _isOutcomeUnknown,
          ),
        );
        return;
      }
      _output.addError(
        HerdrTransportError(
          kind: HerdrTransportErrorKind.unexpectedEof,
          message: 'Stream closed before trailing newline.',
          isRetryable: !_isOutcomeUnknown,
          isOutcomeUnknown: _isOutcomeUnknown,
        ),
      );
    }
    _output.close();
  }

  void _fail(HerdrTransportError error) {
    _failed = true;
    _onCancelUpstream?.call();
    _output.addError(error);
    _output.close();
  }
}

/// Pure Dart Protocol 22 NDJSON encoder/decoder and frame validator.
abstract final class HerdrProtocolCodec {
  /// Encodes [request] as UTF-8 NDJSON bytes terminated with `\n`.
  ///
  /// Validates `events.subscribe` payloads and enforces the `1 MiB`
  /// ([maxOutboundLineBytes]) outbound line guard before transmission.
  static Uint8List encodeRequestBytes(
    HerdrRequest request, {
    int maxBytes = maxOutboundLineBytes,
  }) {
    if (request.method == 'events.subscribe') {
      HerdrSubscription.validateParams(request.params);
    }
    final jsonLine = jsonEncode(request.toJson());
    final lineBytes = utf8.encode(jsonLine);
    if (lineBytes.length > maxBytes) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.requestTooLarge,
        message:
            'Outbound request "${request.method}" (${lineBytes.length} bytes) '
            'exceeded $maxBytes-byte limit.',
        isRetryable: false,
        isOutcomeUnknown: false,
      );
    }
    final framed = Uint8List(lineBytes.length + 1);
    framed.setAll(0, lineBytes);
    framed[lineBytes.length] = 0x0A;
    return framed;
  }

  /// Encodes [request] as a `\n`-terminated NDJSON line string.
  static String encodeRequestLine(
    HerdrRequest request, {
    int maxBytes = maxOutboundLineBytes,
  }) {
    final bytes = encodeRequestBytes(request, maxBytes: maxBytes);
    return utf8.decode(bytes);
  }

  /// Decodes and correlates an ordinary RPC response line against [expectedId].
  static HerdrResponse decodeResponseLine(
    String line, {
    required String expectedId,
    bool isMutating = false,
    int maxBytes = maxInboundLineBytes,
  }) {
    final withoutDelimiter = _trimTrailingDelimiter(line);
    if (utf8.encode(withoutDelimiter).length > maxBytes) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.frameTooLarge,
        message: 'Inbound RPC frame exceeded $maxBytes bytes.',
        isRetryable: false,
        isOutcomeUnknown: isMutating,
      );
    }
    final normalized = _rejectEmbeddedLineBreaks(
      withoutDelimiter,
      isOutcomeUnknown: isMutating,
    );
    final map = _decodeJsonObject(normalized, isOutcomeUnknown: isMutating);
    return parseResponseMap(
      map,
      expectedId: expectedId,
      isMutating: isMutating,
    );
  }

  /// Parses an already-decoded JSON response object and correlates [expectedId].
  static HerdrResponse parseResponseMap(
    Map<String, dynamic> map, {
    required String expectedId,
    bool isMutating = false,
  }) {
    final id = map['id'];
    if (id is! String) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidFrame,
        message: 'Response frame missing string "id".',
        isRetryable: false,
        isOutcomeUnknown: isMutating,
      );
    }
    if (id != expectedId) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidFrame,
        message: 'Response id "$id" did not match expected "$expectedId".',
        isRetryable: false,
        isOutcomeUnknown: isMutating,
      );
    }

    final hasResult = map.containsKey('result');
    final hasError = map.containsKey('error');
    if (hasResult && !hasError) {
      final result = map['result'];
      final resultMap = result is Map<String, dynamic>
          ? result
          : (result is Map ? result.cast<String, dynamic>() : null);
      if (resultMap != null) {
        final type = resultMap['type'];
        if (type is! String || type.isEmpty) {
          throw HerdrTransportError(
            kind: HerdrTransportErrorKind.invalidFrame,
            message:
                'Success response "result" missing non-empty string "type".',
            isRetryable: false,
            isOutcomeUnknown: isMutating,
          );
        }
        return HerdrSuccessResponse(id: id, result: resultMap);
      }
    } else if (hasError && !hasResult) {
      final error = map['error'];
      final errorMap = error is Map<String, dynamic>
          ? error
          : (error is Map ? error.cast<String, dynamic>() : null);
      if (errorMap != null) {
        try {
          return HerdrErrorResponse(
            id: id,
            error: HerdrRpcError.fromJson(errorMap),
          );
        } on FormatException catch (e) {
          throw HerdrTransportError(
            kind: HerdrTransportErrorKind.invalidFrame,
            message: 'Malformed error_response body: ${e.message}',
            isRetryable: false,
            isOutcomeUnknown: isMutating,
          );
        }
      }
    }

    throw HerdrTransportError(
      kind: HerdrTransportErrorKind.invalidFrame,
      message: 'Response frame must contain exactly one of "result" or "error" object.',
      isRetryable: false,
      isOutcomeUnknown: isMutating,
    );
  }
}

String _trimTrailingDelimiter(String line) {
  if (line.endsWith('\r\n')) {
    return line.substring(0, line.length - 2);
  }
  if (line.endsWith('\n')) {
    return line.substring(0, line.length - 1);
  }
  return line;
}

String _rejectEmbeddedLineBreaks(
  String stripped, {
  bool isRetryable = false,
  bool isOutcomeUnknown = false,
}) {
  if (stripped.contains('\n') || stripped.contains('\r')) {
    throw HerdrTransportError(
      kind: HerdrTransportErrorKind.invalidFrame,
      message: 'NDJSON frame must be a single line without embedded CR or LF.',
      isRetryable: isRetryable,
      isOutcomeUnknown: isOutcomeUnknown,
    );
  }
  return stripped;
}

Map<String, dynamic> _decodeJsonObject(
  String line, {
  bool isRetryable = false,
  bool isOutcomeUnknown = false,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(line);
  } on FormatException catch (e) {
    throw HerdrTransportError(
      kind: HerdrTransportErrorKind.invalidFrame,
      message: 'Malformed JSON frame: ${e.message}',
      isRetryable: isRetryable,
      isOutcomeUnknown: isOutcomeUnknown,
    );
  }
  if (decoded is Map<String, dynamic>) {
    return decoded;
  }
  if (decoded is Map) {
    return decoded.cast<String, dynamic>();
  }
  throw HerdrTransportError(
    kind: HerdrTransportErrorKind.invalidFrame,
    message: 'Expected JSON object frame.',
    isRetryable: isRetryable,
    isOutcomeUnknown: isOutcomeUnknown,
  );
}

/// Output frame yielded by [EventStreamDecoder].
sealed class EventStreamFrame {
  const EventStreamFrame();
}

/// Pre-acknowledgement frame confirming `result.type == "subscription_started"`.
final class EventStreamStartedFrame extends EventStreamFrame {
  const EventStreamStartedFrame();
}

/// Global Channel 2 event frame (`#/schemas/event`).
final class EventStreamGlobalFrame extends EventStreamFrame {
  const EventStreamGlobalFrame(this.envelope);

  final EventEnvelope envelope;
}

/// Targeted pane subscription event frame (`#/schemas/subscription_event`).
final class EventStreamPaneFrame extends EventStreamFrame {
  const EventStreamPaneFrame(this.envelope);

  final SubscriptionEventEnvelope envelope;
}

/// Two-phase NDJSON parser for `events.subscribe` streams (both global
/// Channel 2 and targeted pane subscription channels).
final class EventStreamDecoder {
  EventStreamDecoder({
    required this.expectedRequestId,
    this.isTargetedPaneStream = false,
    this.onUnknownEvent,
    this.maxLineBytes = maxInboundLineBytes,
  });

  final String expectedRequestId;
  final bool isTargetedPaneStream;
  final void Function(String eventName)? onUnknownEvent;
  final int maxLineBytes;

  bool _acknowledged = false;
  bool _bound = false;

  bool get isAcknowledged => _acknowledged;

  /// Binds a raw UTF-8 NDJSON byte stream directly to decoded [EventStreamFrame]s.
  ///
  /// Processes each delimited line synchronously as bytes arrive so an
  /// acknowledgement and a subsequent malformed UTF-8 or JSON frame in the same
  /// chunk still update [_acknowledged] in strict frame order. Supports at most
  /// one subscription per decoder instance.
  Stream<EventStreamFrame> bindByteStream(Stream<List<int>> byteStream) {
    if (_bound) {
      throw StateError(
        'EventStreamDecoder.bindByteStream can only be called once per decoder.',
      );
    }
    _bound = true;
    late StreamController<EventStreamFrame> controller;
    StreamSubscription<List<int>>? subscription;
    late _EventStreamByteSink byteSink;
    controller = StreamController<EventStreamFrame>(
      sync: true,
      onListen: () {
        byteSink = _EventStreamByteSink(
          this,
          controller,
          () => _ignoreCancelError(subscription?.cancel()),
        );
        try {
          subscription = byteStream.listen(
            byteSink.add,
            onError: byteSink.addError,
            onDone: byteSink.close,
            cancelOnError: false,
          );
          if (byteSink._closed) {
            _ignoreCancelError(subscription?.cancel());
          }
        } catch (e, st) {
          byteSink._closed = true;
          controller.addError(e, st);
          controller.close();
        }
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        byteSink._closed = true;
        return _ignoreCancelError(subscription?.cancel());
      },
    );
    return controller.stream;
  }

  /// Decodes a single NDJSON line from the subscription stream.
  ///
  /// Returns:
  /// - [EventStreamStartedFrame] once when `subscription_started` arrives.
  /// - [EventStreamGlobalFrame] or [EventStreamPaneFrame] in streaming phase.
  /// - `null` when an unrecognized global `event` name is skipped for forward
  ///   compatibility (§2.3).
  ///
  /// Throws:
  /// - [HerdrRpcError] if the server rejects `events.subscribe` pre-ack.
  /// - [HerdrTransportError] (`frameTooLarge` or `invalidFrame`) on oversized,
  ///   mismatched, or malformed frames.
  EventStreamFrame? decodeLine(String line) {
    final isRetryableGlobalInvalid = !isTargetedPaneStream;
    final withoutDelimiter = _trimTrailingDelimiter(line);
    if (utf8.encode(withoutDelimiter).length > maxLineBytes) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.frameTooLarge,
        message: 'Inbound subscription frame exceeded $maxLineBytes bytes.',
        isRetryable: false,
      );
    }
    final normalized = _rejectEmbeddedLineBreaks(
      withoutDelimiter,
      isRetryable: isRetryableGlobalInvalid,
    );

    final map = _decodeJsonObject(
      normalized,
      isRetryable: isRetryableGlobalInvalid,
    );

    if (!_acknowledged) {
      try {
        final response = HerdrProtocolCodec.parseResponseMap(
          map,
          expectedId: expectedRequestId,
        );
        switch (response) {
          case HerdrErrorResponse(:final error):
            throw error;
          case HerdrSuccessResponse(:final result):
            final type = result['type'];
            if (type != 'subscription_started') {
              throw HerdrTransportError(
                kind: HerdrTransportErrorKind.invalidFrame,
                message:
                    'Expected "subscription_started" ack, got "${type ?? 'null'}".',
                isRetryable: !isTargetedPaneStream,
              );
            }
            _acknowledged = true;
            return const EventStreamStartedFrame();
        }
      } on HerdrTransportError catch (e) {
        if (e.kind == HerdrTransportErrorKind.invalidFrame &&
            !isTargetedPaneStream) {
          throw HerdrTransportError(
            kind: e.kind,
            message: e.message,
            isRetryable: true,
            isOutcomeUnknown: e.isOutcomeUnknown,
            diagnostics: e.diagnostics,
          );
        }
        rethrow;
      }
    }

    try {
      if (isTargetedPaneStream) {
        return EventStreamPaneFrame(SubscriptionEventEnvelope.fromJson(map));
      }
      final envelope = EventEnvelope.tryParse(
        map,
        onUnknownEvent: onUnknownEvent,
      );
      if (envelope == null) {
        return null;
      }
      return EventStreamGlobalFrame(envelope);
    } on FormatException catch (e) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidFrame,
        message: 'Malformed subscription event frame: ${e.message}',
        isRetryable: !isTargetedPaneStream,
      );
    }
  }
}

final class _EventStreamByteSink implements EventSink<List<int>> {
  _EventStreamByteSink(this._decoder, this._output, this._onCancelUpstream) {
    _lineSink = _NdjsonLineSink(
      _LineForwarder(
        onLine: _handleLine,
        onError: _handleError,
        onClose: _handleClose,
      ),
      _decoder.maxLineBytes,
      false,
      () => !_decoder.isTargetedPaneStream,
    );
  }

  final EventStreamDecoder _decoder;
  final EventSink<EventStreamFrame> _output;
  final Future<void>? Function() _onCancelUpstream;
  late final _NdjsonLineSink _lineSink;
  bool _closed = false;

  @override
  void add(List<int> chunk) {
    if (_closed) return;
    _lineSink.add(chunk);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (_closed) return;
    _lineSink.addError(error, stackTrace);
  }

  @override
  void close() {
    if (_closed) return;
    _lineSink.close();
  }

  void _handleLine(String line) {
    if (_closed) return;
    try {
      final frame = _decoder.decodeLine(line);
      if (frame != null) {
        _output.add(frame);
      }
    } catch (e, st) {
      _closed = true;
      _lineSink._failed = true;
      final cancelFuture = _onCancelUpstream();
      if (cancelFuture != null) {
        unawaited(cancelFuture);
      }
      _output.addError(e, st);
      _output.close();
    }
  }

  void _handleError(Object error, [StackTrace? stackTrace]) {
    if (_closed) return;
    _closed = true;
    final cancelFuture = _onCancelUpstream();
    if (cancelFuture != null) {
      unawaited(cancelFuture);
    }
    if (error is HerdrTransportError &&
        error.kind == HerdrTransportErrorKind.unexpectedEof) {
      _output.addError(
        HerdrTransportError(
          kind: error.kind,
          message: error.message,
          isRetryable: !_decoder.isTargetedPaneStream,
          diagnostics: error.diagnostics,
        ),
        stackTrace,
      );
      _output.close();
      return;
    }
    _output.addError(error, stackTrace);
    _output.close();
  }

  void _handleClose() {
    if (_closed) return;
    _closed = true;
    if (!_decoder.isAcknowledged) {
      _output.addError(
        HerdrTransportError(
          kind: HerdrTransportErrorKind.unexpectedEof,
          message: 'Subscription stream closed before subscription_started acknowledgement.',
          isRetryable: !_decoder.isTargetedPaneStream,
        ),
      );
    }
    _output.close();
  }
}

final class _LineForwarder implements EventSink<String> {
  const _LineForwarder({
    required this.onLine,
    required this.onError,
    required this.onClose,
  });

  final void Function(String line) onLine;
  final void Function(Object error, [StackTrace? stackTrace]) onError;
  final void Function() onClose;

  @override
  void add(String event) => onLine(event);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      onError(error, stackTrace);

  @override
  void close() => onClose();
}
