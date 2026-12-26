import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

class FakeTransport implements BridgeTransport {
  final List<String> sent = [];
  Object? failure;

  @override
  Future<void> send(String message) async {
    final error = failure;
    if (error != null) throw error;
    sent.add(message);
  }

  List<Map<String, Object?>> get sentMaps => [
        for (final raw in sent) asJsonObject(jsonDecode(raw))!,
      ];
}

Future<BridgeEndpoint> _readyEndpoint(
  FakeTransport transport, {
  List<String> capabilities = const [],
  List<String> runtimeCapabilities = const ['events'],
  void Function(Object error, Object? raw)? onProtocolError,
}) async {
  final endpoint = BridgeEndpoint(
    transport: transport,
    capabilities: capabilities,
    onProtocolError: onProtocolError,
  );
  final ready = endpoint.ready;
  endpoint.handleMessage(
    jsonEncode({
      'kind': 'hello',
      'runtime': 'test-runtime/1.0',
      'protocolMin': 1,
      'protocolMax': 1,
      'capabilities': runtimeCapabilities,
    }),
  );
  await ready;
  return endpoint;
}

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('handshake', () {
    test('accepts hello, negotiates protocol and sends welcome', () async {
      final transport = FakeTransport();
      final endpoint = BridgeEndpoint(
        transport: transport,
        capabilities: ['host-capability'],
      );
      final ready = endpoint.ready;
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'hello',
          'runtime': 'test-runtime/1.0',
          'protocolMin': 1,
          'protocolMax': 1,
          'capabilities': ['events'],
        }),
      );
      final session = await ready;
      expect(session.protocol, 1);
      expect(session.runtime, 'test-runtime/1.0');
      expect(session.runtimeCapabilities, ['events']);
      expect(endpoint.protocol, 1);
      expect(endpoint.isReady, isTrue);
      final welcome = transport.sentMaps.single;
      expect(welcome['kind'], 'welcome');
      expect(welcome['v'], 1);
      expect(welcome['protocol'], 1);
      expect(welcome['capabilities'], ['host-capability', 'cancel']);
    });

    test('rejects incompatible protocol version', () async {
      final transport = FakeTransport();
      final endpoint = BridgeEndpoint(transport: transport);
      final ready = endpoint.ready;
      final rejected = expectLater(
        ready,
        throwsA(
          isA<BridgeRejectedException>().having(
            (e) => e.code,
            'code',
            'unsupported-protocol',
          ),
        ),
      );
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'hello',
          'runtime': 'future-runtime',
          'protocolMin': 2,
          'protocolMax': 3,
        }),
      );
      await rejected;
      expect(endpoint.protocol, isNull);
      final reject = transport.sentMaps.single;
      expect(reject['kind'], 'reject');
      expect(reject['reason'], 'unsupported-protocol');
      expect(
        () => endpoint.call('any'),
        throwsA(isA<BridgeNotReadyException>()),
      );
    });

    test('rejects malformed hello', () async {
      final transport = FakeTransport();
      final endpoint = BridgeEndpoint(transport: transport);
      final ready = endpoint.ready;
      final rejected = expectLater(
        ready,
        throwsA(
          isA<BridgeRejectedException>().having(
            (e) => e.code,
            'code',
            'invalid-handshake',
          ),
        ),
      );
      endpoint.handleMessage(
        jsonEncode({'kind': 'hello', 'runtime': 'bad', 'protocolMin': 3}),
      );
      await rejected;
      expect(transport.sentMaps.single['reason'], 'invalid-handshake');
    });

    test('ignores duplicate hello and reports it', () async {
      final transport = FakeTransport();
      final errors = <Object>[];
      final endpoint = await _readyEndpoint(
        transport,
        onProtocolError: (error, raw) => errors.add(error),
      );
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'hello',
          'runtime': 'again',
          'protocolMin': 1,
          'protocolMax': 1,
        }),
      );
      await _flush();
      expect(errors.single, isA<BridgeProtocolException>());
      expect(
        transport.sentMaps.where((m) => m['kind'] == 'welcome').length,
        1,
      );
    });

    test('reports remote reject messages', () async {
      final transport = FakeTransport();
      final errors = <Object>[];
      final endpoint = BridgeEndpoint(
        transport: transport,
        onProtocolError: (error, raw) => errors.add(error),
      );
      final ready = endpoint.ready;
      final rejected = expectLater(
        ready,
        throwsA(isA<BridgeRejectedException>()),
      );
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'reject',
          'v': 1,
          'reason': 'unsupported-protocol',
          'message': 'nope',
        }),
      );
      await rejected;
      expect(errors.single, isA<BridgeRejectedException>());
    });
  });

  group('outgoing requests', () {
    test('sends request, resolves result and decodes typed result', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      final resultFuture = endpoint.call(
        'echo',
        params: {'text': 'hello / world'},
      );
      await _flush();
      final request = transport.sentMaps.single;
      expect(request['kind'], 'request');
      expect(request['v'], 1);
      expect(request['method'], 'echo');
      expect(request['params'], {'text': 'hello / world'});
      final id = request['id']! as String;
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': id,
          'ok': true,
          'result': {'reply': 'ok'},
        }),
      );
      expect(await resultFuture, {'reply': 'ok'});

      final typedFuture = endpoint.callTyped<String>(
        'echo',
        decode: (result) => (asJsonObject(result)!['reply']!) as String,
      );
      await _flush();
      final second = transport.sentMaps.last;
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': second['id'],
          'ok': true,
          'result': {'reply': 'typed'},
        }),
      );
      expect(await typedFuture, 'typed');
    });

    test('maps remote error payloads and decode failures', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      final future = endpoint.call('fail');
      await _flush();
      final id = transport.sentMaps.single['id'];
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': id,
          'ok': false,
          'error': {'code': 'teapot', 'message': 'short', 'data': 418},
        }),
      );
      await expectLater(
        future,
        throwsA(
          isA<BridgeRemoteException>()
              .having((e) => e.code, 'code', 'teapot')
              .having((e) => e.data, 'data', 418),
        ),
      );

      final badDecode = endpoint.callTyped<int>(
        'echo',
        decode: (result) => throw const FormatException('bad shape'),
      );
      await _flush();
      final decodeId = transport.sentMaps.last['id'];
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': decodeId,
          'ok': true,
          'result': 'text',
        }),
      );
      await expectLater(
        badDecode,
        throwsA(
          isA<BridgeException>().having((e) => e.code, 'code', 'decode-error'),
        ),
      );
    });

    test('times out and ignores a late response', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      await expectLater(
        endpoint.call('slow', timeout: const Duration(milliseconds: 20)),
        throwsA(isA<BridgeTimeoutException>()),
      );
      final id = transport.sentMaps.single['id'];
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': id,
          'ok': true,
          'result': 'late',
        }),
      );
      expect(endpoint.isReady, isTrue);
      transport.sent.clear();
      final next = endpoint.call('echo');
      await _flush();
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': transport.sentMaps.single['id'],
          'ok': true,
          'result': 'still works',
        }),
      );
      expect(await next, 'still works');
    });

    test('rejects invalid params and transport failures', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      await expectLater(
        endpoint.call('bad', params: Object()),
        throwsA(
          isA<BridgeException>()
              .having((e) => e.code, 'code', 'invalid-params'),
        ),
      );
      transport.failure = StateError('channel closed');
      await expectLater(
        endpoint.call('echo'),
        throwsA(isA<BridgeTransportException>()),
      );
      transport.failure = null;
    });

    test('protocol version mismatch rejects a pending response', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      final future = endpoint.call('echo');
      await _flush();
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 99,
          'id': transport.sentMaps.single['id'],
          'ok': true,
          'result': 'wrong version',
        }),
      );
      await expectLater(future, throwsA(isA<BridgeProtocolException>()));
    });
  });

  group('incoming requests', () {
    test('dispatches handlers, reports errors and unknown methods', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      endpoint.registerMethod('add', (params) {
        final map = asJsonObject(params)!;
        return (map['a']! as int) + (map['b']! as int);
      });
      endpoint.registerTyped<Map<String, Object?>, int>(
        'typed',
        decodeParams: (params) {
          if (params is! Map) throw const FormatException('map expected');
          return Map<String, Object?>.from(params);
        },
        encodeResult: (result) => result,
        handler: (params) => (params['n']! as int) * 2,
      );
      endpoint.registerMethod('explode', (params) {
        throw BridgeException('custom-code', 'custom message', {'detail': 1});
      });
      endpoint.registerMethod('crash', (params) => throw StateError('boom'));

      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r1',
          'method': 'add',
          'params': {'a': 2, 'b': 3},
        }),
      );
      await _flush();
      expect(transport.sentMaps.last, {
        'kind': 'response',
        'v': 1,
        'id': 'r1',
        'ok': true,
        'result': 5,
      });

      for (final entry in {
        'r2': [
          'typed',
          {'n': 4}
        ],
        'r3': ['typed', 'not-a-map'],
        'r4': ['explode', null],
        'r5': ['crash', null],
        'r6': ['missing', null],
        'r7': [
          'typed',
          {'n': 1}
        ],
      }.entries) {
        final method = (entry.value[0]! as String);
        endpoint.handleMessage(
          jsonEncode({
            'kind': 'request',
            'v': 1,
            'id': entry.key,
            'method': method,
            'params': entry.value[1],
          }),
        );
        await _flush();
        final response = transport.sentMaps.last;
        expect(response['id'], entry.key);
        if (entry.key == 'r2') {
          expect(response['ok'], isTrue);
          expect(response['result'], 8);
        } else if (entry.key == 'r3') {
          expect(response['ok'], isFalse);
          expect((response['error']! as Map)['code'], 'invalid-params');
        } else if (entry.key == 'r4') {
          expect((response['error']! as Map)['code'], 'custom-code');
          expect((response['error']! as Map)['data'], {'detail': 1});
        } else if (entry.key == 'r5') {
          expect((response['error']! as Map)['code'], 'handler-error');
          expect((response['error']! as Map)['message'], contains('boom'));
        } else if (entry.key == 'r6') {
          expect((response['error']! as Map)['code'], 'method-not-found');
        }
      }
    });

    test('rejects non-encodable results, wrong versions and bad messages',
        () async {
      final transport = FakeTransport();
      final errors = <Object>[];
      final endpoint = await _readyEndpoint(
        transport,
        onProtocolError: (error, raw) => errors.add(error),
      );
      transport.sent.clear();
      endpoint.registerMethod('badResult', (params) => Object());
      endpoint.registerTyped<int, Object>(
        'badEncoded',
        decodeParams: (params) => params! as int,
        encodeResult: (result) => Object(),
        handler: (params) => params,
      );
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r1',
          'method': 'badResult',
        }),
      );
      await _flush();
      expect(
        (transport.sentMaps.last['error']! as Map)['code'],
        'handler-error',
      );

      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r2',
          'method': 'badEncoded',
          'params': 1,
        }),
      );
      await _flush();
      expect(
        (transport.sentMaps.last['error']! as Map)['code'],
        'handler-error',
      );

      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 9,
          'id': 'r3',
          'method': 'badResult',
        }),
      );
      await _flush();
      expect(
        (transport.sentMaps.last['error']! as Map)['code'],
        'protocol-error',
      );

      endpoint.handleMessage('not json');
      endpoint.handleMessage('[]');
      endpoint.handleMessage(jsonEncode({'kind': 'mystery'}));
      endpoint.handleMessage(
        jsonEncode({'kind': 'request', 'v': 1, 'id': '', 'method': 'x'}),
      );
      await _flush();
      expect(errors.length, 4);
    });
  });

  group('events', () {
    test('delivers events and filters by name', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      final progress = endpoint.onEvent('progress').first;
      final typed = endpoint
          .onEventTyped<Map<String, Object?>>(
            'progress',
            (data) => Map<String, Object?>.from(data! as Map),
          )
          .first;
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'event',
          'v': 1,
          'event': 'progress',
          'data': {'percent': 50},
        }),
      );
      expect(await progress, {'percent': 50});
      expect(await typed, {'percent': 50});
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'event',
          'v': 1,
          'event': 'other',
          'data': null,
        }),
      );
      await _flush();
    });

    test('emits events and validates state/data', () async {
      final transport = FakeTransport();
      final endpoint = BridgeEndpoint(transport: transport);
      await expectLater(
        endpoint.emit('early'),
        throwsA(isA<BridgeNotReadyException>()),
      );
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'hello',
          'runtime': 'test',
          'protocolMin': 1,
          'protocolMax': 1,
        }),
      );
      await endpoint.ready;
      transport.sent.clear();
      await endpoint.emit('progress', {'value': 1});
      expect(transport.sentMaps.single, {
        'kind': 'event',
        'v': 1,
        'event': 'progress',
        'data': {'value': 1},
      });
      await expectLater(
        endpoint.emit('bad', Object()),
        throwsA(
          isA<BridgeException>().having((e) => e.code, 'code', 'invalid-data'),
        ),
      );
    });
  });

  group('dispose', () {
    test('rejects pending calls and ignores later messages', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      final pending = expectLater(
        endpoint.call('echo'),
        throwsA(isA<BridgeDisposedException>()),
      );
      expect(endpoint.isReady, isTrue);
      await endpoint.dispose();
      await pending;
      await expectLater(
        endpoint.call('echo'),
        throwsA(isA<BridgeDisposedException>()),
      );
      final sentBefore = transport.sent.length;
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'event',
          'v': 1,
          'event': 'ignored',
          'data': null,
        }),
      );
      expect(transport.sent.length, sentBefore);
      await endpoint.dispose();
    });

    test('disposing before handshake errors ready', () async {
      final endpoint = BridgeEndpoint(transport: FakeTransport());
      final ready = endpoint.ready;
      final rejected = expectLater(
        ready,
        throwsA(isA<BridgeDisposedException>()),
      );
      await endpoint.dispose();
      await rejected;
    });
  });

  group('cancellation', () {
    test('outgoing cancellation sends cancel and ignores late response',
        () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(
        transport,
        runtimeCapabilities: ['events', kBridgeCancelCapability],
      );
      transport.sent.clear();
      final controller = BridgeAbortController();
      final future = endpoint.call('slow', signal: controller.signal);
      final cancelled = expectLater(
        future,
        throwsA(
          isA<BridgeCancelledException>()
              .having((e) => e.code, 'code', 'cancelled')
              .having((e) => e.message, 'message', contains('navigated away')),
        ),
      );
      await _flush();
      final request = transport.sentMaps.single;
      expect(request['kind'], 'request');

      controller.abort('navigated away');
      await cancelled;
      await _flush();
      expect(transport.sentMaps[1], {
        'kind': 'cancel',
        'v': 1,
        'id': request['id'],
        'reason': 'navigated away',
      });

      // A late response for the cancelled ID is ignored safely.
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': request['id'],
          'ok': true,
          'result': 'late',
        }),
      );
      await _flush();
      expect(endpoint.isReady, isTrue);
      expect(endpoint.protocol, 1);

      transport.sent.clear();
      final next = endpoint.call('echo');
      await _flush();
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': transport.sentMaps.single['id'],
          'ok': true,
          'result': 'after cancel',
        }),
      );
      expect(await next, 'after cancel');
    });

    test('outgoing cancellation stays local for legacy peers', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      final controller = BridgeAbortController();
      final future = endpoint.call('slow', signal: controller.signal);
      final cancelled = expectLater(
        future,
        throwsA(
          isA<BridgeCancelledException>().having(
            (e) => e.code,
            'code',
            'cancelled',
          ),
        ),
      );
      await _flush();
      final request = transport.sentMaps.single;
      expect(request['kind'], 'request');

      controller.abort();
      await cancelled;
      await _flush();
      expect(transport.sentMaps.where((m) => m['kind'] == 'cancel'), isEmpty);

      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': request['id'],
          'ok': true,
          'result': 'late',
        }),
      );
      await _flush();
      transport.sent.clear();
      final next = endpoint.call('echo');
      await _flush();
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'response',
          'v': 1,
          'id': transport.sentMaps.single['id'],
          'ok': true,
          'result': 'after',
        }),
      );
      expect(await next, 'after');
    });

    test('already aborted signal rejects without sending a request', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(
        transport,
        runtimeCapabilities: ['events', kBridgeCancelCapability],
      );
      transport.sent.clear();
      final controller = BridgeAbortController()..abort();
      await expectLater(
        endpoint.call('echo', signal: controller.signal),
        throwsA(
          isA<BridgeCancelledException>().having(
            (e) => e.code,
            'code',
            'cancelled',
          ),
        ),
      );
      await _flush();
      expect(transport.sent, isEmpty);
    });

    test('local timeouts do not send cancel messages', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(
        transport,
        runtimeCapabilities: ['events', kBridgeCancelCapability],
      );
      transport.sent.clear();
      await expectLater(
        endpoint.call('slow', timeout: const Duration(milliseconds: 20)),
        throwsA(isA<BridgeTimeoutException>()),
      );
      await _flush();
      expect(transport.sentMaps.single['kind'], 'request');
      expect(transport.sentMaps.where((m) => m['kind'] == 'cancel'), isEmpty);
    });

    test('incoming cancel aborts handler signal and suppresses response',
        () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      BridgeAbortSignal? signal;
      final handlerResult = Completer<Object?>();
      endpoint.registerCancellableMethod('slow', (params, context) {
        signal = context.signal;
        return handlerResult.future;
      });
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r1',
          'method': 'slow',
          'params': {'label': 'work'},
        }),
      );
      await _flush();
      expect(signal, isNotNull);
      expect(signal!.isAborted, isFalse);

      endpoint.handleMessage(
        jsonEncode({
          'kind': 'cancel',
          'v': 1,
          'id': 'r1',
          'reason': 'caller navigated',
        }),
      );
      await _flush();
      expect(signal!.isAborted, isTrue);
      expect(
        signal!.reason,
        isA<BridgeCancelledException>().having(
          (e) => e.code,
          'code',
          'cancelled',
        ),
      );

      handlerResult.complete('late result');
      await _flush();
      expect(
        transport.sentMaps.where(
          (m) => m['kind'] == 'response' && m['id'] == 'r1',
        ),
        isEmpty,
      );

      endpoint.registerMethod('echo', (params) => params);
      transport.sent.clear();
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r2',
          'method': 'echo',
          'params': {'ok': true},
        }),
      );
      await _flush();
      expect(transport.sentMaps.single, {
        'kind': 'response',
        'v': 1,
        'id': 'r2',
        'ok': true,
        'result': {'ok': true},
      });
    });

    test('typed cancellable handler decodes params and gets signal', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      BridgeAbortSignal? signal;
      endpoint.registerTypedCancellable<int, int>(
        'double',
        decodeParams: (params) => params! as int,
        encodeResult: (result) => result,
        handler: (params, context) {
          signal = context.signal;
          return params * 2;
        },
      );
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r1',
          'method': 'double',
          'params': 21,
        }),
      );
      await _flush();
      expect(signal, isNotNull);
      expect(signal!.isAborted, isFalse);
      expect(transport.sentMaps.single['result'], 42);
    });

    test('cancel diagnostics: late, unknown, malformed and wrong version',
        () async {
      final transport = FakeTransport();
      final errors = <Object>[];
      final endpoint = await _readyEndpoint(
        transport,
        onProtocolError: (error, raw) => errors.add(error),
      );
      transport.sent.clear();
      // Unknown ID: silently ignored.
      endpoint.handleMessage(
        jsonEncode({'kind': 'cancel', 'v': 1, 'id': 'missing'}),
      );
      await _flush();
      expect(errors, isEmpty);
      expect(transport.sent, isEmpty);

      // Malformed ID.
      endpoint.handleMessage(
        jsonEncode({'kind': 'cancel', 'v': 1, 'id': ''}),
      );
      // Wrong protocol version.
      endpoint.handleMessage(
        jsonEncode({'kind': 'cancel', 'v': 99, 'id': 'r1'}),
      );
      await _flush();
      expect(errors.length, 2);
      expect(errors, everyElement(isA<BridgeProtocolException>()));

      // Late cancel after the handler already responded is ignored.
      endpoint.registerMethod('echo', (params) => params);
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r1',
          'method': 'echo',
          'params': 1,
        }),
      );
      await _flush();
      endpoint.handleMessage(
        jsonEncode({'kind': 'cancel', 'v': 1, 'id': 'r1'}),
      );
      await _flush();
      expect(errors.length, 2);
      expect(transport.sentMaps.single['ok'], isTrue);
    });

    test('dispose aborts in-flight incoming handlers', () async {
      final transport = FakeTransport();
      final endpoint = await _readyEndpoint(transport);
      transport.sent.clear();
      BridgeAbortSignal? signal;
      final handlerResult = Completer<Object?>();
      endpoint.registerCancellableMethod('slow', (params, context) {
        signal = context.signal;
        return handlerResult.future;
      });
      endpoint.handleMessage(
        jsonEncode({
          'kind': 'request',
          'v': 1,
          'id': 'r1',
          'method': 'slow',
        }),
      );
      await _flush();
      await endpoint.dispose();
      expect(signal!.isAborted, isTrue);
      expect(signal!.reason, isA<BridgeDisposedException>());
      handlerResult.complete('late');
      await _flush();
      expect(transport.sent, isEmpty);
    });
  });
}
