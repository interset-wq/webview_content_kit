import 'dart:async';

import 'js_encode.dart';

/// Default JavaScript channel name exposed by the host WebView.
const String kDefaultJsChannelName = 'WebViewContentKit';

/// Default global function name installed by `WebViewContentKit.attach()`.
const String kDefaultJsReceiveName = '__webviewContentKitReceive';

/// Transport used by [BridgeEndpoint] to deliver serialized messages to the
/// other side. Incoming messages are passed to [BridgeEndpoint.handleMessage].
abstract interface class BridgeTransport {
  Future<void> send(String message);
}

/// A transport backed by a plain callback. Useful for tests and custom hosts.
class CallbackBridgeTransport implements BridgeTransport {
  CallbackBridgeTransport(this._send);

  final FutureOr<void> Function(String message) _send;

  @override
  Future<void> send(String message) async {
    await _send(message);
  }
}

/// Builds a `runJavaScript` snippet that feeds [message] to the runtime's
/// receive function. The snippet is a no-op while the page has not loaded.
String buildReceiveScript(
  String message, {
  String receiveName = kDefaultJsReceiveName,
}) {
  final target = 'window[${encodeJsLiteral(receiveName)}]';
  return 'if (typeof $target === "function") { $target(${encodeJsLiteral(message)}); }';
}

/// A transport for hosts whose WebView exposes `evaluateJavascript` /
/// `runJavaScript` (for example Flutter's `WebViewController`).
class ScriptBridgeTransport implements BridgeTransport {
  ScriptBridgeTransport({
    required Future<void> Function(String script) evaluate,
    this.receiveName = kDefaultJsReceiveName,
  }) : _evaluate = evaluate;

  final Future<void> Function(String script) _evaluate;
  final String receiveName;

  @override
  Future<void> send(String message) =>
      _evaluate(buildReceiveScript(message, receiveName: receiveName));
}
