/// Returns whether [segment] is a single safe relative path segment.
bool isValidPathSegment(String segment) {
  if (segment.isEmpty || segment == '.' || segment == '..') return false;
  if (segment.contains('/') ||
      segment.contains('\\') ||
      segment.contains('\x00')) {
    return false;
  }
  return true;
}

/// Splits a normalized relative path such as `notes/readme.md`.
///
/// Returns `null` for absolute paths, trailing slashes, empty segments and
/// traversal segments.
List<String>? splitContentPath(String path) {
  if (path.isEmpty || path.startsWith('/') || path.endsWith('/')) return null;
  final parts = path.split('/');
  for (final part in parts) {
    if (!isValidPathSegment(part)) return null;
  }
  return parts;
}
