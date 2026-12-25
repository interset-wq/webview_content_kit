/// Immutable Content-Security-Policy directive set.
class ContentSecurityPolicy {
  const ContentSecurityPolicy(this.directives);

  /// Policy suitable for a locally served offline document site.
  ///
  /// Scripts and XHR/fetch are same-origin only, inline styles are allowed for
  /// rendered HTML, and remote media can be enabled for badges/audio/video.
  factory ContentSecurityPolicy.offlineDefault({
    bool allowRemoteMedia = true,
  }) =>
      ContentSecurityPolicy({
        'default-src': const ["'self'"],
        'script-src': const ["'self'"],
        'style-src': const ["'self'", "'unsafe-inline'"],
        'img-src': const ["'self'", 'data:'],
        'media-src': allowRemoteMedia
            ? const ["'self'", 'http:', 'https:']
            : const ["'self'"],
        'font-src': const ["'self'", 'data:'],
        'connect-src': const ["'self'"],
        'frame-src': const ["'none'"],
        'object-src': const ["'none'"],
        'base-uri': const ["'none'"],
        'form-action': const ["'none'"],
      });

  /// Strict policy for a standalone HTML/SVG preview.
  ///
  /// Scripts and network access are disabled by default. Pass
  /// [allowScripts] to explicitly allow same-origin/inline script execution
  /// for one document, matching the script toggle used by preview UIs.
  factory ContentSecurityPolicy.standalonePreview({
    required bool allowScripts,
  }) {
    if (allowScripts) {
      return ContentSecurityPolicy({
        'default-src': const ["'self'", 'data:', 'blob:'],
        'script-src': const [
          "'self'",
          "'unsafe-inline'",
          "'unsafe-eval'",
          'blob:'
        ],
        'style-src': const ["'self'", "'unsafe-inline'", 'blob:'],
        'img-src': const ["'self'", 'data:', 'blob:'],
        'media-src': const ["'self'", 'data:', 'blob:'],
        'font-src': const ["'self'", 'data:'],
        'connect-src': const ["'self'"],
        'frame-src': const ["'none'"],
        'object-src': const ["'none'"],
        'base-uri': const ["'self'"],
        'form-action': const ["'none'"],
      });
    }
    return ContentSecurityPolicy({
      'default-src': const ["'none'"],
      'script-src': const ["'none'"],
      'style-src': const ["'self'", "'unsafe-inline'"],
      'img-src': const ["'self'", 'data:', 'blob:'],
      'media-src': const ["'self'", 'data:', 'blob:'],
      'font-src': const ["'self'", 'data:'],
      'connect-src': const ["'none'"],
      'frame-src': const ["'none'"],
      'object-src': const ["'none'"],
      'base-uri': const ["'none'"],
      'form-action': const ["'none'"],
    });
  }

  /// Directive name to source list, preserving insertion order.
  final Map<String, List<String>> directives;

  /// Value for the `Content-Security-Policy` response header.
  String get headerValue => directives.entries
      .map(
        (entry) => entry.value.isEmpty
            ? entry.key
            : '${entry.key} ${entry.value.join(' ')}',
      )
      .join('; ');

  @override
  String toString() => headerValue;
}
