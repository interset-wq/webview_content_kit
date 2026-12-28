import 'dart:io';

import 'package:test/test.dart';
import 'package:webview_content_kit/webview_content_kit.dart';

void main() {
  test('exported runtime script matches runtime/webview-content-kit.js', () {
    final source = File('runtime/webview-content-kit.js').readAsStringSync();
    expect(webViewContentKitRuntime, source);
    expect(webViewContentKitRuntime, contains("VERSION = '0.4.1'"));
    expect(
      webViewContentKitRuntime,
      isNot(contains('https://cdn')),
    );
  });
}
