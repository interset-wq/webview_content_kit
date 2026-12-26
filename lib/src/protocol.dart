/// Protocol version implemented by this package.
const int kBridgeProtocolVersion = 1;

/// Lowest protocol version accepted by this package.
const int kMinBridgeProtocolVersion = 1;

/// Highest protocol version accepted by this package.
const int kMaxBridgeProtocolVersion = 1;

/// Package version reported during the handshake.
const String kWebViewContentKitVersion = '0.1.0';

/// Capability advertised during the handshake when an endpoint supports
/// cancelling in-flight requests with a `cancel` message.
const String kBridgeCancelCapability = 'cancel';

/// Default timeout for bridge requests.
const Duration kDefaultBridgeTimeout = Duration(seconds: 10);

/// Error payload shared by both sides of the bridge.
class BridgeException implements Exception {
  BridgeException(this.code, this.message, [this.data]);

  /// Stable machine-readable error code.
  final String code;

  /// Human-readable error description.
  final String message;

  /// Optional structured error details. Must be JSON-encodable when sent.
  final Object? data;

  Map<String, Object?> toJson() => {
        'code': code,
        'message': message,
        if (data != null) 'data': data,
      };

  factory BridgeException.fromJson(Map<String, Object?> json) {
    final code = json['code'];
    final message = json['message'];
    return BridgeException(
      code is String && code.isNotEmpty ? code : 'remote-error',
      message is String && message.isNotEmpty ? message : 'Remote error',
      json['data'],
    );
  }

  @override
  String toString() => 'BridgeException($code): $message';
}

/// An error returned by the remote endpoint.
class BridgeRemoteException extends BridgeException {
  BridgeRemoteException(super.code, super.message, [super.data]);

  @override
  String toString() => 'BridgeRemoteException($code): $message';
}

/// A request did not receive a response before its timeout elapsed.
class BridgeTimeoutException extends BridgeException {
  BridgeTimeoutException(this.method, this.timeout)
      : super(
          'timeout',
          'Request "$method" timed out after ${timeout.inMilliseconds} ms',
        );

  final String method;
  final Duration timeout;

  @override
  String toString() => 'BridgeTimeoutException: $message';
}

/// A request was cancelled locally or by the remote endpoint.
class BridgeCancelledException extends BridgeException {
  BridgeCancelledException([String message = 'Request was cancelled'])
      : super('cancelled', message);
}

/// The endpoint has been disposed.
class BridgeDisposedException extends BridgeException {
  BridgeDisposedException() : super('disposed', 'Bridge endpoint is disposed');
}

/// A cancellation signal passed to outgoing calls and incoming handlers.
///
/// Check [isAborted] before starting work and register with [onAbort] to stop
/// async work when the request is cancelled. [reason] contains the optional
/// cancellation reason supplied by the aborting side.
class BridgeAbortSignal {
  BridgeAbortSignal._();

  bool _aborted = false;
  Object? _reason;
  final Set<void Function()> _listeners = <void Function()>{};

  /// Whether cancellation has been requested.
  bool get isAborted => _aborted;

  /// Optional reason supplied to [BridgeAbortController.abort].
  Object? get reason => _reason;

  /// Registers [listener] to run when the signal is aborted.
  ///
  /// If the signal is already aborted, [listener] runs immediately. Returns a
  /// callback that removes the listener.
  void Function() onAbort(void Function() listener) {
    if (_aborted) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () {
      _listeners.remove(listener);
    };
  }

  void _abort(Object? reason) {
    if (_aborted) return;
    _aborted = true;
    _reason = reason;
    final listeners = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } on Object {
        // Cancellation listeners must never break the endpoint.
      }
    }
  }
}

/// Creates a [BridgeAbortSignal] that can be passed to outgoing calls.
class BridgeAbortController {
  final BridgeAbortSignal _signal = BridgeAbortSignal._();

  /// The signal to observe or pass to [BridgeEndpoint.call].
  BridgeAbortSignal get signal => _signal;

  /// Whether [abort] has already been called.
  bool get isAborted => _signal.isAborted;

  /// Requests cancellation. Later calls are ignored.
  void abort([Object? reason]) {
    _signal._abort(
      reason ?? BridgeCancelledException('Request was aborted'),
    );
  }
}

/// Context passed to handlers registered with
/// [BridgeEndpoint.registerCancellableMethod].
class BridgeRequestContext {
  const BridgeRequestContext({
    required this.id,
    required this.method,
    required this.signal,
  });

  /// Request ID from the remote caller.
  final String id;

  /// Requested method name.
  final String method;

  /// Aborts when the remote caller sends a `cancel` message or the endpoint
  /// is disposed.
  final BridgeAbortSignal signal;
}

/// A request or event was attempted before the handshake completed.
class BridgeNotReadyException extends BridgeException {
  BridgeNotReadyException()
      : super('not-ready', 'Bridge handshake has not completed yet');
}

/// The transport failed while sending a message.
class BridgeTransportException extends BridgeException {
  BridgeTransportException(Object cause)
      : super('transport-error', 'Failed to send bridge message: $cause');
}

/// A malformed or unexpected message was received.
class BridgeProtocolException extends BridgeException {
  BridgeProtocolException(String message) : super('protocol-error', message);
}

/// The remote endpoint rejected the handshake, usually because no compatible
/// protocol version exists.
class BridgeRejectedException extends BridgeException {
  BridgeRejectedException(super.code, super.message, [super.data]);
}

/// A request or event received from or sent to the other endpoint.
class BridgeEvent {
  const BridgeEvent(this.event, this.data);

  final String event;
  final Object? data;
}

/// Negotiated session metadata returned by [BridgeEndpoint.ready].
class BridgeSession {
  const BridgeSession({
    required this.protocol,
    required this.runtime,
    required this.host,
    required this.runtimeCapabilities,
  });

  final int protocol;
  final String runtime;
  final String host;
  final List<String> runtimeCapabilities;
}
