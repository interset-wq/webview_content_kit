import 'dart:io';

import 'package:webview_content_kit/webview_content_kit.dart';

Future<void> main(List<String> args) async {
  final root = args.isNotEmpty ? args.first : 'example/site';
  final server = await OfflineContentServer.start(
    source: DirectoryContentSource(root),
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
    contentSecurityPolicy: ContentSecurityPolicy.offlineDefault(),
  );
  stdout.writeln('Serving ${server.origin}');
  stdout.writeln('Open ${server.documentUri()}');
  await for (final _ in ProcessSignal.sigint.watch()) {
    await server.close();
    return;
  }
}
