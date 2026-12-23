/// Protocol version implemented by this package.
const int kBridgeProtocolVersion = 1;

/// Lowest protocol version accepted by this package.
const int kMinBridgeProtocolVersion = 1;

/// Highest protocol version accepted by this package.
const int kMaxBridgeProtocolVersion = 1;

/// Package version reported during the handshake.
const String kWebViewContentKitVersion = '0.1.0';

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

/// The endpoint has been disposed.
class BridgeDisposedException extends BridgeException {
  BridgeDisposedException() : super('disposed', 'Bridge endpoint is disposed');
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
