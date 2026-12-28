/// Offline, testable web content runtime for embedded WebViews.
///
/// This package currently provides the host-side pure Dart pieces:
///
/// - [BridgeEndpoint] and [BridgeTransport] for the versioned JSON bridge;
/// - [OfflineContentServer] for token-guarded loopback content serving;
/// - [ContentMount] and [ContentPolicy] for mounted content sources;
/// - [OfflineResponse] for raw/binary/streaming route handlers;
/// - [ConfigScript] and [ContentSecurityPolicy] for CSP-friendly startup data;
/// - [DirectoryContentSource] and [MemoryContentSource] for static assets.
///
/// The matching browser/Node runtime lives in `runtime/webview-content-kit.js`
/// (also exposed as [webViewContentKitRuntime]) and implements the same
/// protocol.
library;

export 'src/bridge.dart';
export 'src/config_script.dart';
export 'src/content_policy.dart';
export 'src/content_source.dart';
export 'src/csp.dart';
export 'src/js_encode.dart' show asJsonObject, asStringList, encodeJsLiteral;
export 'src/offline_response.dart';
export 'src/offline_server.dart';
export 'src/offline_types.dart';
export 'src/path_utils.dart' show isValidPathSegment, splitContentPath;
export 'src/protocol.dart';
export 'src/runtime_script.dart' show webViewContentKitRuntime;
export 'src/transport.dart';
