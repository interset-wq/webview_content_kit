import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

import 'http_test_support.dart';

void main() {
  group('Raw routes', () {
    test('serve binary, text and JSON responses with safe headers', () async {
      final globalCsp = ContentSecurityPolicy.offlineDefault();
      final server = await OfflineContentServer.start(
        contentSecurityPolicy: globalCsp,
        routes: {
          'image': (request) => OfflineResponse.bytes(
                [137, 80, 78, 71],
                contentType: 'image/png',
                cacheControl: 'private, max-age=5',
                headers: {
                  'X-Route': 'image',
                  'X-Content-Type-Options': 'sniff',
                  'Content-Type': 'text/evil',
                  'Cache-Control': 'public, max-age=999',
                  'Content-Security-Policy': 'default-src *',
                  'X-Bad\r\nInjected': 'yes',
                  'X-Injected-Value': 'ok\r\nX-Evil: 1',
                },
              ),
          'text': (request) => OfflineResponse.text('hello'),
          'nested/json': (request) => OfflineResponse.json(
                {'ok': true},
                etag: '"v1"',
              ),
          'status': (request) => OfflineResponse.text(
                'upstream failed',
                statusCode: 502,
              ),
          'html': (request) => OfflineResponse.text(
                '<h1>hi</h1>',
                contentType: 'text/html; charset=utf-8',
              ),
          'html-custom-csp': (request) => OfflineResponse.text(
                '<h1>hi</h1>',
                contentType: 'text/html; charset=utf-8',
                contentSecurityPolicy:
                    ContentSecurityPolicy.standalonePreview(allowScripts: true),
              ),
        },
      );
      addTearDown(server.close);

      expect(server.routeUri('image').path, endsWith('/routes/image'));
      expect(
        server.routeUri('nested/json',
            queryParameters: {'a': 'b'}).queryParameters,
        {'a': 'b'},
      );

      final image = await httpRequest(server.routeUri('image'));
      expect(image.status, 200);
      expect(image.body, [137, 80, 78, 71]);
      expect(image.header('content-type'), startsWith('image/png'));
      expect(image.header('x-route'), 'image');
      expect(image.header('x-injected'), isNull);
      expect(image.header('x-evil'), isNull);
      expect(image.header('x-bad'), isNull);
      expect(image.header('x-content-type-options'), 'nosniff');
      expect(image.header('cache-control'), 'private, max-age=5');
      expect(image.header('content-security-policy'), isNull);
      expect(image.header('accept-ranges'), 'bytes');
      expect(image.header('etag'), isNotNull);
      expect(image.header('content-length'), '4');

      final imageHead =
          await httpRequest(server.routeUri('image'), method: 'HEAD');
      expect(imageHead.status, 200);
      expect(imageHead.body, isEmpty);
      expect(imageHead.header('content-length'), '4');

      final text = await httpRequest(server.routeUri('text'));
      expect(text.status, 200);
      expect(text.header('content-type'), startsWith('text/plain'));
      expect(text.text, 'hello');

      final json = await httpRequest(server.routeUri('nested/json'));
      expect(json.status, 200);
      expect(json.header('content-type'), startsWith('application/json'));
      expect(json.header('etag'), '"v1"');
      expect(json.text, '{"ok":true}');
      final json304 = await httpRequest(
        server.routeUri('nested/json'),
        headers: {'If-None-Match': '"v1"'},
      );
      expect(json304.status, 304);
      expect(json304.body, isEmpty);
      expect(json304.header('etag'), '"v1"');

      final failed = await httpRequest(server.routeUri('status'));
      expect(failed.status, 502);
      expect(failed.text, 'upstream failed');
      expect(failed.header('content-type'), startsWith('text/plain'));
      expect(failed.header('cache-control'), 'no-store');
      expect(failed.header('accept-ranges'), isNull);
      final failedRange = await httpRequest(
        server.routeUri('status'),
        headers: {'Range': 'bytes=0-1'},
      );
      expect(failedRange.status, 502);
      expect(failedRange.text, 'upstream failed');

      final html = await httpRequest(server.routeUri('html'));
      expect(html.header('content-security-policy'), globalCsp.headerValue);
      final customCsp = await httpRequest(
        server.routeUri('html-custom-csp'),
      );
      expect(
        customCsp.header('content-security-policy'),
        ContentSecurityPolicy.standalonePreview(allowScripts: true).headerValue,
      );

      expect((await httpRequest(server.routeUri('missing'))).status, 404);
      expect(
        (await httpRequest(
          Uri.parse('${server.origin}/routes/%2e%2e/image'),
        ))
            .status,
        404,
      );
    });

    test('maps controlled and unexpected handler errors safely', () async {
      final server = await OfflineContentServer.start(
        routes: {
          'teapot': (request) => throw const OfflineHttpException(
                418,
                "I'm a teapot",
                headers: {
                  'X-Reason': 'teapot',
                  'Content-Type': 'text/evil',
                  'X-Content-Type-Options': 'sniff',
                  'X-Evil': 'bad\r\nvalue',
                },
              ),
          'crash': (request) => throw StateError('secret detail'),
          'bad-json': (request) => OfflineResponse.json(Object()),
        },
      );
      addTearDown(server.close);

      final teapot = await httpRequest(server.routeUri('teapot'));
      expect(teapot.status, 418);
      expect(teapot.text, "I'm a teapot");
      expect(teapot.header('x-reason'), 'teapot');
      expect(teapot.header('content-type'), startsWith('text/plain'));
      expect(teapot.header('x-content-type-options'), 'nosniff');
      expect(teapot.header('cache-control'), 'no-store');
      expect(teapot.header('x-evil'), isNull);

      final crash = await httpRequest(server.routeUri('crash'));
      expect(crash.status, 500);
      expect(crash.text, 'Internal Server Error');
      expect(crash.text, isNot(contains('secret')));

      final badJson = await httpRequest(server.routeUri('bad-json'));
      expect(badJson.status, 500);
      expect(badJson.text, 'Internal Server Error');
    });

    test('streams raw responses lazily and honors HEAD, range and 304',
        () async {
      final bytes = List<int>.generate(100, (i) => i);
      final opens = <({int start, int length})>[];
      Stream<List<int>> openSlice(int start, int length) {
        opens.add((start: start, length: length));
        final slice = bytes.sublist(start, start + length);
        final split = slice.length ~/ 2;
        return Stream.fromIterable([
          slice.sublist(0, split),
          slice.sublist(split),
        ]);
      }

      final plainOpens = <({int start, int length})>[];
      var emptyOpens = 0;
      final lastModified = DateTime.utc(2026, 12, 20, 10);
      final server = await OfflineContentServer.start(
        routes: {
          'video': (request) => OfflineResponse.stream(
                contentLength: bytes.length,
                open: openSlice,
                contentType: 'application/octet-stream',
                headers: {'X-Stream': 'yes'},
                etag: '"sv1"',
                lastModified: lastModified,
                supportsRanges: true,
              ),
          'plain-stream': (request) => OfflineResponse.stream(
                contentLength: 20,
                open: (start, length) {
                  plainOpens.add((start: start, length: length));
                  return Stream.fromIterable([
                    List<int>.generate(length, (i) => start + i),
                  ]);
                },
              ),
          'empty-stream': (request) => OfflineResponse.stream(
                contentLength: 0,
                open: (start, length) {
                  emptyOpens++;
                  return const Stream.empty();
                },
                supportsRanges: true,
              ),
        },
      );
      addTearDown(server.close);

      final full = await httpRequest(server.routeUri('video'));
      expect(full.status, 200);
      expect(full.body, bytes);
      expect(full.header('accept-ranges'), 'bytes');
      expect(full.header('etag'), '"sv1"');
      expect(full.header('last-modified'), HttpDate.format(lastModified));
      expect(full.header('x-stream'), 'yes');
      expect(opens, [(start: 0, length: 100)]);

      final range = await httpRequest(
        server.routeUri('video'),
        headers: {'Range': 'bytes=10-19'},
      );
      expect(range.status, 206);
      expect(range.header('content-range'), 'bytes 10-19/100');
      expect(range.header('content-length'), '10');
      expect(range.body, List<int>.generate(10, (i) => i + 10));
      expect(opens.last, (start: 10, length: 10));

      final opensBeforeHead = opens.length;
      final head = await httpRequest(
        server.routeUri('video'),
        method: 'HEAD',
        headers: {'Range': 'bytes=0-3'},
      );
      expect(head.status, 206);
      expect(head.header('content-range'), 'bytes 0-3/100');
      expect(head.header('content-length'), '4');
      expect(head.body, isEmpty);
      expect(opens.length, opensBeforeHead, reason: 'HEAD must not open body');

      final conditional = await httpRequest(
        server.routeUri('video'),
        headers: {'If-None-Match': '"sv1"'},
      );
      expect(conditional.status, 304);
      expect(conditional.body, isEmpty);
      expect(opens.length, opensBeforeHead, reason: '304 must not open body');

      final since = await httpRequest(
        server.routeUri('video'),
        headers: {'If-Modified-Since': HttpDate.format(lastModified)},
      );
      expect(since.status, 304);
      expect(opens.length, opensBeforeHead);

      final unsatisfiable = await httpRequest(
        server.routeUri('video'),
        headers: {'Range': 'bytes=200-'},
      );
      expect(unsatisfiable.status, 416);
      expect(unsatisfiable.header('content-range'), 'bytes */100');
      expect(opens.length, opensBeforeHead);

      final plain = await httpRequest(
        server.routeUri('plain-stream'),
        headers: {'Range': 'bytes=0-4'},
      );
      expect(plain.status, 200);
      expect(plain.header('accept-ranges'), isNull);
      expect(plain.body, List<int>.generate(20, (i) => i));
      expect(plainOpens, [(start: 0, length: 20)]);

      final empty = await httpRequest(
        server.routeUri('empty-stream'),
        headers: {'Range': 'bytes=0-'},
      );
      expect(empty.status, 416);
      expect(empty.header('content-range'), 'bytes */0');
      expect(emptyOpens, 0);
    });

    test('byte responses support range and conditional requests', () async {
      final lastModified = DateTime.utc(2026, 12, 20, 10);
      final server = await OfflineContentServer.start(
        routes: {
          'data': (request) => OfflineResponse.bytes(
                List<int>.generate(10, (i) => i),
                contentType: 'application/octet-stream',
                lastModified: lastModified,
                headers: {'X-Route': 'data'},
              ),
          'no-range': (request) => OfflineResponse.bytes(
                List<int>.generate(10, (i) => i),
                supportsRanges: false,
              ),
        },
      );
      addTearDown(server.close);

      final first = await httpRequest(server.routeUri('data'));
      expect(first.status, 200);
      expect(first.body, List<int>.generate(10, (i) => i));
      expect(first.header('accept-ranges'), 'bytes');
      final etag = first.header('etag');
      expect(etag, isNotNull);
      expect(first.header('last-modified'), HttpDate.format(lastModified));

      final range = await httpRequest(
        server.routeUri('data'),
        headers: {'Range': 'bytes=2-5'},
      );
      expect(range.status, 206);
      expect(range.header('content-range'), 'bytes 2-5/10');
      expect(range.header('content-length'), '4');
      expect(range.body, [2, 3, 4, 5]);
      expect(range.header('x-route'), 'data');

      final headRange = await httpRequest(
        server.routeUri('data'),
        method: 'HEAD',
        headers: {'Range': 'bytes=1-2'},
      );
      expect(headRange.status, 206);
      expect(headRange.header('content-range'), 'bytes 1-2/10');
      expect(headRange.header('content-length'), '2');
      expect(headRange.body, isEmpty);

      final notModified = await httpRequest(
        server.routeUri('data'),
        headers: {'If-None-Match': etag!},
      );
      expect(notModified.status, 304);
      expect(notModified.body, isEmpty);
      expect(notModified.header('etag'), etag);

      final since = await httpRequest(
        server.routeUri('data'),
        headers: {'If-Modified-Since': HttpDate.format(lastModified)},
      );
      expect(since.status, 304);

      final noRange = await httpRequest(
        server.routeUri('no-range'),
        headers: {'Range': 'bytes=0-1'},
      );
      expect(noRange.status, 200);
      expect(noRange.header('accept-ranges'), isNull);
      expect(noRange.header('etag'), isNull);
      expect(noRange.body, hasLength(10));
    });

    test('matches raw route prefixes and exposes route tail', () async {
      final server = await OfflineContentServer.start(
        routes: {
          'img': (request) => OfflineResponse.json({
                'name': request.routeName,
                'tail': request.routeTail,
                'url': request.query('url'),
              }),
          'nested/info': (request) => OfflineResponse.json({
                'name': request.routeName,
                'tail': request.routeTail,
              }),
        },
      );
      addTearDown(server.close);

      final exact = await httpRequest(
        server.routeUri(
          'img',
          queryParameters: {'url': 'https://example.com/a.png'},
        ),
      );
      expect(exact.status, 200);
      expect(jsonDecode(exact.text), {
        'name': 'img',
        'tail': '',
        'url': 'https://example.com/a.png',
      });

      final subpath = await httpRequest(
        server.routeUri(
          'img',
          path: 'thumb/120',
          queryParameters: {'url': 'https://example.com/a.png'},
        ),
      );
      expect(subpath.status, 200);
      expect(jsonDecode(subpath.text), {
        'name': 'img',
        'tail': 'thumb/120',
        'url': 'https://example.com/a.png',
      });

      final nestedExact = await httpRequest(server.routeUri('nested/info'));
      expect(nestedExact.status, 200);
      expect(jsonDecode(nestedExact.text), {
        'name': 'nested/info',
        'tail': '',
      });

      final nestedTail = await httpRequest(
        server.routeUri('nested/info', path: 'v2/latest'),
      );
      expect(nestedTail.status, 200);
      expect(jsonDecode(nestedTail.text), {
        'name': 'nested/info',
        'tail': 'v2/latest',
      });

      expect((await httpRequest(server.routeUri('missing'))).status, 404);
      expect(
        (await httpRequest(server.routeUri('missing', path: 'x'))).status,
        404,
      );

      for (final bad in [
        '${server.origin}/routes/img/%2e%2e/secret',
        '${server.origin}/routes/img/%2e',
        '${server.origin}/routes/img/a%2Fb',
      ]) {
        expect(
          (await httpRequest(Uri.parse(bad))).status,
          404,
          reason: bad,
        );
      }
    });

    test('validates raw route names at startup', () async {
      await expectLater(
        OfflineContentServer.start(
          routes: {
            'img': (request) => OfflineResponse.text('a'),
            '/img': (request) => OfflineResponse.text('b'),
          },
        ),
        throwsArgumentError,
      );
      for (final invalid in ['../escape', '/', '']) {
        await expectLater(
          OfflineContentServer.start(
            routes: {invalid: (request) => OfflineResponse.text('x')},
          ),
          throwsArgumentError,
          reason: invalid,
        );
      }
      await expectLater(
        OfflineContentServer.start(
          routes: {
            'nested/a': (request) => OfflineResponse.text('a'),
            'nested//a': (request) => OfflineResponse.text('b'),
          },
        ),
        throwsArgumentError,
      );
    });
  });
}
