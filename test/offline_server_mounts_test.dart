import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

import 'http_test_support.dart';

void main() {
  group('Content mounts', () {
    test('serves arbitrary prefixes and prefers the longest prefix', () async {
      final server = await OfflineContentServer.start(
        mounts: [
          ContentMount(
            prefix: '/reader/',
            source: MemoryContentSource({
              'index.html': ContentAsset.text(
                '<!doctype html><title>reader</title>',
                contentType: 'text/html; charset=utf-8',
              ),
              'app.js': ContentAsset.text(
                'console.log(1)',
                contentType: 'text/javascript; charset=utf-8',
              ),
            }),
          ),
          ContentMount(
            prefix: 'repo',
            source: MemoryContentSource({
              'root.png': ContentAsset([1]),
              'docs/a.png': ContentAsset([2, 2]),
              'docs/fallback.png': ContentAsset([9, 9]),
            }),
          ),
          ContentMount(
            prefix: 'repo/docs',
            source: MemoryContentSource({
              'a.png': ContentAsset([3, 3, 3]),
              'specific.txt': ContentAsset.text('nested'),
            }),
          ),
        ],
      );
      addTearDown(server.close);

      final readerIndex = await httpRequest(
        server.mountUri('reader', 'index.html'),
      );
      expect(readerIndex.status, 200);
      expect(readerIndex.header('content-type'), startsWith('text/html'));
      expect(readerIndex.text, contains('reader'));

      final readerJs = await httpRequest(server.mountUri('reader', 'app.js'));
      expect(readerJs.status, 200);
      expect(readerJs.header('content-type'), startsWith('text/javascript'));

      final repoRoot = await httpRequest(
        server.mountUri('repo', 'root.png'),
      );
      expect(repoRoot.status, 200);
      expect(repoRoot.body, [1]);

      // `repo/docs/a.png` must come from the longer `repo/docs` mount.
      final nested = await httpRequest(
        server.mountUri('repo', 'docs/a.png'),
      );
      expect(nested.status, 200);
      expect(nested.body, [3, 3, 3]);

      // A path only present in the shorter mount must not fall back.
      final shadowed = await httpRequest(
        server.mountUri('repo', 'docs/fallback.png'),
      );
      expect(shadowed.status, 404);

      final exactLongPrefix = await httpRequest(
        server.mountUri('repo/docs', 'specific.txt'),
      );
      expect(exactLongPrefix.status, 200);
      expect(exactLongPrefix.text, 'nested');

      expect((await httpRequest(server.mountUri('reader', 'missing'))).status,
          404);
      expect(
        (await httpRequest(
          Uri.parse('${server.origin}/assets/index.html'),
        ))
            .status,
        404,
      );
      expect(
        (await httpRequest(Uri.parse('${server.origin}/unknown/x'))).status,
        404,
      );
      expect(
        (await httpRequest(Uri.parse('${server.origin}/reader'))).status,
        404,
      );
      expect(
        (await httpRequest(Uri.parse('${server.origin}/repo/docs'))).status,
        404,
      );

      final document = server.documentUri(
        mount: 'reader',
        queryParameters: {'path': 'docs/note.md', 'theme': 'dark'},
      );
      expect(document.path, endsWith('/reader/index.html'));
      expect(document.queryParameters['path'], 'docs/note.md');
      expect(document.queryParameters['theme'], 'dark');
      expect(server.documentUri().path, endsWith('/assets/index.html'));
      expect(
        server.mountUri('/repo/', 'docs/a.png').path,
        endsWith('/repo/docs/a.png'),
      );
      expect(
        server.mountBaseUrl('/repo/'),
        '${server.origin}/repo/',
      );
      expect(
        server.mountBaseUrl('nested/repo'),
        '${server.origin}/nested/repo/',
      );
      expect(
        () => server.mountUri('repo', '../escape'),
        throwsArgumentError,
      );
      expect(
        () => server.mountBaseUrl('../escape'),
        throwsArgumentError,
      );
      expect(
        () => server.documentUri(mount: 'bad/../prefix'),
        throwsArgumentError,
      );
    });

    test('validates prefixes, reserved names and source conflicts at startup',
        () async {
      final source = MemoryContentSource();
      expect(
        () => ContentMount(prefix: '../escape', source: source),
        throwsArgumentError,
      );
      expect(
        () => ContentMount(prefix: '', source: source),
        throwsArgumentError,
      );
      expect(
        () => ContentMount(prefix: '/', source: source),
        throwsArgumentError,
      );

      for (final reserved in ['config', 'api', 'routes', 'api/v2']) {
        await expectLater(
          OfflineContentServer.start(
            mounts: [
              ContentMount(prefix: reserved, source: source),
            ],
          ),
          throwsArgumentError,
          reason: reserved,
        );
      }
      await expectLater(
        OfflineContentServer.start(
          mounts: [
            ContentMount(prefix: 'repo', source: source),
            ContentMount(prefix: '/repo/', source: source),
          ],
        ),
        throwsArgumentError,
      );
      await expectLater(
        OfflineContentServer.start(
          source: source,
          mounts: [
            ContentMount(prefix: 'assets', source: source),
          ],
        ),
        throwsArgumentError,
      );
    });

    test('enforces extension and MIME allowlists per mount', () async {
      final media = MemoryContentSource({
        'photo.png': ContentAsset([1, 2]),
        'UPPER.PNG': ContentAsset([3, 4]),
        'note.txt': ContentAsset.text('secret'),
        'noext': ContentAsset([5]),
        'icon.svg': ContentAsset.text('<svg/>'),
      });
      final typed = MemoryContentSource({
        'image': ContentAsset([7], contentType: 'image/png'),
        'text': ContentAsset.text('ok'),
        'raw': ContentAsset([8]),
      });
      final server = await OfflineContentServer.start(
        mounts: [
          ContentMount(
            prefix: 'media',
            source: media,
            policy: const ContentPolicy(
              allowedExtensions: {'PNG', '.jpg'},
            ),
          ),
          ContentMount(
            prefix: 'typed',
            source: typed,
            policy: const ContentPolicy(
              allowedMimeTypes: {'IMAGE/PNG', 'text/plain; charset=utf-8'},
            ),
          ),
          ContentMount(prefix: 'open', source: media),
        ],
      );
      addTearDown(server.close);

      expect((await httpRequest(server.mountUri('media', 'photo.png'))).status,
          200);
      expect((await httpRequest(server.mountUri('media', 'UPPER.PNG'))).status,
          200);
      for (final denied in ['note.txt', 'noext', 'icon.svg']) {
        final response = await httpRequest(server.mountUri('media', denied));
        expect(response.status, 403, reason: denied);
        expect(response.text, 'Forbidden', reason: denied);
      }

      expect(
          (await httpRequest(server.mountUri('typed', 'image'))).status, 200);
      expect(
        (await httpRequest(server.mountUri('typed', 'image')))
            .header('content-type'),
        'image/png',
      );
      expect((await httpRequest(server.mountUri('typed', 'text'))).status, 200);
      final deniedRaw = await httpRequest(server.mountUri('typed', 'raw'));
      expect(deniedRaw.status, 403);

      // Other mounts are unaffected by the allowlists above.
      expect(
          (await httpRequest(server.mountUri('open', 'note.txt'))).status, 200);
      expect((await httpRequest(server.mountUri('open', 'noext'))).status, 200);
    });

    test('rejects hidden paths, traversal and symlink escapes', () async {
      final temp = await Directory.systemTemp.createTemp('wck_mounts_');
      final outside = await Directory.systemTemp.createTemp('wck_outside_');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      final repo = Directory('${temp.path}${Platform.pathSeparator}repo')
        ..createSync();
      final docs = Directory('${repo.path}${Platform.pathSeparator}docs')
        ..createSync();
      File('${docs.path}${Platform.pathSeparator}image.png')
          .writeAsBytesSync([1, 2, 3]);
      File('${repo.path}${Platform.pathSeparator}.env')
          .writeAsStringSync('SECRET=1');
      final git = Directory('${repo.path}${Platform.pathSeparator}.git')
        ..createSync();
      File('${git.path}${Platform.pathSeparator}config')
          .writeAsStringSync('secret');
      File('${outside.path}${Platform.pathSeparator}leak.png')
          .writeAsBytesSync([9, 9, 9]);

      final source = DirectoryContentSource(repo.path);
      final server = await OfflineContentServer.start(
        mounts: [
          ContentMount(
            prefix: 'secret',
            source: source,
            policy: const ContentPolicy(
              rejectHiddenPaths: true,
              allowedExtensions: {'.png', '.txt'},
            ),
          ),
          ContentMount(
            prefix: 'repo',
            source: source,
            policy: const ContentPolicy(
              allowedExtensions: {'.png'},
            ),
          ),
        ],
      );
      addTearDown(server.close);

      expect(
        (await httpRequest(server.mountUri('secret', 'docs/image.png'))).status,
        200,
      );
      for (final hidden in ['.env', '.git/config']) {
        final response = await httpRequest(server.mountUri('secret', hidden));
        expect(response.status, 403, reason: hidden);
        expect(response.text, isNot(contains('SECRET')), reason: hidden);
      }

      for (final traversal in [
        '/repo/%2e%2e/secret.txt',
        '/repo/docs%2Fimage.png',
        '/repo/docs%5Cimage.png',
      ]) {
        final response = await httpRequest(
          Uri.parse('http://127.0.0.1:${server.port}/t/${_token(server)}'
              '$traversal'),
        );
        expect(response.status, 404, reason: traversal);
      }

      if (!Platform.isWindows) {
        Link('${docs.path}${Platform.pathSeparator}escape.png')
            .createSync('${outside.path}${Platform.pathSeparator}leak.png');
        final escaped = await httpRequest(
          server.mountUri('repo', 'docs/escape.png'),
        );
        expect(escaped.status, 404);
        expect(escaped.body, isNot(contains(9)));
      }

      final wrongToken = await httpRequest(
        Uri.parse(
          'http://127.0.0.1:${server.port}/t/wrong-token/secret/docs/image.png',
        ),
      );
      expect(wrongToken.status, 404);
      final post = await httpRequest(
        server.mountUri('repo', 'docs/image.png'),
        method: 'POST',
      );
      expect(post.status, 405);
      expect(post.header('allow'), 'GET, HEAD');
    });

    test('merges mount headers and never lets them override server headers',
        () async {
      final csp = ContentSecurityPolicy.offlineDefault();
      final server = await OfflineContentServer.start(
        contentSecurityPolicy: csp,
        mounts: [
          ContentMount(
            prefix: 'site',
            source: MemoryContentSource({
              'index.html': ContentAsset(
                [60, 104, 116, 109, 108, 62],
                contentType: 'text/html; charset=utf-8',
                headers: {
                  'X-Asset': 'asset',
                  'X-Shared': 'asset',
                  'X-Content-Type-Options': 'sniff',
                  'Content-Type': 'text/evil',
                  'Cache-Control': 'public, max-age=999',
                  'Content-Security-Policy': 'default-src *',
                },
              ),
            }),
            policy: const ContentPolicy(
              cacheControl: 'private, max-age=30',
              headers: {
                'X-Mount': 'mount',
                'X-Shared': 'mount',
                'X-Custom': 'ok',
                'X-Content-Type-Options': 'sniff',
                'Content-Type': 'text/evil',
                'Cache-Control': 'public, max-age=999',
                'Content-Security-Policy': "script-src 'unsafe-inline'",
                'X-Bad\r\nInjected': 'yes',
                'X-Injected-Value': 'ok\r\nX-Evil: 1',
                'X-Nul': 'bad\x00value',
              },
            ),
          ),
          ContentMount(
            prefix: 'plain',
            source: MemoryContentSource({
              'index.html': ContentAsset.text(
                '<!doctype html>',
                contentType: 'text/html; charset=utf-8',
              ),
            }),
          ),
        ],
      );
      addTearDown(server.close);

      final response = await httpRequest(
        server.mountUri('site', 'index.html'),
      );
      expect(response.status, 200);
      expect(response.header('x-asset'), 'asset');
      expect(response.header('x-shared'), 'mount');
      expect(response.header('x-mount'), 'mount');
      expect(response.header('x-custom'), 'ok');
      expect(response.header('content-type'), startsWith('text/html'));
      expect(response.header('cache-control'), 'private, max-age=30');
      expect(response.header('content-security-policy'), csp.headerValue);
      expect(response.header('x-content-type-options'), 'nosniff');
      expect(response.header('x-injected'), isNull);
      expect(response.header('x-evil'), isNull);
      expect(response.header('x-bad'), isNull);
      expect(response.header('x-nul'), isNull);
      expect(response.header('etag'), isNotNull);

      final plain = await httpRequest(
        server.mountUri('plain', 'index.html'),
      );
      expect(plain.header('cache-control'), 'no-store');
      expect(plain.header('content-security-policy'), csp.headerValue);
    });

    test('supports per-mount CSP and dynamic standalone preview scripts',
        () async {
      final strict = ContentSecurityPolicy({
        'default-src': const ["'none'"],
        'script-src': const ["'none'"],
      });
      final previewPolicy = ContentPolicy(
        allowedExtensions: const {'.html', '.svg', '.css', '.js'},
        rejectHiddenPaths: true,
        applyCspToSvg: true,
        resolveContentSecurityPolicy: (request, path, contentType) =>
            ContentSecurityPolicy.standalonePreview(
          allowScripts: request.query('scripts') == '1',
        ),
      );
      final server = await OfflineContentServer.start(
        contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
        mounts: [
          ContentMount(
            prefix: 'docs',
            source: MemoryContentSource({
              'index.html': ContentAsset.text(
                '<!doctype html>',
                contentType: 'text/html; charset=utf-8',
              ),
              'diagram.svg': ContentAsset.text(
                '<svg/>',
                contentType: 'image/svg+xml',
              ),
              'style.css': ContentAsset.text(
                'body {}',
                contentType: 'text/css; charset=utf-8',
              ),
            }),
            policy: ContentPolicy(contentSecurityPolicy: strict),
          ),
          ContentMount(
            prefix: 'preview',
            source: MemoryContentSource({
              'index.html': ContentAsset.text(
                '<!doctype html><script>1</script>',
                contentType: 'text/html; charset=utf-8',
              ),
              'logo.svg': ContentAsset.text(
                '<svg><script>1</script></svg>',
                contentType: 'image/svg+xml',
              ),
              'style.css': ContentAsset.text(
                'body {}',
                contentType: 'text/css; charset=utf-8',
              ),
            }),
            policy: previewPolicy,
          ),
        ],
      );
      addTearDown(server.close);

      final docsHtml = await httpRequest(
        server.mountUri('docs', 'index.html'),
      );
      expect(docsHtml.header('content-security-policy'), strict.headerValue);
      final docsSvg = await httpRequest(
        server.mountUri('docs', 'diagram.svg'),
      );
      expect(docsSvg.header('content-security-policy'), isNull);
      final docsCss = await httpRequest(
        server.mountUri('docs', 'style.css'),
      );
      expect(docsCss.header('content-security-policy'), isNull);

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

      final svgNoScripts = await httpRequest(
        server.mountUri(
          'preview',
          'logo.svg',
          queryParameters: {'scripts': '0'},
        ),
      );
      expect(
        svgNoScripts.header('content-security-policy'),
        ContentSecurityPolicy.standalonePreview(allowScripts: false)
            .headerValue,
      );
      final svgScripts = await httpRequest(
        server.mountUri(
          'preview',
          'logo.svg',
          queryParameters: {'scripts': '1'},
        ),
      );
      expect(
        svgScripts.header('content-security-policy'),
        ContentSecurityPolicy.standalonePreview(allowScripts: true).headerValue,
      );
      final previewCss = await httpRequest(
        server.mountUri('preview', 'style.css'),
      );
      expect(previewCss.header('content-security-policy'), isNull);

      final disabled = ContentSecurityPolicy.standalonePreview(
        allowScripts: false,
      ).headerValue;
      expect(disabled, contains("default-src 'none'"));
      expect(disabled, contains("script-src 'none'"));
      expect(disabled, contains("connect-src 'none'"));
      expect(disabled, contains("frame-src 'none'"));
      final enabled = ContentSecurityPolicy.standalonePreview(
        allowScripts: true,
      ).headerValue;
      expect(
        enabled,
        contains(
          "script-src 'self' 'unsafe-inline' 'unsafe-eval' blob:",
        ),
      );
      expect(enabled, contains('connect-src \'self\''));
      expect(enabled, contains("frame-src 'none'"));
    });
  });
}

String _token(OfflineContentServer server) =>
    Uri.parse(server.origin).pathSegments[1];
