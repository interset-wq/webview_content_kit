# webview_content_kit

Offline, testable web content runtime for embedded WebViews.

It packages three pieces that mobile apps using local WebView content usually
reimplement by hand:

1. **A versioned JSON bridge** between the Dart host and the bundled JavaScript
   runtime, with request/response calls, timeouts, events, capability
   negotiation and structured errors.
2. **A token-guarded loopback content server** that serves offline assets,
   same-origin config scripts and JSON endpoints without `file://` hacks.
3. **A dependency-free browser/Node runtime** (`runtime/webview-content-kit.js`)
   that implements the same protocol, works under a strict CSP and can be
   tested in Node without a device or WebView.

> Status: **0.1.0 experimental**. The API was shaped by real needs from the
> PullRead app and will evolve before 1.0. The protocol version is negotiated
> independently so incompatible changes can be rolled out safely.

## Why

Embedding a web frontend inside a mobile WebView often starts as stringly
typed `runJavaScript("window.foo && window.foo(...)")` calls and a local HTTP
server. Over time that grows into:

- fragile JSON parsing on both sides and no timeout/cancellation story;
- startup config injected as inline scripts, which fights strict CSP;
- local file access and path traversal bugs;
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
│  /t/<token>/assets/<path>  static assets from ContentSource                      │
│  /t/<token>/config/<path>  same-origin JS from ConfigScript (CSP-friendly)       │
│  /t/<token>/api/<name>     JSON route handlers                                   │
└──────────────────────────────────────────────────────────────────────────────────┘
```

## Quick start

The package is not published on pub.dev yet. Depend on it via Git:

```yaml
dependencies:
  webview_content_kit:
    git:
      url: https://github.com/interset-wq/webview_content_kit.git
      ref: main
```

Copy `runtime/webview-content-kit.js` into your app's bundled WebView assets
(for example `assets/reader/runtime/webview-content-kit.js`). A Flutter adapter
package that bundles the asset automatically is on the roadmap.

### 1. Serve offline content

```dart
import 'package:webview_content_kit/webview_content_kit.dart';

final server = await OfflineContentServer.start(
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
<script src="runtime/webview-content-kit.js"></script>
<script src="app.js"></script>
```

### 2. Connect the bridge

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

### 3. Test without a WebView

```bash
dart pub get
dart analyze --fatal-infos
dart test
node --test runtime/test/*.test.mjs
```

`test/bridge_js_interop_test.dart` spawns Node and runs the JS runtime against
`BridgeEndpoint` over the real JSON protocol: handshake, requests in both
directions, structured errors, events, timeout/late-response handling and
malformed input.

## Offline server details

URLs are relative to `origin = http://127.0.0.1:<port>/t/<token>`:

| URL | Purpose |
| --- | --- |
| `/t/<token>/assets/<path>` | Static content from `ContentSource` (`MemoryContentSource`, `DirectoryContentSource` or your own) |
| `/t/<token>/config/<path>` | JavaScript file assigning `ConfigScript.globals` to `window[...]` |
| `/t/<token>/api/<name>` | JSON route handler registered in `jsonRoutes` |

Security defaults:

- random 24-byte URL token; comparison is constant-time;
- IPv4 loopback bind only; no CORS headers;
- `GET`/`HEAD` only, `405` for anything else;
- path segments are validated after percent-decoding (`.`, `..`, slash,
  backslash and NUL are rejected);
- `DirectoryContentSource` resolves symlinks and rejects files outside its
  root;
- `X-Content-Type-Options: nosniff` and `Cache-Control` are set by the server
  (asset-provided headers cannot override them);
- HTML assets receive the configured `ContentSecurityPolicy` header (default
  policy is available via `ContentSecurityPolicy.offlineDefault()`);
- JSON route handlers only return JSON; throw `OfflineHttpException` for a
  controlled plain-text error, anything else becomes `500`.

Static assets also support local media playback and caching:

- `Accept-Ranges: bytes` with single-range `Range: bytes=start-end`,
  `bytes=start-` and `bytes=-suffix` requests (`206 Partial Content`,
  `Content-Range`, `416` for unsatisfiable ranges; `HEAD` mirrors headers);
- `ETag` (explicit `ContentAsset.etag` or a deterministic content tag) and
  optional `Last-Modified` (`ContentAsset.lastModified`), with
  `If-None-Match` and `If-Modified-Since` returning `304 Not Modified`;
- `DirectoryContentSource` derives validators from file size and mtime.

For large media/PDF files, implement `StreamingContentSource` (or use
`DirectoryContentSource`, which already does): the server reads metadata via
`stat()` and opens only the requested byte range with `openRead()`. `HEAD` and
`304` responses never open the file body, and range responses stream just that
slice. In-memory sources can keep using `ContentSource.load()`.

The server is intended for local offline content, not as a general-purpose
public web server.

## Bridge protocol

See [doc/protocol.md](doc/protocol.md) for the full v1 message format,
handshake, error codes and compatibility rules. In short:

- Runtime sends `hello` with supported protocol range and capabilities.
- Host answers `welcome` with the highest common version, or `reject`.
- After handshake both sides can send `request` / `response` / `event`.
- IDs are local strings (`h-1` host, `r-1` runtime); timeouts reject locally
  and late responses are ignored.

## Roadmap

Near-term ideas, driven by real usage:

- Flutter adapter package that bundles the JS runtime and exposes a
  `WebViewController` extension;
- schema/code generation for shared typed methods between Dart and JS, plus a
  small runtime payload validator;
- browser test harness (headless DOM) for page-side rendering tests;
- optional request cancellation message and handler abort signal.

## License

MIT. See [LICENSE](LICENSE).
