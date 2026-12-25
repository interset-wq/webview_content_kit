import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

import 'http_test_support.dart';

const _mediaExtensions = {
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.avif',
  '.bmp',
  '.ico',
  '.svg',
  '.mp4',
  '.webm',
  '.ogv',
  '.mp3',
  '.m4a',
  '.wav',
  '.ogg',
  '.oga',
  '.flac',
};

const _previewExtensions = {
  '.html',
  '.htm',
  '.svg',
  '.css',
  '.js',
  '.mjs',
  '.json',
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.avif',
  '.bmp',
  '.ico',
  '.woff',
  '.woff2',
  '.ttf',
  '.otf',
  '.eot',
  '.mp4',
  '.webm',
  '.ogv',
  '.mp3',
  '.m4a',
  '.wav',
  '.ogg',
  '.oga',
  '.flac',
};

void main() {
  group('Reader-like integration', () {
    late Directory temp;
    late Directory repo;
    late Directory preview;
    late Directory outside;
    late OfflineContentServer server;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('wck_reader_');
      repo = Directory('${temp.path}${Platform.pathSeparator}repo')
        ..createSync();
      preview = Directory('${temp.path}${Platform.pathSeparator}preview')
        ..createSync();
      outside = Directory('${temp.path}${Platform.pathSeparator}outside')
        ..createSync();

      final docs = Directory('${repo.path}${Platform.pathSeparator}docs')
        ..createSync();
      File('${docs.path}${Platform.pathSeparator}image.png')
          .writeAsBytesSync([1, 2, 3, 4]);
      File('${docs.path}${Platform.pathSeparator}video.mp4')
          .writeAsBytesSync(List<int>.generate(100, (i) => i));
      File('${docs.path}${Platform.pathSeparator}secret.txt')
          .writeAsStringSync('secret');
      Directory('${repo.path}${Platform.pathSeparator}.hidden').createSync();
      File(
        '${repo.path}${Platform.pathSeparator}.hidden'
        '${Platform.pathSeparator}secret.png',
      ).writeAsBytesSync([9, 9]);
      File('${outside.path}${Platform.pathSeparator}leak.png')
          .writeAsBytesSync([9, 9, 9]);
      if (!Platform.isWindows) {
        Link('${docs.path}${Platform.pathSeparator}escape.png')
            .createSync('${outside.path}${Platform.pathSeparator}leak.png');
      }

      File('${preview.path}${Platform.pathSeparator}index.html')
          .writeAsStringSync(
        '<!doctype html><script src="app.js"></script>',
      );
      File('${preview.path}${Platform.pathSeparator}app.js')
          .writeAsStringSync("console.log('preview')");
      File('${preview.path}${Platform.pathSeparator}logo.svg')
          .writeAsStringSync(
        '<svg xmlns="http://www.w3.org/2000/svg"></svg>',
      );
      File('${preview.path}${Platform.pathSeparator}style.css')
          .writeAsStringSync('body {}');
      File('${preview.path}${Platform.pathSeparator}notes.md')
          .writeAsStringSync('# not served');
      File('${preview.path}${Platform.pathSeparator}.env')
          .writeAsStringSync('SECRET=1');

      final readerSource = MemoryContentSource({
        'index.html': ContentAsset.text(
          '<!doctype html><script src="app.js"></script>',
          contentType: 'text/html; charset=utf-8',
        ),
        'app.js': ContentAsset.text(
          'console.log("reader")',
          contentType: 'text/javascript; charset=utf-8',
        ),
        'style.css': ContentAsset.text(
          'body {}',
          contentType: 'text/css; charset=utf-8',
        ),
      });
      final ipynbSource = MemoryContentSource({
        'aaaaaaaaaaaaaaaa.png': ContentAsset(
          [137, 80, 78, 71, 1],
          contentType: 'image/png',
        ),
        'bbbbbbbbbbbbbbbb.svg': ContentAsset.text(
          '<svg/>',
          contentType: 'image/svg+xml',
        ),
      });

      server = await OfflineContentServer.start(
        contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
        configs: [
          ConfigScript(
            path: 'ui.js',
            globals: {
              'LANG': 'en',
              'UI': {'close': 'Close'},
            },
          ),
        ],
        mounts: [
          ContentMount(prefix: 'reader', source: readerSource),
          ContentMount(
            prefix: 'repo',
            source: DirectoryContentSource(repo.path),
            policy: const ContentPolicy(
              allowedExtensions: _mediaExtensions,
              rejectHiddenPaths: true,
              headers: {'X-Content-Kind': 'repo'},
            ),
          ),
          ContentMount(
            prefix: 'preview',
            source: DirectoryContentSource(preview.path),
            policy: ContentPolicy(
              allowedExtensions: _previewExtensions,
              rejectHiddenPaths: true,
              applyCspToSvg: true,
              resolveContentSecurityPolicy: (request, path, contentType) =>
                  ContentSecurityPolicy.standalonePreview(
                allowScripts: request.query('scripts') == '1',
              ),
            ),
          ),
          ContentMount(
            prefix: 'ipynb',
            source: ipynbSource,
            policy: const ContentPolicy(
              allowedExtensions: {'.png', '.jpg', '.gif', '.svg'},
              applyCspToSvg: true,
              contentSecurityPolicy: ContentSecurityPolicy({
                'default-src': ["'none'"],
                'style-src': ["'unsafe-inline'"],
              }),
            ),
          ),
        ],
        jsonRoutes: {
          'note': (request) => {
                'markdown': '# Hello',
                'notePath': request.query('path'),
                'noteBaseUrl': '${server.mountBaseUrl('repo')}docs/',
                'repoBaseUrl': server.mountBaseUrl('repo'),
              },
          'site': (request) => {
                'mode': 'book',
                'homePath': 'README.md',
                'bookBaseUrl': '${server.mountBaseUrl('repo')}docs/',
              },
          'page': (request) {
            final path = request.query('path');
            if (path == null || path.trim().isEmpty) {
              throw const OfflineHttpException(400, 'Missing page path');
            }
            if (path == 'docs/ch1.md') {
              return {
                'mode': 'book',
                'path': path,
                'markdown': 'chapter body',
                'noteBaseUrl': '${server.mountBaseUrl('repo')}docs/',
              };
            }
            throw const OfflineHttpException(404, 'Page not found');
          },
          'search': (request) {
            final q = (request.query('q') ?? '').trim();
            return {
              'query': q,
              'results': q.isEmpty
                  ? const <Object>[]
                  : [
                      {'path': 'docs/ch1.md', 'title': 'Chapter 1'},
                    ],
            };
          },
        },
        routes: {
          'img': (request) {
            final url = (request.query('url') ?? '').trim();
            if (url == 'https://example.test/pic.png') {
              return OfflineResponse.bytes(
                [7, 8, 9],
                contentType: 'image/png',
                cacheControl: 'no-store',
              );
            }
            throw const OfflineHttpException(502, 'Image Unavailable');
          },
        },
      );
    });

    tearDown(() async {
      await server.close();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('serves reader shell, config, API metadata and mounted media',
        () async {
      final document = server.documentUri(
        mount: 'reader',
        queryParameters: {
          'path': 'docs/note.md',
          'theme': 'dark',
          'font': '18',
        },
      );
      expect(document.path, endsWith('/reader/index.html'));
      expect(document.queryParameters['path'], 'docs/note.md');

      final html = await httpRequest(document);
      expect(html.status, 200);
      expect(html.text, contains('app.js'));
      expect(
        html.header('content-security-policy'),
        ContentSecurityPolicy.offlineDefault().headerValue,
      );
      expect(html.header('x-content-type-options'), 'nosniff');
      expect(html.header('cache-control'), 'no-store');

      final readerJs = await httpRequest(
        server.mountUri('reader', 'app.js'),
      );
      expect(readerJs.status, 200);
      expect(readerJs.header('content-type'), startsWith('text/javascript'));

      final config = await httpRequest(server.configUri('ui.js'));
      expect(config.status, 200);
      expect(config.header('content-type'), startsWith('text/javascript'));
      expect(config.text, contains('window["LANG"] = "en";'));
      expect(config.text, contains('"close":"Close"'));

      final note = await httpRequest(
        server.apiUri('note', queryParameters: {'path': 'docs/note.md'}),
      );
      expect(note.status, 200);
      final noteJson = jsonDecode(note.text) as Map<String, dynamic>;
      expect(noteJson['markdown'], '# Hello');
      expect(noteJson['notePath'], 'docs/note.md');
      expect(
        noteJson['noteBaseUrl'],
        '${server.origin}/repo/docs/',
      );
      expect(noteJson['repoBaseUrl'], '${server.origin}/repo/');

      final imageBase = Uri.parse(noteJson['noteBaseUrl'] as String);
      final image = await httpRequest(imageBase.resolve('image.png'));
      expect(image.status, 200);
      expect(image.body, [1, 2, 3, 4]);
      expect(image.header('content-type'), startsWith('image/png'));
      expect(image.header('x-content-kind'), 'repo');
      expect(image.header('accept-ranges'), 'bytes');
      final etag = image.header('etag');
      expect(etag, isNotNull);

      final imageRange = await httpRequest(
        imageBase.resolve('image.png'),
        headers: {'Range': 'bytes=0-1'},
      );
      expect(imageRange.status, 206);
      expect(imageRange.header('content-range'), 'bytes 0-1/4');
      expect(imageRange.body, [1, 2]);

      final image304 = await httpRequest(
        imageBase.resolve('image.png'),
        headers: {'If-None-Match': etag!},
      );
      expect(image304.status, 304);
      expect(image304.body, isEmpty);

      final video = await httpRequest(
        server.mountUri('repo', 'docs/video.mp4'),
        headers: {'Range': 'bytes=10-19'},
      );
      expect(video.status, 206);
      expect(video.header('content-type'), startsWith('video/mp4'));
      expect(video.header('content-range'), 'bytes 10-19/100');
      expect(video.body, List<int>.generate(10, (i) => i + 10));

      final videoHead = await httpRequest(
        server.mountUri('repo', 'docs/video.mp4'),
        method: 'HEAD',
        headers: {'Range': 'bytes=0-3'},
      );
      expect(videoHead.status, 206);
      expect(videoHead.header('content-range'), 'bytes 0-3/100');
      expect(videoHead.body, isEmpty);

      final site = await httpRequest(server.apiUri('site'));
      expect(site.status, 200);
      final siteJson = jsonDecode(site.text) as Map<String, dynamic>;
      expect(siteJson['mode'], 'book');
      expect(siteJson['bookBaseUrl'], '${server.origin}/repo/docs/');

      final missingPage = await httpRequest(server.apiUri('page'));
      expect(missingPage.status, 400);
      final page = await httpRequest(
        server.apiUri('page', queryParameters: {'path': 'docs/ch1.md'}),
      );
      expect(page.status, 200);
      expect(
        (jsonDecode(page.text) as Map<String, dynamic>)['markdown'],
        'chapter body',
      );
      final unknownPage = await httpRequest(
        server.apiUri('page', queryParameters: {'path': 'docs/missing.md'}),
      );
      expect(unknownPage.status, 404);

      final search = await httpRequest(
        server.apiUri('search', queryParameters: {'q': 'hello'}),
      );
      expect(search.status, 200);
      final searchJson = jsonDecode(search.text) as Map<String, dynamic>;
      expect(searchJson['results'], hasLength(1));
      final emptySearch = await httpRequest(
        server.apiUri('search', queryParameters: {'q': ''}),
      );
      expect(
        (jsonDecode(emptySearch.text) as Map<String, dynamic>)['results'],
        isEmpty,
      );

      final proxied = await httpRequest(
        server.routeUri(
          'img',
          queryParameters: {'url': 'https://example.test/pic.png'},
        ),
      );
      expect(proxied.status, 200);
      expect(proxied.body, [7, 8, 9]);
      expect(proxied.header('content-type'), startsWith('image/png'));
      expect(proxied.header('cache-control'), 'no-store');
      final proxiedHead = await httpRequest(
        server.routeUri(
          'img',
          queryParameters: {'url': 'https://example.test/pic.png'},
        ),
        method: 'HEAD',
      );
      expect(proxiedHead.status, 200);
      expect(proxiedHead.header('content-length'), '3');
      expect(proxiedHead.body, isEmpty);
      final failedProxy = await httpRequest(
        server.routeUri(
          'img',
          queryParameters: {'url': 'https://example.test/missing.png'},
        ),
      );
      expect(failedProxy.status, 502);
      expect(failedProxy.text, 'Image Unavailable');
    });

    test('enforces mounted policies, shadowed CSP and token isolation',
        () async {
      final denied = await httpRequest(
        server.mountUri('repo', 'docs/secret.txt'),
      );
      expect(denied.status, 403);
      final hidden = await httpRequest(
        server.mountUri('repo', '.hidden/secret.png'),
      );
      expect(hidden.status, 403);
      final previewDoc = await httpRequest(
        server.mountUri('preview', 'notes.md'),
      );
      expect(previewDoc.status, 403);
      final previewHidden = await httpRequest(
        server.mountUri('preview', '.env'),
      );
      expect(previewHidden.status, 403);
      final previewScript = await httpRequest(
        server.mountUri('preview', 'app.js'),
      );
      expect(previewScript.status, 200);
      expect(previewScript.header('content-security-policy'), isNull);

      for (final traversal in [
        Uri.parse(
          '${server.origin}/repo/docs/%2e%2e/secret.txt',
        ),
        Uri.parse('${server.origin}/repo/docs%2Fimage.png'),
      ]) {
        final response = await httpRequest(traversal);
        expect(
          response.status,
          anyOf(403, 404),
          reason: traversal.toString(),
        );
        expect(response.text, isNot(contains('secret')));
      }

      if (!Platform.isWindows) {
        final escaped = await httpRequest(
          server.mountUri('repo', 'docs/escape.png'),
        );
        expect(escaped.status, 404);
        expect(escaped.body, isNot(contains(9)));
      }

      final previewNoScripts = await httpRequest(
        server.mountUri(
          'preview',
          'index.html',
          queryParameters: {'scripts': '0'},
        ),
      );
      expect(
        previewNoScripts.header('content-security-policy'),
        ContentSecurityPolicy.standalonePreview(allowScripts: false)
            .headerValue,
      );
      final previewScripts = await httpRequest(
        server.mountUri(
          'preview',
          'index.html',
          queryParameters: {'scripts': '1'},
        ),
      );
      expect(
        previewScripts.header('content-security-policy'),
        ContentSecurityPolicy.standalonePreview(allowScripts: true).headerValue,
      );
      final previewSvg = await httpRequest(
        server.mountUri(
          'preview',
          'logo.svg',
          queryParameters: {'scripts': '0'},
        ),
      );
      expect(
        previewSvg.header('content-security-policy'),
        ContentSecurityPolicy.standalonePreview(allowScripts: false)
            .headerValue,
      );

      final notebookPng = await httpRequest(
        server.mountUri('ipynb', 'aaaaaaaaaaaaaaaa.png'),
      );
      expect(notebookPng.status, 200);
      expect(notebookPng.header('content-type'), startsWith('image/png'));
      expect(notebookPng.body, [137, 80, 78, 71, 1]);
      final notebookSvg = await httpRequest(
        server.mountUri('ipynb', 'bbbbbbbbbbbbbbbb.svg'),
      );
      expect(notebookSvg.status, 200);
      expect(notebookSvg.header('content-type'), startsWith('image/svg+xml'));
      expect(
        notebookSvg.header('content-security-policy'),
        "default-src 'none'; style-src 'unsafe-inline'",
      );
      expect(
        (await httpRequest(
          server.mountUri('ipynb', 'dddddddddddddddd.png'),
        ))
            .status,
        404,
      );
      expect(
        (await httpRequest(
          server.mountUri('ipynb', 'aaaaaaaaaaaaaaaa.txt'),
        ))
            .status,
        403,
      );

      final token = Uri.parse(server.origin).pathSegments[1];
      expect(token, matches(RegExp(r'^[A-Za-z0-9_-]{32}$')));
      for (final path in [
        '/reader/index.html',
        '/repo/docs/image.png',
        '/api/note?path=docs/note.md',
        '/config/ui.js',
        '/routes/img?url=https://example.test/pic.png',
      ]) {
        final response = await httpRequest(
          Uri.parse('http://127.0.0.1:${server.port}/t/wrong-token$path'),
        );
        expect(response.status, 404, reason: path);
      }
      final post = await httpRequest(
        server.mountUri('reader', 'index.html'),
        method: 'POST',
      );
      expect(post.status, 405);
      expect(post.header('allow'), 'GET, HEAD');
    });
  });
}
