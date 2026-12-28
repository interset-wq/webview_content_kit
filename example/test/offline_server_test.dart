import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

void main() {
  late OfflineContentServer server;
  final client = HttpClient();

  setUpAll(() async {
    final siteRoot = Directory('site').absolute.path;
    server = await OfflineContentServer.start(
      contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
      mounts: [
        ContentMount(
          prefix: 'assets',
          source: DirectoryContentSource(siteRoot),
          policy: const ContentPolicy(rejectHiddenPaths: true),
        ),
        ContentMount(
          prefix: 'runtime',
          source: MemoryContentSource({
            'webview-content-kit.js': ContentAsset.text(
              webViewContentKitRuntime,
              contentType: 'text/javascript; charset=utf-8',
            ),
          }),
        ),
      ],
      configs: [
        ConfigScript(
          path: 'ui.js',
          globals: const {
            'APP_LANG': 'en',
            'APP_LABELS': {'close': 'Close', 'retry': 'Retry'},
          },
        ),
      ],
      jsonRoutes: {
        'hello': (request) => {
              'message': 'hello from published webview_content_kit',
              'who': request.query('name') ?? 'world',
            },
      },
      routes: {
        'bytes': (request) => OfflineResponse.bytes(
              utf8.encode('proxy-ok'),
              contentType: 'text/plain; charset=utf-8',
            ),
      },
    );
  });

  tearDownAll(() async {
    client.close(force: true);
    await server.close();
  });

  Future<HttpClientResponse> get(Uri uri) async {
    final request = await client.getUrl(uri);
    return request.close();
  }

  test('serves mounted assets, runtime and localized config', () async {
    final page = await get(
      server.documentUri(),
    );
    expect(page.statusCode, HttpStatus.ok);
    expect(page.headers.value('content-security-policy'), isNotNull);
    await page.drain<void>();

    final runtime = await get(
      server.mountUri('runtime', 'webview-content-kit.js'),
    );
    expect(runtime.statusCode, HttpStatus.ok);
    expect(runtime.headers.contentType?.mimeType, 'text/javascript');
    final runtimeText = await utf8.decodeStream(runtime);
    expect(runtimeText, contains('WebViewContentKit'));

    final config = await get(server.configUri('ui.js'));
    expect(config.statusCode, HttpStatus.ok);
    final script = await utf8.decodeStream(config);
    expect(script, contains('"APP_LABELS"'));
    expect(script, contains('"Retry"'));
  });

  test('serves JSON and raw routes with the token origin', () async {
    final hello = server.apiUri('hello', queryParameters: {'name': 'kit'});
    final response = await get(hello);
    expect(response.statusCode, HttpStatus.ok);
    final json = jsonDecode(await utf8.decodeStream(response)) as Map;
    expect(json['who'], 'kit');
    expect(json['message'], contains('published webview_content_kit'));

    final raw = await get(server.routeUri('bytes'));
    expect(raw.statusCode, HttpStatus.ok);
    expect(await utf8.decodeStream(raw), 'proxy-ok');

    final badToken = await get(
      Uri.parse('http://127.0.0.1:${server.port}/t/wrongtoken/api/hello'),
    );
    expect(badToken.statusCode, HttpStatus.notFound);
    await badToken.drain<void>();
  });

  test('bridge endpoint handshakes with a script transport', () async {
    final sent = <String>[];
    final bridge = BridgeEndpoint(
      transport: CallbackBridgeTransport(sent.add),
    );
    bridge.handleMessage(
      jsonEncode({
        'kind': 'hello',
        'runtime': 'example-runtime',
        'protocolMin': 1,
        'protocolMax': 1,
        'capabilities': ['cancel'],
      }),
    );
    final ready = await bridge.ready;
    expect(ready.protocol, 1);
    expect(sent.single, contains('"kind":"welcome"'));
    await bridge.dispose();
  });
}
