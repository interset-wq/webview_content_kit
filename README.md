# webview_content_kit

Offline, testable web content runtime for embedded WebViews.

It packages the pieces mobile apps using local WebView content usually
reimplement by hand:

1. **A versioned JSON bridge** between the Dart host and the bundled JavaScript
   runtime, with request/response calls, timeouts, events, capability
   negotiation and structured errors.
2. **A token-guarded loopback content server** that serves mounted offline
   bundles, same-origin config scripts, JSON endpoints and raw/binary/streaming
   routes without `file://` hacks.
3. **A dependency-free browser/Node runtime** (`runtime/webview-content-kit.js`)
   that implements the same protocol, works under a strict CSP and can be
   tested in Node without a device or WebView.

> Status: **1.0.0 stable**. The public Dart API, browser runtime surface and
> v1 bridge protocol contract follow Semantic Versioning. The protocol version
> is negotiated independently so incompatible changes can be rolled out safely.

## Why

Embedding a web frontend inside a mobile WebView often starts as stringly
typed `runJavaScript("window.foo && window.foo(...)")` calls and a local HTTP
server. Over time that grows into:

- fragile JSON parsing on both sides and no timeout/cancellation story;
- startup config injected as inline scripts, which fights strict CSP;
- local file access and path traversal bugs;
- ad-hoc mount routing, MIME allowlists and CSP rules mixed into app code;
- host/frontend behavior that cannot be exercised in CI because no WebView is
  running.

`webview_content_kit` keeps the moving parts small and testable:

- Dart core is pure Dart with **no runtime dependencies**.
- The JS runtime is a single file with **no build step or npm dependencies**.
- A Node-based cross-language test runs the real Dart protocol implementation
  against the real JS runtime.

## Architecture

```
┌──────────────────────────┐        JSON messages        ┌──────────────────────────┐
│ Dart / Flutter host      │  ◄──────────────────────►  │ WebView page             │
│                          │   requests / responses      │ runtime/webview-         │
│ BridgeEndpoint           │   events / handshake        │ content-kit.js           │
│  - ScriptBridgeTransport │                             │  - createRuntime/attach  │
│  - typed registration    │                             │  - handlers, events      │
└───────────┬──────────────┘                             └───────────┬──────────────┘
            │                                                        │
            │ token-guarded loopback HTTP                            │ fetch / assets
            ▼                                                        ▼
┌──────────────────────────────────────────────────────────────────────────────────┐
│ OfflineContentServer                                                             │
│  /t/<token>/<mount>/<path>   mounted ContentSource + per-mount ContentPolicy      │
│  /t/<token>/config/<path>    same-origin JS from ConfigScript (CSP-friendly)      │
│  /t/<token>/api/<name>       JSON route handlers                                  │
│  /t/<token>/routes/<name>    raw/binary/streaming OfflineResponse handlers        │
└──────────────────────────────────────────────────────────────────────────────────┘
```

## Quick start

Add the package:

```sh
dart pub add webview_content_kit
```

Or in `pubspec.yaml`:

```yaml
dependencies:
  webview_content_kit: ^1.0.0
```

Alternative (Git):

```yaml
dependencies:
  webview_content_kit:
    git:
      url: https://github.com/interset-wq/webview_content_kit.git
      ref: v1.0.0
```

The Dart library exports the browser runtime as `webViewContentKitRuntime`
(and keeps the same file at `runtime/webview-content-kit.js`), so a host can
either serve that string from its loopback server/mount or copy the file into
its WebView assets. The inline `runtime_script_test.dart` keeps the exported
string byte-identical to the source file. A Flutter adapter package that wraps
the server and runtime automatically is on the roadmap; the standalone
`example/` package proves both the published Dart API and Node runtime.

### 1. Serve offline content

```dart
import 'package:webview_content_kit/webview_content_kit.dart';

final server = await OfflineContentServer.start(
  // Equivalent to an explicit ContentMount(prefix: 'assets', source: ...).
  source: DirectoryContentSource('/path/to/site'),
  configs: [
    ConfigScript(
      path: 'ui.js',
      globals: {
        'APP_LANG': 'en',
        'APP_LABELS': {'close': 'Close', 'retry': 'Retry'},
      },
    ),
  ],
  jsonRoutes: {
    'note': (request) async => {
      'markdown': '# Hello from Dart',
      'theme': request.query('theme') ?? 'light',
    },
  },
  contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
);

final uri = server.documentUri(
  path: 'index.html',
  queryParameters: {'theme': 'dark'},
);
// Open `uri` in your WebView.
```

The server binds `127.0.0.1` on a random port, puts a random token in every
URL, only accepts `GET`/`HEAD`, rejects traversal/encoded-slash paths and
serves config as a same-origin script:

```html
<script src="../config/ui.js"></script>
<script src="../runtime/webview-content-kit.js"></script>
<script src="app.js"></script>
```

### 2. Add mounts and raw routes

```dart
late final OfflineContentServer server;
server = await OfflineContentServer.start(
  contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
  configs: [
    ConfigScript(path: 'ui.js', globals: {'LANG': 'en'}),
  ],
  mounts: [
    ContentMount(
      prefix: 'repo',
      source: DirectoryContentSource(repoRoot),
      policy: const ContentPolicy(
        allowedExtensions: {'.png', '.jpg', '.mp4', '.mp3'},
        rejectHiddenPaths: true,
        headers: {'X-Content-Kind': 'repo'},
      ),
    ),
    ContentMount(
      prefix: 'preview',
      source: DirectoryContentSource(previewRoot),
      policy: ContentPolicy(
        allowedExtensions: {'.html', '.svg', '.css', '.js', '.png'},
        rejectHiddenPaths: true,
        applyCspToSvg: true,
        resolveContentSecurityPolicy: (request, path, contentType) =>
            ContentSecurityPolicy.standalonePreview(
          allowScripts: request.query('scripts') == '1',
        ),
      ),
    ),
  ],
  jsonRoutes: {
    'note': (request) => {
      'markdown': '# Hello',
      'noteBaseUrl': '${server.mountBaseUrl('repo')}docs/',
    },
  },
  routes: {
    'img': (request) async {
      final url = request.query('url') ?? '';
      final bytes = await fetchRemoteImage(url);
      if (bytes == null) {
        throw const OfflineHttpException(502, 'Image Unavailable');
      }
      return OfflineResponse.bytes(
        bytes,
        contentType: 'image/png',
        cacheControl: 'no-store',
      );
    },
  },
);

final document = server.documentUri(
  mount: 'preview',
  path: 'index.html',
  queryParameters: {'scripts': '0'},
);
final imageProxy = server.routeUri(
  'img',
  queryParameters: {'url': 'https://example.com/a.png'},
);
```

### 3. Connect the bridge

Host side (for example with Flutter's `webview_flutter`):

```dart
final transport = ScriptBridgeTransport(
  evaluate: controller.runJavaScript,
  // Must match `receiveName` passed to WebViewContentKit.attach() on the page.
  receiveName: '__webviewContentKitReceive',
);
final bridge = BridgeEndpoint(transport: transport);

bridge.registerMethod('host.copyText', (params) {
  final text = asJsonObject(params)!['text']! as String;
  // await Clipboard.setData(...);
  return true;
});

controller.addJavaScriptChannel(
  'WebViewContentKit',
  onMessageReceived: (message) => bridge.handleMessage(message.message),
);

final session = await bridge.ready;
await bridge.emit('theme', {'dark': true});
final result = await bridge.call('render', params: {'path': 'README.md'});
```

Page side:

```js
const kit = WebViewContentKit.attach({
  channelName: 'WebViewContentKit',
  receiveName: '__webviewContentKitReceive',
  capabilities: ['events'],
});

kit.on('theme', (data) => {
  document.documentElement.dataset.theme = data.dark ? 'dark' : 'light';
});

kit.registerMethod('render', async (params) => {
  const response = await fetch(`../api/note?path=${encodeURIComponent(params.path)}`);
  const note = await response.json();
  // ... render Markdown ...
  return { headings: 3 };
});

await kit.ready;
await kit.call('host.copyText', { text: 'copied' });
await kit.emit('scroll', { fraction: 0.42 });
```

`attach()` posts messages through `window[channelName].postMessage` and also
supports iOS-style `window.webkit.messageHandlers[channelName]`. The Dart
`ScriptBridgeTransport` pushes messages through `window[receiveName](payload)`.
If you use another WebView plugin, implement `BridgeTransport` with your
`evaluateJavascript` function and forward channel messages to
`bridge.handleMessage`.

### 4. Cancel in-flight requests

Both endpoints advertise the `"cancel"` capability during the handshake. When
the peer also advertises it, cancelling an in-flight call sends a `cancel`
message and aborts the remote handler's signal:

```dart
// Dart host cancelling a request to the page.
final controller = BridgeAbortController();
final pending = bridge.call(
  'render',
  params: {'path': 'README.md'},
  signal: controller.signal,
);
controller.abort('user navigated away');

// Dart host handling a request the page can cancel.
final unregister = bridge.registerCancellableMethod('save', (params, context) {
  context.signal.onAbort(() {
    // stop async work; context.signal.reason is a BridgeCancelledException
  });
  return saveDocument(params);
});
```

```js
// Page runtime cancelling a request to the Dart host.
const controller = new AbortController();
const pending = kit.call('host.save', { text }, { signal: controller.signal });
controller.abort('user navigated away');

// Page runtime handling a request the host can cancel.
kit.registerMethod('render', async (params, context) => {
  // context = { method, id, signal } where signal is a standard AbortSignal
  context.signal.addEventListener('abort', () => {
    // stop async work; context.signal.reason.code is 'cancelled' or 'disposed'
  });
  return render(params);
});
```

Cancellation rejects the local call with code `cancelled` and ignores late
responses safely. Local timeouts still do not cancel remote handlers. If a
peer does not advertise `"cancel"` (for example an older runtime or host),
cancellation stays local and no `cancel` message is sent, preserving v1
compatibility. See [doc/protocol.md](doc/protocol.md#cancellation) for the
message format and error semantics.

### 5. Test without a WebView

```bash
dart pub get
dart analyze --fatal-infos
dart test
node --test runtime/test/*.test.mjs
```

`test/bridge_js_interop_test.dart` spawns Node and runs the JS runtime against
`BridgeEndpoint` over the real JSON protocol: handshake, requests in both
directions, structured errors, events, timeout/late-response handling and
malformed input. `test/reader_integration_test.dart` exercises a reader-like
server with mounted assets/media/preview/notebook stores, JSON routes and an
image-proxy raw route.

## Offline server details

URLs are relative to `origin = http://127.0.0.1:<port>/t/<token>`:

| URL | Purpose |
| --- | --- |
| `/t/<token>/<mount>/<path>` | Files from a `ContentMount` (arbitrary prefix, matched by longest prefix) |
| `/t/<token>/assets/<path>` | Implicit mount for the backwards-compatible `source:` argument |
| `/t/<token>/config/<path>` | JavaScript file assigning `ConfigScript.globals` to `window[...]` |
| `/t/<token>/api/<name>` | JSON route handler registered in `jsonRoutes` |
| `/t/<token>/routes/<name>` | Raw/binary/streaming route handler registered in `routes` |

### Mounts and policies

A `ContentMount` maps a normalized prefix such as `reader`, `repo`,
`repo/docs`, `preview` or `ipynb` to any `ContentSource`. Prefixes are matched
by whole path segments and the longest matching prefix wins, so `repo/docs`
takes precedence over `repo`. Reserved prefixes (`config`, `api`, `routes`),
duplicate prefixes and combining `source:` with an explicit `assets` mount
throw `ArgumentError` at startup. Requests with no matching mount return `404`.

`ContentPolicy` is applied per mount:

- `allowedExtensions`: case-insensitive extension allowlist (with or without
  the leading dot); extensionless or non-matching paths return `403`.
- `allowedMimeTypes`: MIME allowlist compared without parameters, e.g.
  `image/png`; non-matching response types return `403`.
- `rejectHiddenPaths`: rejects any segment starting with `.` with `403`.
- `headers`: merged with headers from `ContentAsset` / `ContentFileInfo`
  (mount headers win on merge); server-owned headers always win on write.
- `cacheControl`: overrides the server `Cache-Control` for this mount.
- `contentSecurityPolicy` / `resolveContentSecurityPolicy`: per-mount HTML CSP
  (and SVG when `applyCspToSvg: true`). A resolver allows dynamic policy such
  as `ContentSecurityPolicy.standalonePreview(allowScripts: request.query('scripts') == '1')`.
  Returning `null` falls back to the mount policy and then the server policy; a
  mount cannot disable CSP configured at the server level.

`DirectoryContentSource` resolves symlinks and rejects files outside its root,
so a mounted repository cannot escape through a symlink. Request paths are
validated after percent-decoding and reject `.`, `..`, encoded slashes and
backslashes.

### Raw and streaming routes

`routes` registers exact (nested names allowed) handlers under `/routes/`.
A handler receives `OfflineRequest` and returns an `OfflineResponse`:

- `OfflineResponse.bytes(...)`, `.text(...)`, `.json(...)`: in-memory responses
  with optional status, content type, `cacheControl`, `etag`, `lastModified`,
  `supportsRanges` (default `true`) and explicit `contentSecurityPolicy`.
- `OfflineResponse.stream(contentLength: ..., open: (start, length) => ...)`:
  lazy response whose opener is called only when a body is written. `HEAD`,
  `304 Not Modified` and `416 Range Not Satisfiable` responses never call it.
  Set `supportsRanges: true` to receive only the requested slice; otherwise the
  full body is opened as `(0, contentLength)`.

Bytes and streams support `ETag` / `Last-Modified` validators and
`If-None-Match` / `If-Modified-Since` conditional requests. Range requests
apply to `200` responses (`206 Partial Content`, `Content-Range`, `416` for
unsatisfiable ranges, range-aware `HEAD`); other statuses are passed through
unchanged.

Handlers can throw `OfflineHttpException(status, message, headers: ...)` for a
controlled plain-text error. Any other exception becomes `500 Internal Server
Error` without leaking details. Header names and values are validated and
control characters are dropped; server-owned headers (`Content-Type`,
`Content-Length`, `Content-Encoding`, `Content-Range`, `Accept-Ranges`, `ETag`, `Last-Modified`,
`Cache-Control`, `Content-Security-Policy`, `X-Content-Type-Options`,
`Transfer-Encoding`, `Connection`) can never be overridden by source, mount,
response or exception headers.

### URL helpers

- `server.uriFor('repo/docs/a.png', queryParameters: ...)`: token-scoped URI.
- `server.mountUri('repo', 'docs/a.png', queryParameters: ...)`: URI inside a
  mount with path validation.
- `server.mountBaseUrl('repo')`: `http://127.0.0.1:<port>/t/<token>/repo/` for
  resolving relative references or returning base URLs in API payloads.
- `server.documentUri(mount: 'reader', path: 'index.html', queryParameters: ...)`
  and `assetUri`, `configUri`, `apiUri`, `routeUri`.

### Security defaults

- random 24-byte URL token; comparison is constant-time;
- IPv4 loopback bind only; no CORS headers;
- `GET`/`HEAD` only, `405` for anything else;
- path segments are validated after percent-decoding (`.`, `..`, slash,
  backslash and NUL are rejected);
- `DirectoryContentSource` resolves symlinks and rejects files outside its
  root; per-mount hidden-path rejection is available;
- `X-Content-Type-Options: nosniff` and `Cache-Control` are set by the server
  and cannot be overridden;
- HTML assets receive the configured `ContentSecurityPolicy` header; mounts can
  tighten or resolve CSP per request, but cannot remove a configured policy;
- JSON route handlers only return JSON; raw route handlers return
  `OfflineResponse`, throw `OfflineHttpException` for controlled errors, and
  anything unexpected becomes `500`;
- static assets also support `Accept-Ranges: bytes`, single-range `Range`
  requests, `ETag`/`Last-Modified` validators and `If-None-Match` /
  `If-Modified-Since` (`304 Not Modified`); `DirectoryContentSource`
  implements `StreamingContentSource` so large media is streamed lazily and
  validators come from file metadata.

The server is intended for local offline content, not as a general-purpose
public web server.

## Migrating a reader-like app

An offline reader/content app usually combines a bundled frontend, local files,
JSON APIs and one or two binary endpoints. The kit owns the generic HTTP
mechanics; the app keeps its domain logic (parsing, indexing, search, access
rules).

A typical route mapping:

| App need | Example `/t/<token>/...` area | Kit mapping |
| --- | --- | --- |
| Bundled web frontend | `/app/*` | `ContentMount(prefix: 'app', source: frontendSource)` |
| Local media/files with extension allowlist | `/media/*` | `ContentMount(prefix: 'media', source: DirectoryContentSource(mediaRoot), policy: ContentPolicy(allowedExtensions: mediaExtensions, rejectHiddenPaths: true))` |
| Standalone HTML/SVG preview with script toggle | `/preview/*` | `ContentMount(prefix: 'preview', ..., policy: ContentPolicy(allowedExtensions: previewExtensions, rejectHiddenPaths: true, applyCspToSvg: true, resolveContentSecurityPolicy: (request, path, contentType) => ContentSecurityPolicy.standalonePreview(allowScripts: request.query('scripts') == '1')))` |
| Derived sidecar assets (e.g. extracted images) | `/attachments/*` | `ContentMount(prefix: 'attachments', source: sidecarSource, policy: ContentPolicy(allowedExtensions: {'.png', '.jpg', '.gif', '.svg'}, applyCspToSvg: true))` or a raw route for dynamic lookup |
| Localized startup config | `/config/ui.js` | `ConfigScript(path: 'ui.js', globals: ...)` (loaded as a same-origin script) |
| Document/site/page/search JSON | `/api/note`, `/api/site`, `/api/page`, `/api/search` | `jsonRoutes` (app keeps domain logic) |
| Remote image/proxy endpoint | `/routes/proxy?url=...` | raw route `routes: {'proxy': handler}`; prefix subpaths are also supported (`/routes/proxy/<tail...>`) |

A thin adapter can build the server like this:

```dart
final server = await OfflineContentServer.start(
  contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
  configs: [
    ConfigScript(path: 'ui.js', globals: {'LANG': lang, 'UI': ui}),
  ],
  mounts: [
    ContentMount(prefix: 'app', source: frontendSource),
    ContentMount(
      prefix: 'media',
      source: DirectoryContentSource(mediaRoot),
      policy: const ContentPolicy(
        allowedExtensions: mediaExtensions,
        rejectHiddenPaths: true,
      ),
    ),
    ContentMount(
      prefix: 'preview',
      source: DirectoryContentSource(mediaRoot),
      policy: ContentPolicy(
        allowedExtensions: previewExtensions,
        rejectHiddenPaths: true,
        applyCspToSvg: true,
        resolveContentSecurityPolicy: (request, path, contentType) =>
            ContentSecurityPolicy.standalonePreview(
          allowScripts: request.query('scripts') == '1',
        ),
      ),
    ),
    ContentMount(prefix: 'attachments', source: sidecarSource),
  ],
  jsonRoutes: {
    'note': (request) => /* app-specific document lookup */,
    'site': (request) => /* app-specific metadata */,
    'page': (request) => /* app-specific page lookup */,
    'search': (request) => /* app-specific full-text search */,
  },
  routes: {
    'proxy': (request) async {
      final bytes = await fetchRemoteBytes(
        request.query('url') ?? '',
        force: request.query('refresh') == '1',
      );
      if (bytes == null) {
        throw const OfflineHttpException(502, 'Upstream Unavailable');
      }
      return OfflineResponse.bytes(
        bytes,
        contentType: sniffContentType(bytes),
        cacheControl: 'no-store',
      );
    },
  },
);
```

With this mapping the app can delete its own routing switch, static/preview
serving methods, symlink boundary checks, range parsing, plain/JSON response
helpers and header/CSP plumbing. The remaining adapter owns only domain data and
URL construction (`server.documentUri(mount: 'app', ...)`,
`server.mountBaseUrl('media')`, `server.routeUri('proxy', ...)`).

Known limits: raw routes match a registered name and its subpaths (the handler
receives `routeName` and `routeTail`); use a `ContentSource` mount for large
tree-shaped static data. Flutter `rootBundle` access still needs a small
app-side `ContentSource` wrapper because the Dart package stays Flutter-free.

## Bridge protocol

See [doc/protocol.md](doc/protocol.md) for the full v1 message format,
handshake, error codes and compatibility rules. In short:

- Runtime sends `hello` with supported protocol range and capabilities.
- Host answers `welcome` with the highest common version, or `reject`.
- After handshake both sides can send `request` / `response` / `cancel` /
  `event`.
- IDs are local strings (`h-1` host, `r-1` runtime); timeouts reject locally
  and late responses are ignored.
- Cancellation uses the negotiated `"cancel"` capability: aborting an outgoing
  call rejects it with `cancelled` and sends a `cancel` message only when the
  peer advertised support; remote handlers receive an `AbortSignal` /
  `BridgeAbortSignal` to stop async work.

## Versioning

Releases follow [Semantic Versioning](https://semver.org/). Starting with
1.0.0, the public Dart API, the browser runtime entry points and the v1 bridge
protocol contract are stable: breaking changes require a new major version.
Additive options and new capabilities are minor releases. The bridge protocol
version is negotiated independently from the package version.

## Roadmap

Near-term ideas, driven by real usage:

- Flutter adapter package that bundles the JS runtime and exposes a
  `WebViewController` extension;
- schema/code generation for shared typed methods between Dart and JS, plus a
  small runtime payload validator;
- browser test harness (headless DOM) for page-side rendering tests;
- optional wildcard/prefix raw route handlers if app adapters need them.

## License

MIT. See [LICENSE](LICENSE).
