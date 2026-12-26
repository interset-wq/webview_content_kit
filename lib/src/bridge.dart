import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'js_encode.dart';
import 'protocol.dart';
import 'transport.dart';

/// Handles one incoming request. Throw a [BridgeException] to control the
/// error code returned to the caller.
typedef BridgeHandler = FutureOr<Object?> Function(Object? params);

/// Handles one incoming request and receives an abort signal in [context].
typedef BridgeCancellableHandler = FutureOr<Object?> Function(
  Object? params,
  BridgeRequestContext context,
);

class _PendingCall {
  _PendingCall(this.method, this.completer, this.timer);

  final String method;
  final Completer<Object?> completer;
  final Timer timer;
  void Function()? removeAbortListener;

  void cleanup() {
    timer.cancel();
    final remove = removeAbortListener;
    removeAbortListener = null;
    remove?.call();
  }
}

class _IncomingRequest {
  _IncomingRequest(this.method);

  final String method;
  final BridgeAbortController controller = BridgeAbortController();
}

/// Host-side endpoint of the versioned JSON bridge.
///
/// The remote JavaScript runtime starts the handshake by sending `hello`; the
/// endpoint answers with `welcome` and completes [ready]. Both sides can then
/// send requests, responses and events.
class BridgeEndpoint {
  BridgeEndpoint({
    required BridgeTransport transport,
    this.hostName = 'webview-content-kit-dart/$kWebViewContentKitVersion',
    Iterable<String> capabilities = const [],
    this.protocolMin = kMinBridgeProtocolVersion,
    this.protocolMax = kMaxBridgeProtocolVersion,
    this.defaultTimeout = kDefaultBridgeTimeout,
    this.onProtocolError,
  })  : _transport = transport,
        capabilities = List.unmodifiable([
          ...capabilities,
          if (!capabilities.contains(kBridgeCancelCapability))
            kBridgeCancelCapability,
        ]) {
    // Avoid unhandled-error noise when callers only listen later or not at
    // all; awaiting `ready` still receives the error.
    unawaited(_ready.future.then<void>((_) {}, onError: (Object _) {}));
  }

  final BridgeTransport _transport;
  final String hostName;
  final List<String> capabilities;
  final int protocolMin;
  final int protocolMax;
  final Duration defaultTimeout;

  /// Called for malformed messages or handler failures that cannot be sent
  /// back to the peer. Useful for host diagnostics.
  final void Function(Object error, Object? raw)? onProtocolError;

  final Map<String, BridgeCancellableHandler> _methods = {};
  final Map<String, _PendingCall> _pending = {};
  final Map<String, _IncomingRequest> _incoming = {};
  List<String> _runtimeCapabilities = const [];
  final StreamController<BridgeEvent> _events =
      StreamController<BridgeEvent>.broadcast();
  final Completer<BridgeSession> _ready = Completer<BridgeSession>();

  int _requestCounter = 0;
  int? _protocol;
  bool _helloHandled = false;
  bool _disposed = false;

  /// Completes once the runtime hello has been accepted and welcomed.
  Future<BridgeSession> get ready => _ready.future;

  /// Negotiated protocol version, or `null` before the handshake completes.
  int? get protocol => _protocol;

  bool get isReady => _protocol != null;

  /// Broadcast stream of events emitted by the remote runtime.
  Stream<BridgeEvent> get events => _events.stream;

  /// Registers [handler] under [method]. Returns an unregister callback.
  void Function() registerMethod(String method, BridgeHandler handler) {
    return registerCancellableMethod(
      method,
      (params, context) => handler(params),
    );
  }

  /// Registers a handler that receives a [BridgeRequestContext] containing an
  /// abort signal for remote cancellations and disposal.
  void Function() registerCancellableMethod(
    String method,
    BridgeCancellableHandler handler,
  ) {
    if (method.isEmpty) {
      throw ArgumentError.value(method, 'method', 'Must not be empty');
    }
    _methods[method] = handler;
    return () {
      if (identical(_methods[method], handler)) _methods.remove(method);
    };
  }

  /// Registers a handler with explicit parameter decoding and result encoding.
  void Function() registerTyped<P, R>(
    String method, {
    required P Function(Object? params) decodeParams,
    required Object? Function(R result) encodeResult,
    required FutureOr<R> Function(P params) handler,
  }) {
    return registerCancellableMethod(method, (rawParams, context) async {
      final P params;
      try {
        params = decodeParams(rawParams);
      } on Object catch (error) {
        throw BridgeException(
          'invalid-params',
          'Invalid params for "$method": $error',
        );
      }
      final result = await handler(params);
      return encodeResult(result);
    });
  }

  /// Registers a typed handler that also receives a cancellable context.
  void Function() registerTypedCancellable<P, R>(
    String method, {
    required P Function(Object? params) decodeParams,
    required Object? Function(R result) encodeResult,
    required FutureOr<R> Function(P params, BridgeRequestContext context)
        handler,
  }) {
    return registerCancellableMethod(method, (rawParams, context) async {
      final P params;
      try {
        params = decodeParams(rawParams);
      } on Object catch (error) {
        throw BridgeException(
          'invalid-params',
          'Invalid params for "$method": $error',
        );
      }
      final result = await handler(params, context);
      return encodeResult(result);
    });
  }

  /// Sends a request to [method] and resolves with its decoded JSON result.
  ///
  /// When [signal] is aborted before a response arrives, the call fails with
  /// [BridgeCancelledException] and, if the remote endpoint advertised the
  /// `cancel` capability, a `cancel` message is sent for [id]. Late responses
  /// are ignored. Local timeouts remain local and do not cancel the handler.
  Future<Object?> call(
    String method, {
    Object? params,
    Duration? timeout,
    BridgeAbortSignal? signal,
  }) {
    if (_disposed) return Future<Object?>.error(BridgeDisposedException());
    final protocol = _protocol;
    if (protocol == null) {
      return Future<Object?>.error(BridgeNotReadyException());
    }
    if (method.isEmpty) {
      return Future<Object?>.error(
        BridgeProtocolException('Method name must not be empty'),
      );
    }
    final effectiveTimeout = timeout ?? defaultTimeout;
    if (effectiveTimeout <= Duration.zero) {
      return Future<Object?>.error(
        ArgumentError.value(timeout, 'timeout', 'Must be positive'),
      );
    }
    if (signal?.isAborted ?? false) {
      return Future<Object?>.error(
        _cancelledException(method, signal!.reason),
      );
    }
    final id = 'h-${++_requestCounter}';
    final String payload;
    try {
      payload = jsonEncode({
        'kind': 'request',
        'v': protocol,
        'id': id,
        'method': method,
        'params': params,
      });
    } on Object catch (error) {
      return Future<Object?>.error(
        BridgeException(
          'invalid-params',
          'Request "$method" is not JSON-encodable: $error',
        ),
      );
    }
    final completer = Completer<Object?>();
    late final _PendingCall pending;
    final timer = Timer(effectiveTimeout, () {
      if (!identical(_pending[id], pending)) return;
      _pending.remove(id);
      pending.cleanup();
      if (!completer.isCompleted) {
        completer.completeError(
          BridgeTimeoutException(method, effectiveTimeout),
        );
      }
    });
    pending = _PendingCall(method, completer, timer);
    _pending[id] = pending;
    if (signal != null) {
      pending.removeAbortListener = signal.onAbort(() {
        if (!identical(_pending[id], pending)) return;
        _pending.remove(id);
        pending.cleanup();
        if (!completer.isCompleted) {
          completer.completeError(_cancelledException(method, signal.reason));
        }
        _sendCancel(id, signal.reason);
      });
    }
    unawaited(_sendRequest(payload, id, method));
    return completer.future;
  }

  /// Sends a request and decodes its result with [decode].
  Future<R> callTyped<R>(
    String method, {
    Object? params,
    required R Function(Object? result) decode,
    Duration? timeout,
    BridgeAbortSignal? signal,
  }) async {
    final result = await call(
      method,
      params: params,
      timeout: timeout,
      signal: signal,
    );
    try {
      return decode(result);
    } on Object catch (error) {
      throw BridgeException(
        'decode-error',
        'Failed to decode response for "$method": $error',
      );
    }
  }

  BridgeCancelledException _cancelledException(String method, Object? reason) {
    if (reason is String && reason.isNotEmpty) {
      return BridgeCancelledException(
        'Request "$method" was cancelled: $reason',
      );
    }
    return BridgeCancelledException('Request "$method" was cancelled');
  }

  void _sendCancel(String id, Object? reason) {
    final protocol = _protocol;
    if (protocol == null) return;
    if (!_runtimeCapabilities.contains(kBridgeCancelCapability)) return;
    final payload = jsonEncode({
      'kind': 'cancel',
      'v': protocol,
      'id': id,
      if (reason is String && reason.isNotEmpty) 'reason': reason,
    });
    unawaited(_sendCancelMessage(payload));
  }

  Future<void> _sendCancelMessage(String payload) async {
    try {
      await _transport.send(payload);
    } on Object catch (error) {
      _report(BridgeTransportException(error), null);
    }
  }

  Future<void> _sendRequest(String payload, String id, String method) async {
    try {
      await _transport.send(payload);
    } on Object catch (error) {
      final pending = _pending.remove(id);
      if (pending == null) return;
      pending.cleanup();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(BridgeTransportException(error));
      }
      _report(BridgeTransportException(error), null);
      return;
    }
  }

  /// Emits an event to the remote runtime.
  Future<void> emit(String event, [Object? data]) async {
    if (_disposed) throw BridgeDisposedException();
    final protocol = _protocol;
    if (protocol == null) throw BridgeNotReadyException();
    if (event.isEmpty) {
      throw BridgeProtocolException('Event name must not be empty');
    }
    final String payload;
    try {
      payload = jsonEncode({
        'kind': 'event',
        'v': protocol,
        'event': event,
        'data': data,
      });
    } on Object catch (error) {
      throw BridgeException(
        'invalid-data',
        'Event "$event" is not JSON-encodable: $error',
      );
    }
    try {
      await _transport.send(payload);
    } on Object catch (error) {
      final exception = BridgeTransportException(error);
      _report(exception, null);
      throw exception;
    }
  }

  /// Filters [events] to a single event name.
  Stream<Object?> onEvent(String event) =>
      _events.stream.where((item) => item.event == event).map((e) => e.data);

  /// Filters [events] and decodes each payload with [decode].
  Stream<T> onEventTyped<T>(
    String event,
    T Function(Object? data) decode,
  ) =>
      onEvent(event).map(decode);

  /// Feeds a raw JSON string (or already decoded map) from the remote side.
  void handleMessage(Object? raw) {
    if (_disposed) return;
    final Object? decoded;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } on Object catch (error) {
        _report(BridgeProtocolException('Invalid JSON: $error'), raw);
        return;
      }
    } else {
      decoded = raw;
    }
    final map = asJsonObject(decoded);
    if (map == null) {
      _report(
        BridgeProtocolException('Message must be a JSON object'),
        raw,
      );
      return;
    }
    final kind = map['kind'];
    switch (kind) {
      case 'hello':
        unawaited(_handleHello(map));
      case 'reject':
        _handleReject(map);
      case 'request':
        unawaited(_handleRequest(map));
      case 'response':
        _handleResponse(map);
      case 'cancel':
        _handleCancel(map);
      case 'event':
        _handleEvent(map);
      default:
        _report(
          BridgeProtocolException('Unknown message kind: $kind'),
          map,
        );
    }
  }

  Future<void> _handleHello(Map<String, Object?> map) async {
    if (_disposed) return;
    if (_helloHandled) {
      _report(BridgeProtocolException('Duplicate hello message'), map);
      return;
    }
    _helloHandled = true;
    final runtime = map['runtime'];
    final runtimeMin = map['protocolMin'];
    final runtimeMax = map['protocolMax'];
    if (runtime is! String ||
        runtime.isEmpty ||
        runtimeMin is! int ||
        runtimeMax is! int ||
        runtimeMin < 1 ||
        runtimeMin > runtimeMax) {
      const message = 'Invalid hello handshake';
      await _sendReject('invalid-handshake', message);
      _completeReadyError(
        BridgeRejectedException('invalid-handshake', message),
      );
      return;
    }
    final low = math.max(protocolMin, runtimeMin);
    final high = math.min(protocolMax, runtimeMax);
    if (low > high) {
      final message = 'No compatible protocol version '
          '(host $protocolMin-$protocolMax, runtime $runtimeMin-$runtimeMax)';
      await _sendReject('unsupported-protocol', message);
      _completeReadyError(
        BridgeRejectedException('unsupported-protocol', message, {
          'hostMin': protocolMin,
          'hostMax': protocolMax,
          'runtimeMin': runtimeMin,
          'runtimeMax': runtimeMax,
        }),
      );
      return;
    }
    final negotiated = high;
    _runtimeCapabilities = asStringList(map['capabilities']);
    _protocol = negotiated;
    try {
      await _transport.send(
        jsonEncode({
          'kind': 'welcome',
          'v': negotiated,
          'protocol': negotiated,
          'host': hostName,
          'capabilities': capabilities,
        }),
      );
    } on Object catch (error) {
      _protocol = null;
      final exception = BridgeTransportException(error);
      _report(exception, map);
      _completeReadyError(exception);
      return;
    }
    if (_disposed) return;
    _completeReady(
      BridgeSession(
        protocol: negotiated,
        runtime: runtime,
        host: hostName,
        runtimeCapabilities: asStringList(map['capabilities']),
      ),
    );
  }

  void _handleReject(Map<String, Object?> map) {
    final reason = map['reason'];
    final message = map['message'];
    final exception = BridgeRejectedException(
      reason is String && reason.isNotEmpty ? reason : 'rejected',
      message is String && message.isNotEmpty
          ? message
          : 'Handshake rejected by remote endpoint',
      map,
    );
    _protocol = null;
    _completeReadyError(exception);
    _report(exception, map);
  }

  Future<void> _handleRequest(Map<String, Object?> map) async {
    if (_disposed) return;
    final id = map['id'];
    final method = map['method'];
    if (id is! String || id.isEmpty || method is! String || method.isEmpty) {
      _report(
        BridgeProtocolException('Malformed request message'),
        map,
      );
      return;
    }
    if (map['v'] != _protocol) {
      await _respondError(
        id,
        'protocol-error',
        'Protocol version mismatch: expected $_protocol, got ${map['v']}',
      );
      return;
    }
    final handler = _methods[method];
    if (handler == null) {
      await _respondError(
        id,
        'method-not-found',
        'Unknown method: $method',
      );
      return;
    }
    final active = _IncomingRequest(method);
    _incoming[id] = active;
    final context = BridgeRequestContext(
      id: id,
      method: method,
      signal: active.controller.signal,
    );
    Object? result;
    try {
      result = await handler(map['params'], context);
    } on BridgeException catch (error) {
      if (!identical(_incoming[id], active)) return;
      _incoming.remove(id);
      if (active.controller.isAborted) return;
      await _respondError(id, error.code, error.message, error.data);
      return;
    } on Object catch (error) {
      if (!identical(_incoming[id], active)) return;
      _incoming.remove(id);
      if (active.controller.isAborted) return;
      await _respondError(id, 'handler-error', error.toString());
      return;
    }
    if (!identical(_incoming[id], active)) return;
    _incoming.remove(id);
    if (active.controller.isAborted || _disposed) return;
    final String payload;
    try {
      payload = jsonEncode({
        'kind': 'response',
        'v': _protocol,
        'id': id,
        'ok': true,
        'result': result,
      });
    } on Object catch (error) {
      await _respondError(
        id,
        'handler-error',
        'Handler result for "$method" is not JSON-encodable: $error',
      );
      return;
    }
    try {
      await _transport.send(payload);
    } on Object catch (error) {
      _report(BridgeTransportException(error), map);
    }
  }

  Future<void> _respondError(
    String id,
    String code,
    String message, [
    Object? data,
  ]) async {
    if (_disposed) return;
    var error = <String, Object?>{'code': code, 'message': message};
    if (data != null) {
      try {
        jsonEncode(data);
        error['data'] = data;
      } on Object {
        error = {
          'code': code,
          'message': message,
          'data': 'Error details were not JSON-encodable',
        };
      }
    }
    final String payload;
    try {
      payload = jsonEncode({
        'kind': 'response',
        'v': _protocol,
        'id': id,
        'ok': false,
        'error': error,
      });
    } on Object catch (error) {
      _report(
        BridgeProtocolException('Failed to encode error response: $error'),
        null,
      );
      return;
    }
    try {
      await _transport.send(payload);
    } on Object catch (error) {
      _report(BridgeTransportException(error), null);
    }
  }

  void _handleCancel(Map<String, Object?> map) {
    if (map['v'] != _protocol) {
      _report(
        BridgeProtocolException(
          'Protocol version mismatch: expected $_protocol, got ${map['v']}',
        ),
        map,
      );
      return;
    }
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      _report(BridgeProtocolException('Malformed cancel message'), map);
      return;
    }
    final active = _incoming.remove(id);
    if (active == null) return; // Late cancel after completion or unknown id.
    final reason = map['reason'];
    final message = reason is String && reason.isNotEmpty
        ? 'Request "${active.method}" was cancelled: $reason'
        : 'Request "${active.method}" was cancelled';
    active.controller.abort(BridgeCancelledException(message));
  }

  void _handleResponse(Map<String, Object?> map) {
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      _report(BridgeProtocolException('Malformed response message'), map);
      return;
    }
    final pending = _pending.remove(id);
    if (pending == null) return; // Late response after timeout/cancel/dispose.
    pending.cleanup();
    if (_disposed) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(BridgeDisposedException());
      }
      return;
    }
    if (map['v'] != _protocol) {
      pending.completer.completeError(
        BridgeProtocolException(
          'Protocol version mismatch: expected $_protocol, got ${map['v']}',
        ),
      );
      return;
    }
    final ok = map['ok'];
    if (ok is! bool) {
      pending.completer.completeError(
        BridgeProtocolException('Response is missing boolean "ok"'),
      );
      return;
    }
    if (ok) {
      pending.completer.complete(map['result']);
      return;
    }
    final error = asJsonObject(map['error']);
    if (error == null) {
      pending.completer.completeError(
        BridgeProtocolException('Error response is missing "error" object'),
      );
      return;
    }
    final parsed = BridgeException.fromJson(error);
    pending.completer.completeError(
      BridgeRemoteException(parsed.code, parsed.message, parsed.data),
    );
  }

  void _handleEvent(Map<String, Object?> map) {
    if (map['v'] != _protocol) {
      _report(
        BridgeProtocolException(
          'Protocol version mismatch: expected $_protocol, got ${map['v']}',
        ),
        map,
      );
      return;
    }
    final event = map['event'];
    if (event is! String || event.isEmpty) {
      _report(BridgeProtocolException('Malformed event message'), map);
      return;
    }
    if (!_events.isClosed) {
      _events.add(BridgeEvent(event, map['data']));
    }
  }

  Future<void> _sendReject(String reason, String message) async {
    try {
      await _transport.send(
        jsonEncode({
          'kind': 'reject',
          'v': kBridgeProtocolVersion,
          'reason': reason,
          'message': message,
          'hostMin': protocolMin,
          'hostMax': protocolMax,
        }),
      );
    } on Object catch (error) {
      _report(BridgeTransportException(error), null);
    }
  }

  void _completeReady(BridgeSession session) {
    if (!_ready.isCompleted) _ready.complete(session);
  }

  void _completeReadyError(Object error) {
    if (!_ready.isCompleted) _ready.completeError(error);
  }

  void _report(Object error, Object? raw) {
    final callback = onProtocolError;
    if (callback == null) return;
    try {
      callback(error, raw);
    } on Object {
      // Diagnostic callbacks must never break the bridge.
    }
  }

  /// Rejects pending requests and stops accepting new messages.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _protocol = null;
    if (!_ready.isCompleted) {
      _completeReadyError(BridgeDisposedException());
    }
    final pending = _pending.values.toList(growable: false);
    _pending.clear();
    for (final call in pending) {
      call.cleanup();
      if (!call.completer.isCompleted) {
        call.completer.completeError(BridgeDisposedException());
      }
    }
    final incoming = _incoming.values.toList(growable: false);
    _incoming.clear();
    for (final request in incoming) {
      request.controller.abort(BridgeDisposedException());
    }
    if (!_events.isClosed) await _events.close();
  }
}
