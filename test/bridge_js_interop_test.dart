import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

class _ProcessTransport implements BridgeTransport {
  _ProcessTransport(this._sink);

  final IOSink _sink;

  @override
  Future<void> send(String message) async {
    _sink.writeln(message);
    await _sink.flush();
  }
}

String? _missingNode() {
  try {
    final result = Process.runSync('node', ['--version']);
    if (result.exitCode != 0) {
      return 'node exited with ${result.exitCode}';
    }
    return null;
  } on Object catch (error) {
    return 'node is not available: $error';
  }
}

void main() {
  final skipReason = _missingNode();

  test(
    'Dart host and Node runtime interoperate over the v1 protocol',
    skip: skipReason,
    () async {
      final process = await Process.start(
        'node',
        ['runtime/test/interop_runner.mjs'],
        workingDirectory: Directory.current.path,
      );
      addTearDown(() async {
        try {
          await process.stdin.close();
        } on Object {
          // Already closed.
        }
        try {
          await process.exitCode.timeout(const Duration(seconds: 2));
        } on Object {
          process.kill();
        }
      });

      final protocolErrors = <Object>[];
      final stderrLines = <String>[];
      final transport = _ProcessTransport(process.stdin);
      final bridge = BridgeEndpoint(
        transport: transport,
        capabilities: ['host-capability'],
        onProtocolError: (error, raw) => protocolErrors.add(error),
      );
      final eventWaiters = <String, List<Completer<Object?>>>{};
      final events = <BridgeEvent>[];
      final eventSubscription = bridge.events.listen((event) {
        events.add(event);
        final waiters = eventWaiters[event.event];
        if (waiters != null && waiters.isNotEmpty) {
          waiters.removeAt(0).complete(event.data);
        }
      });
      addTearDown(eventSubscription.cancel);

      Future<Object?> waitForEvent(String name) {
        final waiters = eventWaiters.putIfAbsent(name, () => []);
        final completer = Completer<Object?>();
        waiters.add(completer);
        return completer.future.timeout(const Duration(seconds: 4));
      }

      final greetedFuture = waitForEvent('greeted');
      final hostCancelDoneFuture = waitForEvent('hostCancelDone');
      final hostHandlerAborted = Completer<Object?>();
      bridge.registerMethod('host.greet', (params) {
        final map = asJsonObject(params)!;
        return {'hello': map['name'], 'from': 'dart'};
      });
      bridge.registerCancellableMethod('host.slowAbortable', (params, context) {
        final result = Completer<Object?>();
        context.signal.onAbort(() {
          if (!hostHandlerAborted.isCompleted) {
            hostHandlerAborted.complete(context.signal.reason);
          }
          if (!result.isCompleted) result.complete('late-dart-result');
        });
        return result.future;
      });

      final stderrSubscription = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(stderrLines.add);
      addTearDown(stderrSubscription.cancel);
      final stdoutSubscription = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(bridge.handleMessage);
      addTearDown(stdoutSubscription.cancel);

      final session = await bridge.ready.timeout(const Duration(seconds: 4));
      expect(session.protocol, 1);
      expect(session.runtime, 'interop-js/0.1.0');
      expect(
        session.runtimeCapabilities,
        containsAll(['events', 'interop', kBridgeCancelCapability]),
      );
      expect(session.host, startsWith('webview-content-kit-dart/'));
      expect(bridge.capabilities, contains(kBridgeCancelCapability));
      expect(bridge.protocol, 1);

      final greeted = asJsonObject(await greetedFuture)!;
      expect(greeted['protocol'], 1);
      expect(greeted['host'], session.host);
      expect(
        greeted['capabilities'],
        containsAll([kBridgeCancelCapability]),
      );
      expect(asJsonObject(greeted['greeting']), {
        'hello': 'webview',
        'from': 'dart',
      });

      final hostCancelOutcome = asJsonObject(
        await hostCancelDoneFuture.timeout(const Duration(seconds: 4)),
      )!;
      expect(hostCancelOutcome['ok'], isFalse);
      expect(hostCancelOutcome['code'], 'cancelled');
      final hostAbortReason = await hostHandlerAborted.future.timeout(
        const Duration(seconds: 4),
      );
      expect(
        hostAbortReason,
        isA<BridgeCancelledException>().having(
          (e) => e.code,
          'code',
          'cancelled',
        ),
      );

      // Dart-initiated cancellation reaches the Node handler aborts signal.
      final handlerStarted = waitForEvent('handlerStarted');
      final handlerAborted = waitForEvent('handlerAborted');
      final controller = BridgeAbortController();
      final slowCall = bridge.call(
        'slowAbortable',
        params: {'label': 'from-dart', 'ms': 5000},
        signal: controller.signal,
      );
      await handlerStarted.timeout(const Duration(seconds: 4));
      controller.abort('dart navigated');
      await expectLater(
        slowCall,
        throwsA(
          isA<BridgeCancelledException>()
              .having((e) => e.code, 'code', 'cancelled')
              .having((e) => e.message, 'message', contains('dart navigated')),
        ),
      );
      expect(
        asJsonObject(await handlerAborted.timeout(const Duration(seconds: 4))),
        {'label': 'from-dart', 'aborted': true, 'code': 'cancelled'},
      );
      expect(
        await bridge.call('echo', params: {'after': 'cancel'}),
        {'after': 'cancel'},
      );

      final echo = asJsonObject(
        await bridge.call('echo', params: {'text': '你好 / task'}),
      );
      expect(echo, {'text': '你好 / task'});

      expect(await bridge.call('add', params: {'a': 2, 'b': 3}), 5);

      final typed = await bridge.callTyped<int>(
        'add',
        params: {'a': 4, 'b': 6},
        decode: (result) => result! as int,
      );
      expect(typed, 10);

      await expectLater(
        bridge.call('fail'),
        throwsA(
          isA<BridgeRemoteException>()
              .having((e) => e.code, 'code', 'teapot')
              .having((e) => e.message, 'message', 'short and stout')
              .having((e) => e.data, 'data', {'status': 418}),
        ),
      );

      await expectLater(
        bridge.call('missing'),
        throwsA(
          isA<BridgeRemoteException>().having(
            (e) => e.code,
            'code',
            'method-not-found',
          ),
        ),
      );

      await expectLater(
        bridge.call(
          'slow',
          params: {'ms': 250},
          timeout: const Duration(milliseconds: 40),
        ),
        throwsA(isA<BridgeTimeoutException>()),
      );
      // Let the late response arrive; it must be ignored without breaking the
      // session.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        await bridge.call('echo', params: {'after': 'timeout'}),
        {'after': 'timeout'},
      );

      final progressFuture = waitForEvent('progress');
      expect(
        await bridge.call('triggerEvent', params: {'label': 'checklist'}),
        isTrue,
      );
      expect(await progressFuture, {'value': 1, 'label': 'checklist'});

      final pongFuture = waitForEvent('pong');
      await bridge.emit('ping', {'n': 7});
      expect(await pongFuture, {'n': 7});
      expect(await bridge.call('getPing'), {'n': 7});

      expect(events.map((event) => event.event), [
        'greeted',
        'hostCancelDone',
        'handlerStarted',
        'handlerAborted',
        'progress',
        'pong',
      ]);
      expect(protocolErrors, isEmpty);

      await bridge.dispose();
      await process.stdin.close();
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 4),
      );
      expect(exitCode, 0);
      expect(stderrLines, isEmpty);
    },
  );
}
