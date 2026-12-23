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
        'frame-src': const ['none'],
        'object-src': const ['none'],
        'base-uri': const ['none'],
        'form-action': const ['none'],
      });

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
