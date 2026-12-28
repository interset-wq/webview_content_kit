import 'dart:io';

import 'package:webview_content_kit/webview_content_kit.dart';

Future<void> main(List<String> args) async {
  final root = args.isNotEmpty ? args.first : 'example/site';
  final server = await OfflineContentServer.start(
    mounts: [
      ContentMount(
        prefix: 'site',
        source: DirectoryContentSource(root),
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
        globals: {
          'APP_LANG': 'en',
          'APP_LABELS': {'close': 'Close', 'retry': 'Retry'},
        },
      ),
    ],
    jsonRoutes: {
      'hello': (request) => {
            'message': 'hello from webview_content_kit',
            'who': request.query('name') ?? 'world',
          },
    },
    routes: {
      'stream': (request) => OfflineResponse.stream(
            contentLength: 12,
            supportsRanges: true,
            contentType: 'text/plain; charset=utf-8',
            open: (start, length) => Stream.value(
              'hello world\n'.substring(start, start + length).codeUnits,
            ),
          ),
    },
    contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
  );
  stdout.writeln('Serving ${server.origin}');
  stdout.writeln('Open ${server.documentUri(mount: 'site')}');
  stdout.writeln('Raw route ${server.routeUri('stream')}');
  await for (final _ in ProcessSignal.sigint.watch()) {
    await server.close();
    return;
  }
}
