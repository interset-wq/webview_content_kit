# Changelog

## 1.0.0 (2027-01-01)

### Changed

- Promoted the package to 1.0.0 with no breaking changes since 0.4.1. The public
  Dart API, the browser runtime surface and the v1 bridge protocol contract are
  now covered by Semantic Versioning; protocol negotiation remains independent
  so incompatible peers can still be rolled out safely.
- README documents the stability status and versioning policy.

## 0.4.1 (2026-12-28)

### Fixed

- Browser runtime `attach()` now defaults `target` to `globalThis`/`window`
  instead of referencing an undefined `root` binding in the factory closure.
  The browser example and callers omitting `target` work again.

## 0.4.0 (2026-12-28)

### Added

- `webViewContentKitRuntime` exported from the Dart library: the exact browser
  runtime script is embedded so Flutter/WebView hosts can serve it from their
  loopback server without manually copying an asset. `tool/generate_runtime.dart`
  regenerates it and `test/runtime_script_test.dart` checks parity.
- Standalone `example/` now consumes only the published `^0.4.0` package and
  tests mounted assets, runtime/config serving, JSON/raw routes and the bridge
  handshake, including a Node run of the exported runtime in CI.
- Optional `rejectInvalidRanges: true` on `OfflineContentServer.start` for
  hosts that require malformed, unknown-unit and multi-range `Range` headers
  to return `416` instead of being ignored (default behavior unchanged).

### Fixed

- Browser runtime reports the package version `0.4.0` in its banner and
  `VERSION` export (was stale `0.1.0`).

## 0.3.0 (2026-12-26)

### Added

- Prefix raw routes: a registered raw route name now also matches subpaths
  (`/routes/<name>/<path...>`). Handlers receive the matched `routeName` and
  `routeTail` on `OfflineRequest`, and `routeUri` accepts an optional `path`
  argument for building subpath URLs.
- Optional request cancellation negotiated through the `"cancel"` capability.
  Both the Dart and JavaScript endpoints advertise it automatically and send a
  `cancel` message only when the remote peer advertised support, preserving v1
  compatibility with older peers.
- Dart cancellation APIs: `BridgeAbortController` / `BridgeAbortSignal`,
  `BridgeCancelledException` (code `cancelled`), a `signal` option on
  `BridgeEndpoint.call` / `callTyped`, and
  `registerCancellableMethod` / `registerTypedCancellable` with
  `BridgeRequestContext`.
- JavaScript runtime cancellation APIs: `signal` support in `runtime.call`
  options (standard `AbortSignal`) and a `signal` on the handler context
  `{ method, id, signal }` that aborts on remote cancel or disposal.
- Cancelled requests are removed locally, ignore late responses, and suppress
  responses from cancelled remote handlers. Local timeouts remain local and do
  not send `cancel`.
- Dart unit and Node interop tests cover cancellation in both directions and
  legacy peers without the cancellation capability.

## 0.2.0 (2026-12-25)

### Added

- `ContentMount` for mapping arbitrary normalized URL prefixes (for example
  `reader`, `repo`, `repo/docs`, `preview`, `ipynb`) to a `ContentSource`.
  Mounts use longest-prefix matching, reject reserved/duplicate prefixes at
  startup, and keep traversal, encoded-slash and symlink protections.
- Per-mount `ContentPolicy` with `allowedExtensions` / `allowedMimeTypes`
  allowlists, `rejectHiddenPaths`, merged custom `headers`, per-mount
  `cacheControl`, static or dynamic HTML CSP (`contentSecurityPolicy`,
  `resolveContentSecurityPolicy`) and optional SVG CSP (`applyCspToSvg`).
- `ContentSecurityPolicy.standalonePreview({required bool allowScripts})` for
  strict HTML/SVG preview documents with an explicit script toggle.
- Raw/binary/streaming routes under `/t/<token>/routes/<name>` using
  `OfflineResponse.bytes`, `.text`, `.json` and `.stream`. Streaming responses
  are opened lazily with `(start, length)`, never opened for `HEAD`, `304` or
  `416`, and support single-range slices and conditional validators.
- Safe response header handling across sources, mounts, raw responses and
  `OfflineHttpException`: malformed names/values are ignored and server-owned
  headers cannot be overridden.
- URL helpers `mountUri`, `mountBaseUrl`, `routeUri`, and `documentUri`
  `mount:` support for building token-scoped document, book and asset URLs.
- Reader-like integration tests covering mounted reader/repo/preview/ipynb
  areas, media allowlists, dynamic preview CSP, JSON note/site/page/search
  routes and an image-proxy raw route.

### Changed

- Static serving now flows through mounts internally while preserving the
  existing `source:` / `/assets`, `/config` and `/api` behavior and signatures.
- Asset responses advertise `Accept-Ranges: bytes` and support single-range
  `Range` requests (`206 Partial Content`, `416` on unsatisfiable ranges,
  range-aware `HEAD`).
- Static and raw responses emit `ETag` and optional `Last-Modified`, honoring
  `If-None-Match` and `If-Modified-Since` with `304 Not Modified`.
- `ContentAsset` accepts optional `etag` and `lastModified`;
  `DirectoryContentSource` derives both from file metadata and implements the
  optional `StreamingContentSource` interface so large media streams lazily.

### Fixed

- CSP keyword sources such as `'none'` are now quoted correctly in generated
  policy headers.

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
