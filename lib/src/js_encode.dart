import 'dart:convert';

/// Encodes [value] as JSON that is safe to embed inside a JavaScript source
/// file or a `runJavaScript` snippet.
///
/// Escapes `<`, `>`, `&` (so the output cannot close an inline `<script>`
/// block) and the JavaScript line separators U+2028/U+2029.
String encodeJsLiteral(Object? value) {
  return jsonEncode(value)
      .replaceAll('<', r'\u003c')
      .replaceAll('>', r'\u003e')
      .replaceAll('&', r'\u0026')
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
}

/// Converts a decoded JSON value into a `Map<String, Object?>` when possible.
Map<String, Object?>? asJsonObject(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is Map) {
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) return null;
      result[key] = entry.value;
    }
    return result;
  }
  return null;
}

/// Extracts a list of strings, dropping non-string entries.
List<String> asStringList(Object? value) {
  if (value is! List) return const [];
  return [
    for (final item in value)
      if (item is String) item,
  ];
}
