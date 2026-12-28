import 'dart:io';

/// Regenerates lib/src/runtime_script.dart from runtime/webview-content-kit.js.
void main() {
  final root = Directory.current.path;
  final runtime =
      File('$root/runtime/webview-content-kit.js').readAsStringSync();
  if (runtime.contains("'''")) {
    throw StateError('runtime script contains three single quotes');
  }
  final output = '// GENERATED FILE - DO NOT EDIT.\n'
      '// Run `dart run tool/generate_runtime.dart` after editing\n'
      '// runtime/webview-content-kit.js.\n'
      '\n'
      "const String webViewContentKitRuntime = r'''$runtime''';";
  File('$root/lib/src/runtime_script.dart').writeAsStringSync(output);
  stdout
      .writeln('Wrote lib/src/runtime_script.dart (${runtime.length} chars).');
}
