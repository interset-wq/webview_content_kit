import 'js_encode.dart';
import 'path_utils.dart';

/// A same-origin JavaScript file that assigns JSON data to globals.
///
/// This keeps CSP strict (`script-src 'self'`) while still passing localized
/// labels, feature flags or startup configuration into the page.
class ConfigScript {
  ConfigScript({
    required this.path,
    required Map<String, Object?> globals,
  }) : globals = Map.unmodifiable(globals) {
    if (splitContentPath(path) == null) {
      throw ArgumentError.value(
        path,
        'path',
        'Must be a normalized relative path without empty, "." or ".." segments',
      );
    }
    for (final name in globals.keys) {
      if (name.isEmpty) {
        throw ArgumentError.value(name, 'globals', 'Global name is empty');
      }
    }
  }

  /// Path below `/t/<token>/config/` (for example `ui.js`).
  final String path;

  /// Values assigned to `window[name]` after JSON encoding.
  final Map<String, Object?> globals;

  /// Renders the script. Values are escaped so they cannot break out of a
  /// string literal or an inline script context.
  String render() {
    final buffer = StringBuffer();
    for (final entry in globals.entries) {
      final name = encodeJsLiteral(entry.key);
      final value = encodeJsLiteral(entry.value);
      buffer.writeln('window[$name] = $value;');
    }
    return buffer.toString();
  }
}
