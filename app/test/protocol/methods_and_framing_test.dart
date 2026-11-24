import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

void main() {
  group('HerdrRequestIdGenerator & HerdrRequest', () {
    test('generates monotonic string IDs starting at req-1', () {
      final gen = HerdrRequestIdGenerator();
      expect(gen.next(), 'req-1');
      expect(gen.next(), 'req-2');
      expect(gen.next(), 'req-3');
    });

    test('encodes NDJSON request with string id and trailing LF', () {
      final req = HerdrRequest.ping(id: 'req-1');
      final line = HerdrProtocolCodec.encodeRequestLine(req);
      expect(line.endsWith('\n'), isTrue);
      expect(line.endsWith('\r\n'), isFalse);
      final decoded = jsonDecode(line.trimRight()) as Map<String, dynamic>;
      expect(decoded, {
        'id': 'req-1',
        'method': 'ping',
        'params': <String, Object?>{},
      });
      expect(decoded['id'], isA<String>());
    });

    test('rejects empty id or method', () {
      expect(
        () => HerdrRequest(id: '', method: 'ping'),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidConfig,
          ),
        ),
      );
      expect(
        () => HerdrRequest(id: 'req-1', method: ''),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidConfig,
          ),
        ),
      );
    });
  });

  group('Outbound 1 MiB UTF-8 guard', () {
    test('allows exact 1,048,576 UTF-8 byte JSON line and rejects 1,048,577', () {
      const overheadPrefix =
          '{"id":"req-1","method":"pane.send_text","params":{"pane_id":"pane-1","text":"';
      const overheadSuffix = '"}}';
      final overheadBytes = utf8.encode(overheadPrefix + overheadSuffix).length;
      final remaining = maxOutboundLineBytes - overheadBytes;

      final exactReq = HerdrRequest(
        id: 'req-1',
        method: 'pane.send_text',
        params: {'pane_id': 'pane-1', 'text': 'a' * remaining},
      );
      final bytes = HerdrProtocolCodec.encodeRequestBytes(exactReq);
      // Framed bytes = 1 MiB JSON line + 1 byte '\n'.
      expect(bytes.length, maxOutboundLineBytes + 1);

      final tooLargeReq = HerdrRequest(
        id: 'req-1',
        method: 'pane.send_text',
        params: {'pane_id': 'pane-1', 'text': 'a' * (remaining + 1)},
      );
      expect(
        () => HerdrProtocolCodec.encodeRequestBytes(tooLargeReq),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.requestTooLarge,
              )
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isFalse),
        ),
      );
    });

    test('counts multi-byte UTF-8 bytes rather than UTF-16 code units', () {
      // 'é' is 1 UTF-16 code unit but 2 UTF-8 bytes.
      final baseOverhead = utf8
          .encode(
            '{"id":"req-1","method":"pane.send_text","params":{"pane_id":"pane-1","text":""}}',
          )
          .length;
      final maxAscii = maxOutboundLineBytes - baseOverhead;
      // Half as many 'é' characters + 2 bytes would exceed 1 MiB if > maxAscii.
      final charCount = (maxAscii ~/ 2) + 1;
      final req = HerdrRequest(
        id: 'req-1',
        method: 'pane.send_text',
        params: {'pane_id': 'pane-1', 'text': 'é' * charCount},
      );
      expect(
        () => HerdrProtocolCodec.encodeRequestBytes(req),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.requestTooLarge,
          ),
        ),
      );
    });
  });

  group('NdjsonLineSplitter & inbound 16 MiB guard', () {
    test(
      'splits LF and CRLF frames and handles chunked multi-byte UTF-8',
      () async {
        final utf8Bytes = utf8.encode('{"msg":"héllo 🚀"}\r\n{"msg":"ok"}\n');
        final chunks = <List<int>>[];
        // Split right through the middle of multi-byte sequences.
        for (var i = 0; i < utf8Bytes.length; i += 3) {
          chunks.add(
            utf8Bytes.sublist(
              i,
              i + 3 > utf8Bytes.length ? utf8Bytes.length : i + 3,
            ),
          );
        }

        final lines = await Stream<List<int>>.fromIterable(chunks)
            .transform(const NdjsonLineSplitter())
            .toList();
        expect(lines, ['{"msg":"héllo 🚀"}', '{"msg":"ok"}']);
      },
    );

    test(
      'allows exact 16 MiB line and rejects 16 MiB + 1 byte before LF',
      () async {
        final exact = Uint8List(maxInboundLineBytes + 1)
          ..fillRange(0, maxInboundLineBytes, 0x61)
          ..[maxInboundLineBytes] = 0x0A;

        final exactLines = await Stream<List<int>>.fromIterable([exact])
            .transform(const NdjsonLineSplitter())
            .toList();
        expect(exactLines.single.length, maxInboundLineBytes);

        final exactCrlf = Uint8List(maxInboundLineBytes + 2)
          ..fillRange(0, maxInboundLineBytes, 0x61)
          ..[maxInboundLineBytes] = 0x0D
          ..[maxInboundLineBytes + 1] = 0x0A;
        final crlfLines = await Stream<List<int>>.fromIterable([exactCrlf])
            .transform(const NdjsonLineSplitter())
            .toList();
        expect(crlfLines.single.length, maxInboundLineBytes);

        // Exact limit followed by CR and EOF must emit frameTooLarge (not unexpectedEof).
        final crAtCap = Uint8List(51)
          ..fillRange(0, 50, 0x61)
          ..[50] = 0x0D;
        await expectLater(
          Stream<List<int>>.fromIterable([crAtCap])
              .transform(const NdjsonLineSplitter(maxLineBytes: 50))
              .toList(),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.frameTooLarge,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse)
                .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isFalse),
          ),
        );

        // Even without a trailing newline, 16 MiB + 1 byte triggers frameTooLarge.
        final oversizedNoNewline = Uint8List(maxInboundLineBytes + 1)
          ..fillRange(0, maxInboundLineBytes + 1, 0x61);
        await expectLater(
          Stream<List<int>>.fromIterable([oversizedNoNewline])
              .transform(const NdjsonLineSplitter())
              .toList(),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.frameTooLarge,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );
      },
    );

    test(
      'emits unexpectedEof when stream closes mid-frame without LF',
      () async {
        await expectLater(
          Stream<List<int>>.fromIterable([utf8.encode('{"id":"req-1"')])
              .transform(const NdjsonLineSplitter())
              .toList(),
          throwsA(
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              HerdrTransportErrorKind.unexpectedEof,
            ),
          ),
        );
      },
    );

    test('propagates isOutcomeUnknown for mutating RPC frameTooLarge/unexpectedEof and rejects malformed UTF-8', () async {
      await expectLater(
        Stream<List<int>>.fromIterable([
              Uint8List(100)..fillRange(0, 100, 0x61),
            ])
            .transform(
              const NdjsonLineSplitter(
                maxLineBytes: 50,
                isOutcomeUnknown: true,
              ),
            )
            .toList(),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.frameTooLarge,
              )
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
        ),
      );

      await expectLater(
        Stream<List<int>>.fromIterable([utf8.encode('{"id":"req-1"')])
            .transform(const NdjsonLineSplitter(isOutcomeUnknown: true))
            .toList(),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.unexpectedEof,
              )
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
        ),
      );

      final controller = StreamController<List<int>>();
      final errors = <Object>[];
      final doneCompleter = Completer<void>();
      controller.stream
          .transform(const NdjsonLineSplitter())
          .listen(
            (_) => fail('Should not emit data after malformed UTF-8'),
            onError: errors.add,
            onDone: doneCompleter.complete,
            cancelOnError: false,
          );
      controller.add([0xFF, 0xFE, 0x0A]);
      // Output stream must close immediately while input controller stays open.
      await doneCompleter.future;
      expect(doneCompleter.isCompleted, isTrue);
      expect(errors.length, 1);
      expect(
        errors.single,
        isA<HerdrTransportError>().having(
          (e) => e.kind,
          'kind',
          HerdrTransportErrorKind.invalidFrame,
        ),
      );
      await controller.close();
    });

    test(
      'rejects \\r\\r\\n frame through splitter + decoder pipeline',
      () async {
        final lines = await Stream<List<int>>.fromIterable([
          utf8.encode('{"id":"req-1","result":{"type":"ok"}}\r\r\n'),
        ]).transform(const NdjsonLineSplitter()).toList();
        expect(
          () => HerdrProtocolCodec.decodeResponseLine(
            lines.single,
            expectedId: 'req-1',
          ),
          throwsA(
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              HerdrTransportErrorKind.invalidFrame,
            ),
          ),
        );
      },
    );
  });

  group('RPC response correlation & PingResult', () {
    test('correlates success_response and error_response by string id', () {
      final ok = HerdrProtocolCodec.decodeResponseLine(
        '{"id":"req-1","result":{"type":"pong","version":"0.9.0","protocol":22}}\r\n',
        expectedId: 'req-1',
      );
      expect(ok, isA<HerdrSuccessResponse>());
      final ping = PingResult.fromJson((ok as HerdrSuccessResponse).result);
      expect(ping.version, '0.9.0');
      expect(ping.protocol, 22);
      ping.assertSupportedProtocol();

      final err = HerdrProtocolCodec.decodeResponseLine(
        '{"id":"req-2","error":{"code":"not_found","message":"Pane missing"}}',
        expectedId: 'req-2',
        isMutating: true,
      );
      expect(
        err,
        const HerdrErrorResponse(
          id: 'req-2',
          error: HerdrRpcError(code: 'not_found', message: 'Pane missing'),
        ),
      );
    });

    test('rejects mismatched, numeric, empty result, or malformed response frames and strips LF/CRLF at limit', () {
      const okBody = '{"id":"req-1","result":{"type":"ok"}}';
      final bodyBytes = utf8.encode(okBody).length;
      expect(
        HerdrProtocolCodec.decodeResponseLine(
          '$okBody\n',
          expectedId: 'req-1',
          maxBytes: bodyBytes,
        ),
        isA<HerdrSuccessResponse>(),
      );
      expect(
        HerdrProtocolCodec.decodeResponseLine(
          '$okBody\r\n',
          expectedId: 'req-1',
          maxBytes: bodyBytes,
        ),
        isA<HerdrSuccessResponse>(),
      );

      expect(
        () => HerdrProtocolCodec.decodeResponseLine(
          '{"a":"${'x' * 80}\r"}\n',
          expectedId: 'req-1',
          isMutating: true,
          maxBytes: 64,
        ),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.frameTooLarge,
              )
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
        ),
      );
      expect(
        () => HerdrProtocolCodec.decodeResponseLine(
          '{"id":"req-1","result":{"type":"ok"}}\n{"id":"req-2","result":{"type":"ok"}}',
          expectedId: 'req-1',
          isMutating: true,
        ),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.invalidFrame,
              )
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
        ),
      );
      expect(
        () => HerdrProtocolCodec.decodeResponseLine(
          '{"id":"req-1","result":{}}',
          expectedId: 'req-1',
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidFrame,
          ),
        ),
      );

      final r1 = HerdrProtocolCodec.decodeResponseLine(
        '{"id":"req-1","result":{"type":"plugin_list","plugins":[{"id":"p1","name":"one"}]}}',
        expectedId: 'req-1',
      ) as HerdrSuccessResponse;
      final r2 = HerdrProtocolCodec.decodeResponseLine(
        '{"id":"req-1","result":{"plugins":[{"name":"one","id":"p1"}],"type":"plugin_list"}}',
        expectedId: 'req-1',
      ) as HerdrSuccessResponse;
      expect(r1, r2);
      expect(r1.hashCode, r2.hashCode);
      expect({r1}.contains(r2), isTrue);
      expect(
        () => (r1.result['plugins'] as List).add('x'),
        throwsUnsupportedError,
      );
      expect(
        () => ((r1.result['plugins'] as List).single as Map)['id'] = 'p2',
        throwsUnsupportedError,
      );

      // Deeply nested JSON does not overflow the stack during freeze/equality.
      Map<String, dynamic> deep = {'type': 'ok'};
      for (var i = 0; i < 4000; i++) {
        deep = {'type': 'ok', 'nested': deep};
      }
      final deepLine = jsonEncode({'id': 'req-1', 'result': deep});
      final d1 = HerdrProtocolCodec.decodeResponseLine(
        deepLine,
        expectedId: 'req-1',
      ) as HerdrSuccessResponse;
      final d2 = HerdrProtocolCodec.decodeResponseLine(
        deepLine,
        expectedId: 'req-1',
      ) as HerdrSuccessResponse;
      expect(d1, d2);
      expect(d1.hashCode, d2.hashCode);
      expect(
        () => HerdrProtocolCodec.decodeResponseLine(
          '{"id":"req-99","result":{"type":"ok"}}',
          expectedId: 'req-1',
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidFrame,
          ),
        ),
      );
      expect(
        () => HerdrProtocolCodec.decodeResponseLine(
          '{"id":1,"result":{"type":"ok"}}',
          expectedId: 'req-1',
        ),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidFrame,
          ),
        ),
      );
      expect(
        () => HerdrProtocolCodec.decodeResponseLine(
          'not-json',
          expectedId: 'req-1',
          isMutating: true,
        ),
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.invalidFrame,
              )
              .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isTrue),
        ),
      );
    });

    test('PingResult rejects protocol != 22 with fatal protocolMismatch', () {
      final wrong = PingResult.fromJson({
        'type': 'pong',
        'version': '0.8.0',
        'protocol': 21,
      });
      expect(wrong.isSupportedProtocol, isFalse);
      expect(
        wrong.assertSupportedProtocol,
        throwsA(
          isA<HerdrTransportError>()
              .having(
                (e) => e.kind,
                'kind',
                HerdrTransportErrorKind.protocolMismatch,
              )
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having(
                (e) => e.message,
                'message',
                contains('Expected 22, got 21'),
              ),
        ),
      );
    });
  });

  group('Subscriptions & Two-phase EventStreamDecoder', () {
    test(
      'HerdrSubscription.allGlobal contains all 24 exact global selectors',
      () {
        expect(HerdrSubscription.allGlobal.length, 24);
        final encoded = HerdrRequest.subscribe(
          id: 'req-2',
          subscriptions: HerdrSubscription.allGlobal,
        );
        final raw = jsonDecode(
          HerdrProtocolCodec.encodeRequestLine(encoded),
        ) as Map<String, dynamic>;
        final subs =
            (raw['params'] as Map<String, dynamic>)['subscriptions'] as List;
        expect(subs.length, 24);
        final types = subs.map((e) => (e as Map)['type']).toSet();
        expect(types, {
          'workspace.created',
          'workspace.updated',
          'workspace.metadata_updated',
          'workspace.renamed',
          'workspace.moved',
          'workspace.reordered',
          'workspace.closed',
          'workspace.focused',
          'worktree.created',
          'worktree.opened',
          'worktree.removed',
          'tab.created',
          'tab.closed',
          'tab.focused',
          'tab.renamed',
          'tab.moved',
          'pane.created',
          'pane.closed',
          'pane.updated',
          'pane.focused',
          'pane.moved',
          'pane.exited',
          'pane.agent_detected',
          'layout.updated',
        });
      },
    );

    test('validates targeted pane selectors and rejects invalid selectors before send', () {
      final validReq = HerdrRequest.subscribe(
        id: 'req-3',
        subscriptions: [
          PaneOutputMatchedSubscription(
            paneId: 'pane-1',
            source: ReadSource.recentUnwrapped,
            match: const SubstringOutputMatch('READY'),
            lines: 50,
            stripAnsi: true,
          ),
          const PaneAgentStatusChangedSubscription(
            paneId: 'pane-1',
            agentStatus: AgentStatus.blocked,
          ),
          const PaneScrollChangedSubscription(paneId: 'pane-1'),
        ],
      );
      expect(
        HerdrProtocolCodec.encodeRequestLine(validReq),
        contains('pane.output_matched'),
      );

      // Schema permits empty string pane_id on targeted selectors.
      final emptyPaneIdReq = HerdrRequest.subscribe(
        id: 'req-3a',
        subscriptions: [
          PaneOutputMatchedSubscription(
            paneId: '',
            source: ReadSource.visible,
            match: const SubstringOutputMatch('x'),
          ),
          const PaneAgentStatusChangedSubscription(paneId: ''),
          const PaneScrollChangedSubscription(paneId: ''),
        ],
      );
      expect(
        HerdrProtocolCodec.encodeRequestLine(emptyPaneIdReq),
        contains('"pane_id":""'),
      );

      final outOfRangeLinesReq = HerdrRequest(
        id: 'req-3b',
        method: 'events.subscribe',
        params: {
          'subscriptions': [
            {
              'type': 'pane.output_matched',
              'pane_id': 'pane-1',
              'source': 'visible',
              'match': {'type': 'substring', 'value': 'DONE'},
              'lines': 4294967296,
            },
          ],
        },
      );
      expect(
        () => HerdrProtocolCodec.encodeRequestBytes(outOfRangeLinesReq),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidConfig,
          ),
        ),
      );

      final invalidReq = HerdrRequest(
        id: 'req-4',
        method: 'events.subscribe',
        params: {
          'subscriptions': [
            {'type': 'pane.output_changed', 'pane_id': 'pane-1'},
          ],
        },
      );
      expect(
        () => HerdrProtocolCodec.encodeRequestBytes(invalidReq),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidConfig,
          ),
        ),
      );

      final nullStripAnsiReq = HerdrRequest(
        id: 'req-5',
        method: 'events.subscribe',
        params: {
          'subscriptions': [
            {
              'type': 'pane.output_matched',
              'pane_id': 'pane-1',
              'source': 'visible',
              'match': {'type': 'substring', 'value': 'DONE'},
              'strip_ansi': null,
            },
          ],
        },
      );
      expect(
        () => HerdrProtocolCodec.encodeRequestBytes(nullStripAnsiReq),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidConfig,
          ),
        ),
      );
    });

    test('handles two-phase targeted pane stream ack and events', () {
      final decoder = EventStreamDecoder(
        expectedRequestId: 'req-7',
        isTargetedPaneStream: true,
      );
      expect(
        decoder.decodeLine(
          '{"id":"req-7","result":{"type":"subscription_started"}}',
        ),
        isA<EventStreamStartedFrame>(),
      );
      final frame = decoder.decodeLine(
        '{"event":"pane.scroll_changed","data":{"pane_id":"pane-1","workspace_id":"ws-1","scroll":{"offset_from_bottom":0,"max_offset_from_bottom":50,"viewport_rows":24}}}',
      );
      expect(frame, isA<EventStreamPaneFrame>());
      expect(
        (frame as EventStreamPaneFrame).envelope.event,
        SubscriptionEventKind.paneScrollChanged,
      );
      expect(
        () => decoder.decodeLine('{"event":"unknown_targeted","data":{}}'),
        throwsA(
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.invalidFrame,
          ),
        ),
      );
    });

    test('handles two-phase global stream ack, events, and unknown event skip', () {
      final skipped = <String>[];
      final decoder = EventStreamDecoder(
        expectedRequestId: 'req-2',
        onUnknownEvent: skipped.add,
      );

      expect(decoder.isAcknowledged, isFalse);
      final ack = decoder.decodeLine(
        '{"id":"req-2","result":{"type":"subscription_started"}}',
      );
      expect(ack, isA<EventStreamStartedFrame>());
      expect(decoder.isAcknowledged, isTrue);

      final unknown = decoder.decodeLine(
        '{"event":"future_event_v23","data":{"type":"future_event_v23","x":1}}',
      );
      expect(unknown, isNull);
      expect(skipped, ['future_event_v23']);

      final known = decoder.decodeLine(
        '{"event":"workspace_focused","data":{"type":"workspace_focused","workspace_id":"ws-1"}}',
      );
      expect(known, isA<EventStreamGlobalFrame>());
      expect(
        (known as EventStreamGlobalFrame).envelope.data,
        const WorkspaceFocusedEvent(workspaceId: 'ws-1'),
      );
    });

    test(
      'rejects pre-ack error_response and malformed streaming frames',
      () async {
        final errDecoder = EventStreamDecoder(expectedRequestId: 'req-2');
        expect(
          () => errDecoder.decodeLine(
            '{"id":"req-2","error":{"code":"invalid_subscription","message":"bad"}}',
          ),
          throwsA(isA<HerdrRpcError>()),
        );

        final mismatchAckDecoder = EventStreamDecoder(
          expectedRequestId: 'req-2',
        );
        expect(
          () => mismatchAckDecoder.decodeLine(
            '{"id":"req-9","result":{"type":"subscription_started"}}',
          ),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.invalidFrame,
                )
                .having((e) => e.isRetryable, 'isRetryable', isTrue),
          ),
        );
        expect(
          () =>
              EventStreamDecoder(expectedRequestId: 'req-2')
                  .decodeLine('not-json'),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.invalidFrame,
                )
                .having((e) => e.isRetryable, 'isRetryable', isTrue),
          ),
        );
        expect(
          () => EventStreamDecoder(
            expectedRequestId: 'req-2',
            isTargetedPaneStream: true,
          ).decodeLine('not-json'),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.invalidFrame,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );

        final badEventDecoder = EventStreamDecoder(expectedRequestId: 'req-2')
          ..decodeLine(
            '{"id":"req-2","result":{"type":"subscription_started"}}',
          );
        expect(
          () => badEventDecoder.decodeLine('{"event":"workspace_focused"}'),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.invalidFrame,
                )
                .having((e) => e.isRetryable, 'isRetryable', isTrue),
          ),
        );
        expect(
          () => badEventDecoder.decodeLine('not-json'),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.invalidFrame,
                )
                .having((e) => e.isRetryable, 'isRetryable', isTrue),
          ),
        );
        final oversizedChannel2Decoder =
            EventStreamDecoder(expectedRequestId: 'req-2', maxLineBytes: 64)
              ..decodeLine(
                '{"id":"req-2","result":{"type":"subscription_started"}}',
              );
        expect(
          () => oversizedChannel2Decoder.decodeLine('{"a":"${'x' * 80}\r"}\n'),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.frameTooLarge,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );

        // Post-ack malformed UTF-8 in the SAME chunk as ack with async consumption
        // must still emit retryable invalidFrame on Channel 2.
        final ch2Decoder = EventStreamDecoder(expectedRequestId: 'req-2');
        final singleChunk = <int>[
          ...utf8.encode(
            '{"id":"req-2","result":{"type":"subscription_started"}}\n',
          ),
          0xFF,
          0xFE,
          0x0A,
        ];
        final received = <EventStreamFrame>[];
        HerdrTransportError? terminalError;
        try {
          await for (final frame in ch2Decoder.bindByteStream(
            Stream<List<int>>.fromIterable([singleChunk]),
          )) {
            received.add(frame);
          }
        } on HerdrTransportError catch (e) {
          terminalError = e;
        }
        expect(received.length, 1);
        expect(received.single, isA<EventStreamStartedFrame>());
        expect(terminalError?.kind, HerdrTransportErrorKind.invalidFrame);
        expect(terminalError?.isRetryable, isTrue);

        // Oversize on Channel 2 byte stream must remain non-retryable frameTooLarge,
        // and binding a second time, listening twice on broadcast, or empty EOF pre-ack fail cleanly.
        final ch2Oversize = EventStreamDecoder(
          expectedRequestId: 'req-2',
          maxLineBytes: 64,
        );
        final oversizeStream = ch2Oversize.bindByteStream(
          Stream<List<int>>.fromIterable([
            utf8.encode(
              '{"id":"req-2","result":{"type":"subscription_started"}}\n',
            ),
            utf8.encode('{"a":"${'x' * 80}"}\n'),
          ]),
        );
        expect(oversizeStream.isBroadcast, isFalse);
        await expectLater(
          oversizeStream.toList(),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.frameTooLarge,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse)
                .having((e) => e.isOutcomeUnknown, 'isOutcomeUnknown', isFalse),
          ),
        );
        expect(
          () => ch2Oversize.bindByteStream(const Stream<List<int>>.empty()),
          throwsStateError,
        );

        // Broadcast source yields a single-subscription stream (2nd listen throws StateError).
        final broadcastSrc = StreamController<List<int>>.broadcast();
        final singleSubFromBroadcast = EventStreamDecoder(
          expectedRequestId: 'req-2',
        ).bindByteStream(broadcastSrc.stream);
        expect(singleSubFromBroadcast.isBroadcast, isFalse);
        final firstSub = singleSubFromBroadcast.listen((_) {});
        expect(() => singleSubFromBroadcast.listen((_) {}), throwsStateError);
        await firstSub.cancel();
        await broadcastSrc.close();

        // Empty EOF before subscription_started emits unexpectedEof.
        await expectLater(
          EventStreamDecoder(expectedRequestId: 'req-2')
              .bindByteStream(const Stream<List<int>>.empty())
              .toList(),
          throwsA(
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              HerdrTransportErrorKind.unexpectedEof,
            ),
          ),
        );

        // Already-listened single-subscription source surfaces StateError to the bound stream.
        final singleCtrl = StreamController<List<int>>();
        final origSub = singleCtrl.stream.listen((_) {});
        await expectLater(
          EventStreamDecoder(expectedRequestId: 'req-2')
              .bindByteStream(singleCtrl.stream)
              .toList(),
          throwsStateError,
        );
        await origSub.cancel();
        await singleCtrl.close();

        // Paused downstream cancels upstream immediately on terminal framing error.
        var upstreamCancelled = false;
        final pauseCtrl = StreamController<List<int>>(
          sync: true,
          onCancel: () => upstreamCancelled = true,
        );
        late StreamSubscription<EventStreamFrame> pausedSub;
        final done = Completer<void>();
        final pauseErrors = <Object>[];
        pausedSub =
            EventStreamDecoder(expectedRequestId: 'req-2', maxLineBytes: 64)
                .bindByteStream(pauseCtrl.stream)
                .listen(
                  (_) => pausedSub.pause(),
                  onError: pauseErrors.add,
                  onDone: done.complete,
                );
        pauseCtrl.add(
          utf8.encode(
            '{"id":"req-2","result":{"type":"subscription_started"}}\n'
            '{"a":"${'x' * 80}"}\n',
          ),
        );
        expect(upstreamCancelled, isTrue);
        pausedSub.resume();
        await done.future;
        await pausedSub.cancel();
        expect(pauseErrors.single, isA<HerdrTransportError>());
        await pauseCtrl.close();

        // Targeted pane partial EOF and empty EOF are both non-retryable.
        await expectLater(
          EventStreamDecoder(
                expectedRequestId: 'req-8',
                isTargetedPaneStream: true,
              )
              .bindByteStream(
                Stream<List<int>>.fromIterable([utf8.encode('{"id":"req-8"')]),
              )
              .toList(),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.unexpectedEof,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );
        await expectLater(
          EventStreamDecoder(
            expectedRequestId: 'req-8',
            isTargetedPaneStream: true,
          ).bindByteStream(const Stream<List<int>>.empty()).toList(),
          throwsA(
            isA<HerdrTransportError>()
                .having(
                  (e) => e.kind,
                  'kind',
                  HerdrTransportErrorKind.unexpectedEof,
                )
                .having((e) => e.isRetryable, 'isRetryable', isFalse),
          ),
        );

        // Paused downstream cancels upstream immediately on JSON decode error, and
        // failing upstream cancel() futures never leak uncaught errors.
        var jsonCancelCount = 0;
        final jsonPauseCtrl = StreamController<List<int>>(
          sync: true,
          onCancel: () async {
            jsonCancelCount += 1;
            throw StateError('cleanup failed');
          },
        );
        late StreamSubscription<EventStreamFrame> jsonPausedSub;
        final jsonDone = Completer<void>();
        final jsonErrors = <Object>[];
        jsonPausedSub = EventStreamDecoder(expectedRequestId: 'req-2')
            .bindByteStream(jsonPauseCtrl.stream)
            .listen(
              (_) => jsonPausedSub.pause(),
              onError: jsonErrors.add,
              onDone: jsonDone.complete,
            );
        jsonPauseCtrl.add(
          utf8.encode(
            '{"id":"req-2","result":{"type":"subscription_started"}}\n'
            'not-json\n',
          ),
        );
        expect(jsonCancelCount, 1);
        jsonPausedSub.resume();
        await jsonDone.future;
        await jsonPausedSub.cancel();
        expect(jsonErrors.single, isA<HerdrTransportError>());
        await jsonPauseCtrl.close();

        // Standalone NdjsonLineSplitter cancels paused upstream immediately on oversize.
        var splitterCancelled = false;
        final splitterCtrl = StreamController<List<int>>(
          sync: true,
          onCancel: () => splitterCancelled = true,
        );
        late StreamSubscription<String> splitterSub;
        final splitterDone = Completer<void>();
        final splitterErrors = <Object>[];
        splitterSub = splitterCtrl.stream
            .transform(const NdjsonLineSplitter(maxLineBytes: 32))
            .listen(
              (_) => splitterSub.pause(),
              onError: splitterErrors.add,
              onDone: splitterDone.complete,
            );
        splitterCtrl.add(utf8.encode('{"ok":1}\n${'a' * 40}\n'));
        expect(splitterCancelled, isTrue);
        splitterSub.resume();
        await splitterDone.future;
        await splitterSub.cancel();
        expect(
          splitterErrors.single,
          isA<HerdrTransportError>().having(
            (e) => e.kind,
            'kind',
            HerdrTransportErrorKind.frameTooLarge,
          ),
        );
        await splitterCtrl.close();

        // Standalone NdjsonLineSplitter preserves broadcast streams, detaches upstream
        // when the last listener cancels, and cancels upstream on oversize/UTF-8 errors.
        var broadcastCancelCount = 0;
        final broadcastBytes = StreamController<List<int>>.broadcast(
          sync: true,
          onCancel: () => broadcastCancelCount += 1,
        );
        final broadcastLines = broadcastBytes.stream.transform(
          const NdjsonLineSplitter(maxLineBytes: 32),
        );
        expect(broadcastLines.isBroadcast, isTrue);
        final outA = <String>[];
        final outB = <String>[];
        final subA = broadcastLines.listen(outA.add);
        final subB = broadcastLines.listen(outB.add);
        broadcastBytes.add(utf8.encode('{"n":1}\n'));
        expect(outA, ['{"n":1}']);
        expect(outB, ['{"n":1}']);
        await subA.cancel();
        expect(broadcastCancelCount, 0);
        await subB.cancel();
        expect(broadcastCancelCount, 1);
        await broadcastBytes.close();

        for (final scenario in [
          (
            payload: utf8.encode('${'x' * 40}\n'),
            kind: HerdrTransportErrorKind.frameTooLarge,
          ),
          (
            payload: [0xFF, 0xFE, 0x0A],
            kind: HerdrTransportErrorKind.invalidFrame,
          ),
        ]) {
          var errCancelCount = 0;
          final errCtrl = StreamController<List<int>>.broadcast(
            sync: true,
            onCancel: () => errCancelCount += 1,
          );
          final errStream = errCtrl.stream.transform(
            const NdjsonLineSplitter(maxLineBytes: 32),
          );
          final errs1 = <Object>[];
          final errs2 = <Object>[];
          final done1 = Completer<void>();
          final done2 = Completer<void>();
          errStream.listen((_) {}, onError: errs1.add, onDone: done1.complete);
          final sub2 = errStream.listen(
            (_) {},
            onError: errs2.add,
            onDone: done2.complete,
          );
          // Pause one listener so `done` is deferred and immediate upstream cancel
          // is isolated from broadcast last-listener cleanup.
          sub2.pause();
          errCtrl.add(scenario.payload);
          expect(errCancelCount, 1);
          sub2.resume();
          await Future.wait([done1.future, done2.future]);
          await sub2.cancel();
          expect(
            errs1.single,
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              scenario.kind,
            ),
          );
          expect(
            errs2.single,
            isA<HerdrTransportError>().having(
              (e) => e.kind,
              'kind',
              scenario.kind,
            ),
          );
          await errCtrl.close();
        }
      },
    );
  });

  group('Canonical read-only vs mutating allowlist (102 methods)', () {
    const expectedReadOnly = <String>[
      'ping',
      'session.snapshot',
      'server.agent_manifests',
      'events.subscribe',
      'events.wait',
      'workspace.list',
      'workspace.get',
      'worktree.list',
      'tab.list',
      'tab.get',
      'agent.list',
      'agent.get',
      'agent.read',
      'agent.explain',
      'agent.wait',
      'pane.layout',
      'pane.process_info',
      'pane.neighbor',
      'pane.edges',
      'pane.selection.read',
      'pane.list',
      'pane.current',
      'pane.get',
      'pane.read',
      'pane.graphics.info',
      'pane.wait_for_output',
      'layout.export',
      'integration.list',
      'plugin.list',
      'plugin.action.list',
      'plugin.log.list',
    ];

    const expectedMutating = <String>[
      'server.stop',
      'server.live_handoff',
      'server.reload_config',
      'server.reload_agent_manifests',
      'notification.show',
      'product_announcement.dismiss',
      'release_notes.dismiss',
      'command.invoke',
      'client.window_title.set',
      'client.window_title.clear',
      'client_shell.surface.set',
      'workspace.create',
      'workspace.focus',
      'workspace.rename',
      'workspace.move',
      'workspace.move_block',
      'workspace.report_metadata',
      'workspace.close',
      'worktree.create',
      'worktree.open',
      'worktree.remove',
      'tab.create',
      'tab.focus',
      'tab.rename',
      'tab.move',
      'tab.close',
      'agent.send_keys',
      'agent.rename',
      'agent.view.set',
      'agent.view.clear',
      'agent.focus',
      'agent.start',
      'agent.prompt',
      'pane.split',
      'pane.swap',
      'pane.move',
      'pane.zoom',
      'layout.apply',
      'layout.set_split_ratio',
      'pane.focus_direction',
      'pane.resize',
      'pane.scroll',
      'pane.edit_scrollback',
      'pane.copy_motion',
      'pane.copy_search',
      'pane.focus',
      'pane.input.set',
      'pane.link.activate',
      'pane.rename',
      'pane.send_text',
      'pane.send_keys',
      'pane.send_input',
      'pane.graphics.set',
      'pane.graphics.clear',
      'pane.report_agent',
      'pane.report_agent_session',
      'pane.report_metadata',
      'pane.clear_agent_authority',
      'pane.release_agent',
      'pane.close',
      'popup.close',
      'integration.install',
      'integration.uninstall',
      'plugin.link',
      'plugin.unlink',
      'plugin.enable',
      'plugin.disable',
      'plugin.action.invoke',
      'plugin.pane.open',
      'plugin.pane.focus',
      'plugin.pane.close',
    ];

    test('classifies all 102 schema methods directly against captured schema and defaults unknown to mutating', () {
      final schemaDoc = jsonDecode(
        File('../docs/protocol/herdr-protocol-22.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final requestVariants =
          ((schemaDoc['schemas'] as Map<String, dynamic>)['request']
                  as Map<String, dynamic>)['oneOf']
              as List;
      final schemaMethods = requestVariants
          .map(
            (v) =>
                ((v as Map)['properties'] as Map)['method']['const'] as String,
          )
          .toSet();

      expect(HerdrMethods.knownMethods, schemaMethods);
      expect(
        expectedReadOnly.toSet().union(expectedMutating.toSet()),
        schemaMethods,
      );
      expect(HerdrMethods.readOnlyMethods, expectedReadOnly.toSet());

      for (final m in expectedReadOnly) {
        expect(
          HerdrMethods.isMutating(m),
          isFalse,
          reason: '$m should be read-only',
        );
        expect(HerdrMethods.isReadOnly(m), isTrue);
      }
      for (final m in expectedMutating) {
        expect(
          HerdrMethods.isMutating(m),
          isTrue,
          reason: '$m should be mutating',
        );
        expect(HerdrMethods.isReadOnly(m), isFalse);
      }
      expect(HerdrMethods.isMutating('future.unknown_rpc'), isTrue);
    });
  });
}
