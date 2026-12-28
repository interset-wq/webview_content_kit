import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

void main() {
  test('published runtime constant runs in Node without source checkout',
      () async {
    final temp = Directory.systemTemp.createTempSync('webview-kit-example-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final runtimeFile = File('${temp.path}/webview-content-kit.js')
      ..writeAsStringSync(webViewContentKitRuntime);
    final runner = File('${temp.path}/check.cjs')..writeAsStringSync(r'''
const Kit = require(process.argv[2]);
if (typeof Kit.createRuntime !== 'function') {
  throw new Error('createRuntime missing');
}
if (Kit.VERSION !== process.argv[3]) {
  throw new Error('version mismatch: ' + Kit.VERSION);
}
const sent = [];
const runtime = Kit.createRuntime({ send: (message) => sent.push(message) });
const ready = runtime.start();
const hello = JSON.parse(sent[0]);
if (hello.kind !== 'hello' || hello.protocolMin < 1) {
  throw new Error('unexpected hello');
}
runtime.handleMessage(JSON.stringify({
  kind: 'welcome',
  v: 1,
  protocol: 1,
  host: 'example-host',
  capabilities: ['cancel'],
}));
ready.then((session) => {
  if (session.protocol !== 1) throw new Error('handshake failed');
  runtime.dispose();
  console.log('node-runtime-ok');
}).catch((error) => {
  console.error(error);
  process.exit(1);
});
''');
    final result = await Process.run(
      'node',
      [
        runner.path,
        runtimeFile.path,
        RegExp(r"var VERSION = '([^']+)'")
            .firstMatch(webViewContentKitRuntime)!
            .group(1)!,
      ],
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout, contains('node-runtime-ok'));
  });

  test('runtime constant is valid JSON-free strict-mode JavaScript', () {
    expect(webViewContentKitRuntime, contains("'use strict'"));
    expect(jsonEncode(webViewContentKitRuntime.length), isNotEmpty);
    expect(webViewContentKitRuntime, isNot(contains('http://')));
    expect(webViewContentKitRuntime, isNot(contains('https://')));
  });
}
