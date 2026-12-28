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
      'media.bin': ContentAsset(
        List<int>.generate(10, (i) => i),
        contentType: 'application/octet-stream',
      ),
      'empty.bin':
          ContentAsset(const [], contentType: 'application/octet-stream'),
      'cached.txt': ContentAsset.text(
        'cached body',
        etag: '"v1"',
        lastModified: DateTime.utc(2026, 12, 20, 10),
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

class _StreamOnlySource implements StreamingContentSource {
  _StreamOnlySource(this.files);

  final Map<String, ContentAsset> files;
  int loadCalls = 0;
  final List<({String path, int start, int? end})> reads = [];

  @override
  Future<ContentAsset?> load(String path) {
    loadCalls++;
    throw StateError('load() must not be called for streaming sources');
  }

  @override
  Future<ContentFileInfo?> stat(String path) async {
    final file = files[path];
    if (file == null) return null;
    return ContentFileInfo(
      length: file.bytes.length,
      contentType: file.contentType,
      headers: file.headers,
      etag: file.etag,
      lastModified: file.lastModified,
    );
  }

  @override
  Future<Stream<List<int>>> openRead(
    String path, {
    int start = 0,
    int? end,
  }) async {
    reads.add((path: path, start: start, end: end));
    final bytes = files[path]!.bytes;
    final stop = end ?? bytes.length;
    return Stream.fromIterable([bytes.sublist(start, stop)]);
  }
}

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
          queryParameters: {'q': 'hello'},
        ),
        headers: {'X-Test': 'yes'},
      );
      expect(api.status, 200);
      expect(api.header('content-type'), startsWith('application/json'));
      expect(api.header('cache-control'), 'no-store');
      expect(api.header('x-content-type-options'), 'nosniff');
      expect(jsonDecode(api.text), {
        'q': 'hello',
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

    test('supports single-range requests and advertises range support',
        () async {
      final server = await OfflineContentServer.start(source: _source());
      addTearDown(server.close);
      final uri = server.assetUri('media.bin');

      final full = await _request(uri);
      expect(full.status, 200);
      expect(full.body, List<int>.generate(10, (i) => i));
      expect(full.header('accept-ranges'), 'bytes');
      expect(full.header('content-length'), '10');
      expect(full.header('etag'), isNotNull);

      final range = await _request(uri, headers: {'Range': 'bytes=2-5'});
      expect(range.status, 206);
      expect(range.header('content-range'), 'bytes 2-5/10');
      expect(range.header('content-length'), '4');
      expect(range.header('accept-ranges'), 'bytes');
      expect(range.body, [2, 3, 4, 5]);

      final openEnd = await _request(uri, headers: {'Range': 'bytes=7-'});
      expect(openEnd.status, 206);
      expect(openEnd.header('content-range'), 'bytes 7-9/10');
      expect(openEnd.body, [7, 8, 9]);

      final suffix = await _request(uri, headers: {'Range': 'bytes=-3'});
      expect(suffix.status, 206);
      expect(suffix.header('content-range'), 'bytes 7-9/10');
      expect(suffix.body, [7, 8, 9]);

      final clamped = await _request(uri, headers: {'Range': 'bytes=8-100'});
      expect(clamped.status, 206);
      expect(clamped.header('content-range'), 'bytes 8-9/10');
      expect(clamped.body, [8, 9]);

      final head = await _request(
        uri,
        method: 'HEAD',
        headers: {'Range': 'bytes=0-3'},
      );
      expect(head.status, 206);
      expect(head.header('content-range'), 'bytes 0-3/10');
      expect(head.header('content-length'), '4');
      expect(head.body, isEmpty);

      for (final invalid in ['bytes=10-', 'bytes=5-2', 'bytes=-0']) {
        final response = await _request(uri, headers: {'Range': invalid});
        expect(response.status, 416, reason: invalid);
        expect(response.header('content-range'), 'bytes */10', reason: invalid);
        expect(response.text, 'Range Not Satisfiable', reason: invalid);
      }

      final empty = await _request(
        server.assetUri('empty.bin'),
        headers: {'Range': 'bytes=0-'},
      );
      expect(empty.status, 416);
      expect(empty.header('content-range'), 'bytes */0');

      final unknownUnit = await _request(
        uri,
        headers: {'Range': 'items=0-1'},
      );
      expect(unknownUnit.status, 200);
      expect(unknownUnit.body, hasLength(10));

      final multiple = await _request(
        uri,
        headers: {'Range': 'bytes=0-1,3-4'},
      );
      expect(multiple.status, 200);
      expect(multiple.body, hasLength(10));
    });

    test('can reject malformed and multi-range headers with 416', () async {
      final server = await OfflineContentServer.start(
        source: MemoryContentSource({
          'a.bin': ContentAsset(List<int>.generate(4, (i) => i)),
        }),
        rejectInvalidRanges: true,
      );
      try {
        final uri = server.assetUri('a.bin');
        for (final header in [
          'bytes=4-5',
          'bytes=0-1,2-3',
          'bytes=abc',
          'items=0-1',
        ]) {
          final response = await _request(uri, headers: {'Range': header});
          expect(response.status, 416, reason: header);
          expect(response.header('content-range'), 'bytes */4', reason: header);
          expect(response.text, 'Range Not Satisfiable', reason: header);
        }
      } finally {
        await server.close();
      }
    });

    test('streams StreamingContentSource assets lazily with ranges', () async {
      final source = _StreamOnlySource({
        'video.bin': ContentAsset(
          List<int>.generate(100, (i) => i),
          contentType: 'application/octet-stream',
          headers: {'X-Stream': 'yes'},
          etag: '"sv1"',
          lastModified: DateTime.utc(2026, 12, 20, 10),
        ),
      });
      final server = await OfflineContentServer.start(source: source);
      addTearDown(server.close);
      final uri = server.assetUri('video.bin');

      final full = await _request(uri);
      expect(full.status, 200);
      expect(full.body, List<int>.generate(100, (i) => i));
      expect(full.header('accept-ranges'), 'bytes');
      expect(full.header('etag'), '"sv1"');
      expect(full.header('x-stream'), 'yes');
      expect(source.loadCalls, 0);
      expect(source.reads, [(path: 'video.bin', start: 0, end: 100)]);

      final range = await _request(uri, headers: {'Range': 'bytes=10-19'});
      expect(range.status, 206);
      expect(range.header('content-range'), 'bytes 10-19/100');
      expect(range.body, List<int>.generate(10, (i) => i + 10));
      expect(source.reads.last, (path: 'video.bin', start: 10, end: 20));

      final head = await _request(
        uri,
        method: 'HEAD',
        headers: {'Range': 'bytes=0-3'},
      );
      expect(head.status, 206);
      expect(head.header('content-range'), 'bytes 0-3/100');
      expect(head.body, isEmpty);
      expect(source.reads, hasLength(2), reason: 'HEAD must not open the file');

      final conditional = await _request(
        uri,
        headers: {'If-None-Match': '"sv1"'},
      );
      expect(conditional.status, 304);
      expect(conditional.body, isEmpty);
      expect(
        source.reads,
        hasLength(2),
        reason: '304 must not open the file',
      );

      final unsatisfiable = await _request(
        uri,
        headers: {'Range': 'bytes=200-'},
      );
      expect(unsatisfiable.status, 416);
      expect(source.reads, hasLength(2));

      final missing = await _request(server.assetUri('missing.bin'));
      expect(missing.status, 404);
    });

    test('supports ETag and If-Modified-Since conditional requests', () async {
      final server = await OfflineContentServer.start(source: _source());
      addTearDown(server.close);
      final uri = server.assetUri('cached.txt');

      final first = await _request(uri);
      expect(first.status, 200);
      expect(first.text, 'cached body');
      expect(first.header('etag'), '"v1"');
      expect(
        first.header('last-modified'),
        HttpDate.format(DateTime.utc(2026, 12, 20, 10)),
      );

      final notModified = await _request(
        uri,
        headers: {'If-None-Match': '"v1"'},
      );
      expect(notModified.status, 304);
      expect(notModified.body, isEmpty);
      expect(notModified.header('etag'), '"v1"');

      final weakMatch = await _request(
        uri,
        headers: {'If-None-Match': 'W/"v1"'},
      );
      expect(weakMatch.status, 304);

      final anyMatch = await _request(
        uri,
        headers: {'If-None-Match': '*'},
      );
      expect(anyMatch.status, 304);

      final differentTag = await _request(
        uri,
        headers: {
          'If-None-Match': '"other"',
          'If-Modified-Since': HttpDate.format(
            DateTime.utc(2026, 12, 21),
          ),
        },
      );
      expect(differentTag.status, 200);
      expect(differentTag.text, 'cached body');

      final sameTime = await _request(
        uri,
        headers: {
          'If-Modified-Since': HttpDate.format(
            DateTime.utc(2026, 12, 20, 10),
          ),
        },
      );
      expect(sameTime.status, 304);

      final older = await _request(
        uri,
        headers: {
          'If-Modified-Since': HttpDate.format(
            DateTime.utc(2026, 12, 20, 9, 59, 59),
          ),
        },
      );
      expect(older.status, 200);

      final malformed = await _request(
        uri,
        headers: {'If-Modified-Since': 'not a date'},
      );
      expect(malformed.status, 200);

      final derivedUri = server.assetUri('utf8.txt');
      final derived = await _request(derivedUri);
      final tag = derived.header('etag');
      expect(tag, isNotNull);
      expect(derived.header('last-modified'), isNull);
      final derived304 = await _request(
        derivedUri,
        headers: {'If-None-Match': tag!},
      );
      expect(derived304.status, 304);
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
      expect(index.etag, isNotNull);
      expect(index.lastModified, isNotNull);

      expect(source, isA<StreamingContentSource>());
      final info = await source.stat('notes/note.md');
      expect(info, isNotNull);
      expect(info!.length, utf8.encode('# 标题').length);
      expect(info.contentType, 'text/x-markdown');
      expect(info.etag, isNotNull);
      expect(info.lastModified, isNotNull);
      final read = await source.openRead('notes/note.md', end: 2);
      final firstBytes = await read.fold<List<int>>(
        <int>[],
        (buffer, chunk) => buffer..addAll(chunk),
      );
      expect(firstBytes, [0x23, 0x20]);
      await expectLater(
        source.openRead('notes/note.md', start: 5, end: 2),
        throwsRangeError,
      );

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
