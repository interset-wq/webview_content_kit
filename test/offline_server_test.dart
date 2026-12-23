import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

class _Response {
  _Response(this.status, this.headers, this.body);

  final int status;
  final Map<String, List<String>> headers;
  final List<int> body;

  String get text => utf8.decode(body);
  String? header(String name) => headers[name.toLowerCase()]?.join(', ');
}

Future<_Response> _request(
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient()..findProxy = ((_) => 'DIRECT');
  try {
    final request = await client.openUrl(method, uri);
    headers.forEach(request.headers.set);
    final response = await request.close();
    final body = await response.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    final captured = <String, List<String>>{};
    response.headers.forEach((name, values) {
      captured[name.toLowerCase()] = List<String>.of(values);
    });
    return _Response(response.statusCode, captured, body);
  } finally {
    client.close(force: true);
  }
}

MemoryContentSource _source() => MemoryContentSource({
      'index.html': ContentAsset.text(
        '<!doctype html><title>测试</title>',
        contentType: 'text/html; charset=utf-8',
      ),
      'style.css': ContentAsset.text(
        'body { color: red; }',
        contentType: 'text/css; charset=utf-8',
      ),
      'utf8.txt': ContentAsset.text('你好 / world'),
      'image.bin': ContentAsset(
        [1, 2, 3],
        headers: {'X-Custom': 'yes', 'X-Content-Type-Options': 'sniff'},
      ),
      'data.probe': ContentAsset([9]),
    });

Map<String, OfflineJsonHandler> _routes() => {
      'note': (request) => {
            'q': request.query('q'),
            'method': request.method,
            'header': request.header('x-test'),
          },
      'nested/info': (request) => [1, 2, 3],
      'error': (request) => throw const OfflineHttpException(
            418,
            "I'm a teapot",
            headers: {'X-Reason': 'teapot'},
          ),
      'crash': (request) => throw StateError('secret detail'),
      'badjson': (request) => Object(),
    };

void main() {
  group('OfflineContentServer', () {
    test('serves token-scoped assets, config scripts and JSON routes',
        () async {
      final csp = ContentSecurityPolicy.offlineDefault();
      final server = await OfflineContentServer.start(
        source: _source(),
        configs: [
          ConfigScript(
            path: 'ui.js',
            globals: {
              'LANG': 'zh',
              'UI': {'close': '关闭', 'html': '</script>'},
            },
          ),
          ConfigScript(path: 'nested/flags.js', globals: {'FLAG': true}),
        ],
        jsonRoutes: _routes(),
        contentSecurityPolicy: csp,
        cacheControl: 'private, max-age=60',
        extraMimeTypes: {'.probe': 'application/x-probe'},
      );
      addTearDown(server.close);

      expect(server.origin, startsWith('http://127.0.0.1:'));
      final originParts = Uri.parse(server.origin).pathSegments;
      expect(originParts.length, 2);
      expect(originParts[0], 't');
      expect(originParts[1], matches(RegExp(r'^[A-Za-z0-9_-]{32}$')));
      expect(server.origin.endsWith('/'), isFalse);

      final assetUri = server.assetUri(
        'index.html',
        queryParameters: {'theme': 'dark'},
      );
      expect(assetUri.queryParameters, {'theme': 'dark'});
      expect(server.documentUri().path, endsWith('/assets/index.html'));
      expect(
        () => server.uriFor('../escape'),
        throwsArgumentError,
      );

      final html = await _request(assetUri);
      expect(html.status, 200);
      expect(html.header('content-type'), startsWith('text/html'));
      expect(html.text, contains('测试'));
      expect(html.header('content-security-policy'), csp.headerValue);
      expect(html.header('x-content-type-options'), 'nosniff');
      expect(html.header('cache-control'), 'private, max-age=60');

      final head = await _request(assetUri, method: 'HEAD');
      expect(head.status, 200);
      expect(head.body, isEmpty);
      expect(
        int.parse(head.header('content-length')!),
        utf8.encode(html.text).length,
      );

      final css = await _request(server.assetUri('style.css'));
      expect(css.status, 200);
      expect(css.header('content-type'), startsWith('text/css'));
      expect(css.header('content-security-policy'), isNull);
      expect(css.header('x-content-type-options'), 'nosniff');

      final text = await _request(server.assetUri('utf8.txt'));
      expect(text.text, '你好 / world');
      expect(
        int.parse(text.header('content-length')!),
        utf8.encode('你好 / world').length,
      );

      final binary = await _request(server.assetUri('image.bin'));
      expect(binary.body, [1, 2, 3]);
      expect(binary.header('content-type'), 'application/octet-stream');
      expect(binary.header('x-custom'), 'yes');
      expect(binary.header('x-content-type-options'), 'nosniff');

      final probe = await _request(server.assetUri('data.probe'));
      expect(probe.header('content-type'), 'application/x-probe');

      final config = await _request(server.configUri('ui.js'));
      expect(config.status, 200);
      expect(config.header('content-type'), startsWith('text/javascript'));
      expect(config.header('cache-control'), 'no-store');
      expect(config.header('x-content-type-options'), 'nosniff');
      expect(config.header('content-security-policy'), isNull);
      expect(config.text, contains('window["LANG"] = "zh";'));
      expect(config.text, contains(r'\u003c/script\u003e'));
      expect(config.text, isNot(contains('</script>')));

      final nestedConfig = await _request(
        server.configUri('nested/flags.js'),
      );
      expect(nestedConfig.text, 'window["FLAG"] = true;\n');

      final configHead = await _request(
        server.configUri('ui.js'),
        method: 'HEAD',
      );
      expect(configHead.body, isEmpty);
      expect(
        int.parse(configHead.header('content-length')!),
        utf8.encode(config.text).length,
      );

      final api = await _request(
        server.apiUri(
          'note',
          queryParameters: {'q': 'pullread'},
        ),
        headers: {'X-Test': 'yes'},
      );
      expect(api.status, 200);
      expect(api.header('content-type'), startsWith('application/json'));
      expect(api.header('cache-control'), 'no-store');
      expect(api.header('x-content-type-options'), 'nosniff');
      expect(jsonDecode(api.text), {
        'q': 'pullread',
        'method': 'GET',
        'header': 'yes',
      });

      final apiHead = await _request(
        server.apiUri('note', queryParameters: {'q': 'x'}),
        method: 'HEAD',
      );
      expect(apiHead.status, 200);
      expect(apiHead.body, isEmpty);
      expect(
        int.parse(apiHead.header('content-length')!),
        utf8.encode('{"q":"x","method":"HEAD","header":null}').length,
      );

      final nested = await _request(server.apiUri('nested/info'));
      expect(jsonDecode(nested.text), [1, 2, 3]);
    });

    test('maps handler errors and rejects invalid requests', () async {
      final server = await OfflineContentServer.start(
        source: _source(),
        jsonRoutes: _routes(),
      );
      addTearDown(server.close);

      final originParts = Uri.parse(server.origin).pathSegments;
      final token = originParts[1];

      final wrongToken = await _request(
        Uri.parse(
            'http://127.0.0.1:${server.port}/t/wrong-token/assets/index.html'),
      );
      expect(wrongToken.status, 404);
      expect(wrongToken.text, 'Not Found');
      expect(wrongToken.header('x-content-type-options'), 'nosniff');

      final shortPath = await _request(
        Uri.parse('http://127.0.0.1:${server.port}/t/$token'),
      );
      expect(shortPath.status, 404);

      final unknownArea = await _request(
        Uri.parse('http://127.0.0.1:${server.port}/t/$token/misc/x'),
      );
      expect(unknownArea.status, 404);

      final unknownAsset = await _request(server.assetUri('missing.txt'));
      expect(unknownAsset.status, 404);
      final unknownConfig = await _request(server.configUri('missing.js'));
      expect(unknownConfig.status, 404);
      final unknownApi = await _request(server.apiUri('missing'));
      expect(unknownApi.status, 404);

      final traversalDotDot = await _request(
        Uri.parse(
          'http://127.0.0.1:${server.port}/t/$token/assets/%2e%2e/secret.txt',
        ),
      );
      expect(traversalDotDot.status, 404);
      final traversalSlash = await _request(
        Uri.parse(
          'http://127.0.0.1:${server.port}/t/$token/assets/a%2Fb.txt',
        ),
      );
      expect(traversalSlash.status, 404);
      final traversalBackslash = await _request(
        Uri.parse(
          'http://127.0.0.1:${server.port}/t/$token/assets/a%5Cb.txt',
        ),
      );
      expect(traversalBackslash.status, 404);

      final post =
          await _request(server.assetUri('index.html'), method: 'POST');
      expect(post.status, 405);
      expect(post.header('allow'), 'GET, HEAD');
      expect(post.header('x-content-type-options'), 'nosniff');

      final teapot = await _request(server.apiUri('error'));
      expect(teapot.status, 418);
      expect(teapot.text, "I'm a teapot");
      expect(teapot.header('x-reason'), 'teapot');

      final crash = await _request(server.apiUri('crash'));
      expect(crash.status, 500);
      expect(crash.text, 'Internal Server Error');
      expect(crash.text, isNot(contains('secret')));

      final badJson = await _request(server.apiUri('badjson'));
      expect(badJson.status, 500);
      expect(badJson.text, 'Internal Server Error');
    });

    test('supports custom tokens and validates startup options', () async {
      final custom = await OfflineContentServer.start(
        source: _source(),
        token: 'custom-token-123',
      );
      addTearDown(custom.close);
      expect(custom.origin, endsWith('/t/custom-token-123'));
      expect(
        (await _request(custom.assetUri('index.html'))).status,
        200,
      );

      await expectLater(
        OfflineContentServer.start(source: _source(), token: 'short'),
        throwsArgumentError,
      );
      await expectLater(
        OfflineContentServer.start(
          source: _source(),
          token: 'bad token!',
        ),
        throwsArgumentError,
      );
      await expectLater(
        OfflineContentServer.start(
          configs: [
            ConfigScript(path: 'ui.js', globals: const {}),
            ConfigScript(path: 'ui.js', globals: const {}),
          ],
        ),
        throwsArgumentError,
      );
      await expectLater(
        OfflineContentServer.start(
          jsonRoutes: {
            'note': (request) => null,
            '/note': (request) => null,
          },
        ),
        throwsArgumentError,
      );
      await expectLater(
        OfflineContentServer.start(
          jsonRoutes: {'../escape': (request) => null},
        ),
        throwsArgumentError,
      );
      await expectLater(
        OfflineContentServer.start(extraMimeTypes: {'probe': 'text/plain'}),
        throwsArgumentError,
      );
    });
  });

  group('ContentSource', () {
    test('MemoryContentSource validates paths', () {
      final source = MemoryContentSource.texts({'a.txt': 'hello'});
      expect(source.paths, ['a.txt']);
      expect(
        () => source.put('../a.txt', ContentAsset.text('bad')),
        throwsArgumentError,
      );
    });

    test('DirectoryContentSource serves files and blocks escapes', () async {
      final temp = await Directory.systemTemp.createTemp('wck_source_');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final root = Directory('${temp.path}${Platform.pathSeparator}root')
        ..createSync();
      final nested = Directory(
        '${root.path}${Platform.pathSeparator}notes',
      )..createSync();
      File(
        '${root.path}${Platform.pathSeparator}index.html',
      ).writeAsStringSync('<!doctype html>home');
      File(
        '${nested.path}${Platform.pathSeparator}note.md',
      ).writeAsStringSync('# 标题');

      final source = DirectoryContentSource(
        root.path,
        extraMimeTypes: {'.md': 'text/x-markdown'},
      );
      final index = await source.load('index.html');
      expect(index, isNotNull);
      expect(index!.contentType, startsWith('text/html'));
      expect(utf8.decode(index.bytes), contains('home'));

      final markdown = await source.load('notes/note.md');
      expect(markdown!.contentType, 'text/x-markdown');
      expect(utf8.decode(markdown.bytes), '# 标题');

      expect(await source.load('../outside.txt'), isNull);
      expect(await source.load('notes/../../outside.txt'), isNull);
      expect(await source.load('notes'), isNull);
      expect(await source.load('missing.txt'), isNull);

      if (!Platform.isWindows) {
        final outside = File(
          '${temp.path}${Platform.pathSeparator}outside.txt',
        )..writeAsStringSync('secret');
        Link(
          '${root.path}${Platform.pathSeparator}leak.txt',
        ).createSync(outside.path);
        expect(await source.load('leak.txt'), isNull);

        Link(
          '${root.path}${Platform.pathSeparator}inside-link.html',
        ).createSync('${root.path}${Platform.pathSeparator}index.html');
        final linked = await source.load('inside-link.html');
        expect(linked, isNotNull);
        expect(utf8.decode(linked!.bytes), contains('home'));
      }
    });
  });
}
