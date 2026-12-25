# Changelog

## Unreleased

### Added

- `OfflineContentServer` asset responses now advertise `Accept-Ranges: bytes`
  and support single-range `Range` requests (`206 Partial Content`, `416` on
  unsatisfiable ranges, range-aware `HEAD`).
- Static assets emit `ETag` (explicit `ContentAsset.etag` or a deterministic
  content-derived tag) and optional `Last-Modified`, honoring `If-None-Match`
  and `If-Modified-Since` with `304 Not Modified`.
- `ContentAsset` accepts optional `etag` and `lastModified`, and
  `DirectoryContentSource` derives both validators from file metadata.
- Added the optional `StreamingContentSource` interface with `stat()` and
  range-aware `openRead()` (`ContentFileInfo`), and made
  `DirectoryContentSource` implement it so large media is streamed lazily
  instead of loaded whole into memory. `HEAD` and `304` never open the body.

## 0.1.0 (2026-12-23)

Initial experimental release.

### Added

- Pure Dart `BridgeEndpoint` with versioned handshake, capability negotiation,
  bidirectional request/response, typed registration/calls, local timeouts,
  events, structured errors, protocol diagnostics and disposal.
- `BridgeTransport`, `CallbackBridgeTransport` and `ScriptBridgeTransport`
  (`runJavaScript`/`evaluateJavascript` compatible) with injection-safe JS
  embedding.
- Dependency-free browser/Node runtime `runtime/webview-content-kit.js` with
  matching protocol behavior, `attach()` helper for Flutter JavaScript channels
  and WKWebView message handlers.
- Token-guarded `OfflineContentServer` serving static assets, same-origin
  config scripts and JSON routes over IPv4 loopback with path/symlink
  protection, `nosniff`, `Cache-Control` and CSP headers.
- `MemoryContentSource`, `DirectoryContentSource`, `ConfigScript` and
  `ContentSecurityPolicy` helpers.
- Dart unit/HTTP tests and a Node cross-language conformance test covering the
  real Dart host against the real JS runtime.
