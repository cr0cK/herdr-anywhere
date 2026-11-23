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
      params: {
        'subscriptions': subscriptions.map((s) => s.toJson()).toList(),
      },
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
  if (identical(a, b)) return true;
  if (a is Map<String, dynamic> && b is Map<String, dynamic>) {
    return _deepMapEquals(a, b);
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepValueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

bool _deepMapEquals(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key)) return false;
    if (!_deepValueEquals(entry.value, b[entry.key])) return false;
  }
  return true;
}

int _deepHash(Object? value) {
  if (value is Map) {
    var hash = 0;
    for (final entry in value.entries) {
      hash ^= Object.hash(entry.key, _deepHash(entry.value));
    }
    return hash;
  }
  if (value is List) {
    return Object.hashAll(value.map(_deepHash));
  }
  return value.hashCode;
}

Map<String, dynamic> _freezeJsonMap(Map<String, dynamic> map) {
  return Map<String, dynamic>.unmodifiable({
    for (final entry in map.entries) entry.key: _freezeJsonValue(entry.value),
  });
}

Object? _freezeJsonValue(Object? value) {
  if (value is Map<String, dynamic>) {
    return _freezeJsonMap(value);
  }
  if (value is Map) {
    return _freezeJsonMap(value.cast<String, dynamic>());
  }
  if (value is List) {
    return List<Object?>.unmodifiable(value.map(_freezeJsonValue));
  }
  return value;
}

/// Incremental UTF-8 NDJSON line splitter enforcing [maxInboundLineBytes] before
/// decoding UTF-8 or JSON.
///
/// Tolerates `\r\n` and `\n` line terminators. Rejects lines exceeding
/// [maxInboundLineBytes] immediately with [HerdrTransportErrorKind.frameTooLarge]
/// and flags trailing incomplete bytes on [close] as
/// [HerdrTransportErrorKind.unexpectedEof].
final class NdjsonLineSplitter extends StreamTransformerBase<List<int>, String> {
  const NdjsonLineSplitter({
    this.maxLineBytes = maxInboundLineBytes,
    this.isOutcomeUnknown = false,
  });

  final int maxLineBytes;
  final bool isOutcomeUnknown;

  @override
  Stream<String> bind(Stream<List<int>> stream) {
    return Stream<String>.eventTransformed(
      stream,
      (sink) => _NdjsonLineSink(sink, maxLineBytes, isOutcomeUnknown),
    );
  }
}

final class _NdjsonLineSink implements EventSink<List<int>> {
  _NdjsonLineSink(this._output, this._maxLineBytes, this._isOutcomeUnknown);

  final EventSink<String> _output;
  final int _maxLineBytes;
  final bool _isOutcomeUnknown;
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
        } on FormatException catch (e) {
          _fail(
            HerdrTransportError(
              kind: HerdrTransportErrorKind.invalidFrame,
              message: 'Invalid UTF-8 in inbound NDJSON line: ${e.message}',
              isRetryable: false,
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
      _buffer.clear();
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
    final normalized = _stripTrailingLineEnding(
      line,
      isOutcomeUnknown: isMutating,
    );
    if (utf8.encode(normalized).length > maxBytes) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.frameTooLarge,
        message: 'Inbound RPC frame exceeded $maxBytes bytes.',
        isRetryable: false,
        isOutcomeUnknown: isMutating,
      );
    }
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
            message: 'Success response "result" missing non-empty string "type".',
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
      message:
          'Response frame must contain exactly one of "result" or "error" object.',
      isRetryable: false,
      isOutcomeUnknown: isMutating,
    );
  }
}

String _stripTrailingLineEnding(String line, {bool isOutcomeUnknown = false}) {
  var stripped = line;
  if (stripped.endsWith('\r\n')) {
    stripped = stripped.substring(0, stripped.length - 2);
  } else if (stripped.endsWith('\n') || stripped.endsWith('\r')) {
    stripped = stripped.substring(0, stripped.length - 1);
  }
  if (stripped.contains('\n') || stripped.contains('\r')) {
    throw HerdrTransportError(
      kind: HerdrTransportErrorKind.invalidFrame,
      message: 'NDJSON frame must be a single line without embedded CR or LF.',
      isRetryable: false,
      isOutcomeUnknown: isOutcomeUnknown,
    );
  }
  return stripped;
}

Map<String, dynamic> _decodeJsonObject(
  String line, {
  bool isOutcomeUnknown = false,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(line);
  } on FormatException catch (e) {
    throw HerdrTransportError(
      kind: HerdrTransportErrorKind.invalidFrame,
      message: 'Malformed JSON frame: ${e.message}',
      isRetryable: false,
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
    isRetryable: false,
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

  bool get isAcknowledged => _acknowledged;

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
    final normalized = _stripTrailingLineEnding(line);
    if (utf8.encode(normalized).length > maxLineBytes) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.frameTooLarge,
        message: 'Inbound subscription frame exceeded $maxLineBytes bytes.',
        isRetryable: false,
      );
    }

    final map = _decodeJsonObject(normalized);

    if (!_acknowledged) {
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
              isRetryable: false,
            );
          }
          _acknowledged = true;
          return const EventStreamStartedFrame();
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
        isRetryable: false,
      );
    }
  }
}
