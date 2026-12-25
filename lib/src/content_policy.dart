import 'content_source.dart';
import 'csp.dart';
import 'offline_types.dart';
import 'path_utils.dart';

/// Resolves the HTML/SVG Content-Security-Policy for a mounted response.
///
/// The returned value takes precedence over the mount policy and server
/// default. Returning `null` falls back to [ContentPolicy.contentSecurityPolicy]
/// and then the server-level policy; a mount cannot disable CSP entirely.
typedef ContentSecurityPolicyResolver = ContentSecurityPolicy? Function(
  OfflineRequest request,
  String path,
  String contentType,
);

/// Normalizes a mount prefix such as `/repo/` or `repo/details` to `repo` or
/// `repo/details`.
String normalizeMountPrefix(String prefix) {
  final trimmed = prefix.replaceAll(RegExp(r'^/+|/+$'), '');
  final parts = splitContentPath(trimmed);
  if (parts == null) {
    throw ArgumentError.value(
      prefix,
      'prefix',
      'Mount prefix must be a normalized relative path',
    );
  }
  return parts.join('/');
}

/// Content policy applied to a mounted [ContentSource].
class ContentPolicy {
  const ContentPolicy({
    this.allowedExtensions,
    this.allowedMimeTypes,
    this.headers = const {},
    this.cacheControl,
    this.contentSecurityPolicy,
    this.resolveContentSecurityPolicy,
    this.rejectHiddenPaths = false,
    this.applyCspToSvg = false,
  });

  /// Optional extension allowlist such as `{'.png', '.jpg', '.mp4'}`.
  ///
  /// Entries are case-insensitive and may omit the leading dot. Requests
  /// whose path has no extension or an extension outside the list get `403`.
  final Set<String>? allowedExtensions;

  /// Optional MIME type allowlist such as `{'image/png', 'text/html'}`.
  ///
  /// Comparison uses the media type without parameters, case-insensitively.
  final Set<String>? allowedMimeTypes;

  /// Extra response headers for every response from this mount.
  ///
  /// Server-owned headers always win; malformed names/values are ignored.
  final Map<String, String> headers;

  /// Overrides the server `Cache-Control` value for this mount.
  final String? cacheControl;

  /// CSP applied to HTML responses from this mount (and SVG when
  /// [applyCspToSvg] is true). Falls back to the server-level policy.
  final ContentSecurityPolicy? contentSecurityPolicy;

  /// Dynamic CSP resolver for HTML (and SVG when [applyCspToSvg] is true).
  final ContentSecurityPolicyResolver? resolveContentSecurityPolicy;

  /// Rejects path segments starting with `.` (`403`) to hide dotfiles.
  final bool rejectHiddenPaths;

  /// Applies CSP to `image/svg+xml` responses as well as HTML.
  final bool applyCspToSvg;

  ContentPolicy _normalized() {
    Set<String>? normalizeExtensions(Set<String>? values) {
      if (values == null) return null;
      final result = <String>{};
      for (final raw in values) {
        final value = raw.trim().toLowerCase();
        if (value.isEmpty) {
          throw ArgumentError.value(
              raw, 'allowedExtensions', 'Empty extension');
        }
        result.add(value.startsWith('.') ? value : '.$value');
      }
      return Set.unmodifiable(result);
    }

    Set<String>? normalizeMimeTypes(Set<String>? values) {
      if (values == null) return null;
      final result = <String>{};
      for (final raw in values) {
        final value = raw.split(';').first.trim().toLowerCase();
        if (value.isEmpty || !value.contains('/')) {
          throw ArgumentError.value(
            raw,
            'allowedMimeTypes',
            'Expected a MIME type such as image/png',
          );
        }
        result.add(value);
      }
      return Set.unmodifiable(result);
    }

    return ContentPolicy(
      allowedExtensions: normalizeExtensions(allowedExtensions),
      allowedMimeTypes: normalizeMimeTypes(allowedMimeTypes),
      headers: Map.unmodifiable(headers),
      cacheControl: cacheControl,
      contentSecurityPolicy: contentSecurityPolicy,
      resolveContentSecurityPolicy: resolveContentSecurityPolicy,
      rejectHiddenPaths: rejectHiddenPaths,
      applyCspToSvg: applyCspToSvg,
    );
  }
}

/// Maps a URL prefix below `/t/<token>/` to a [ContentSource].
///
/// Mounts are matched by path segments using the longest matching prefix, so
/// `repo/docs` wins over `repo` for `/repo/docs/file.png`. Requests that do not
/// match any mount return `404`.
class ContentMount {
  ContentMount({
    required String prefix,
    required this.source,
    ContentPolicy policy = const ContentPolicy(),
  })  : prefix = normalizeMountPrefix(prefix),
        segments = List.unmodifiable(normalizeMountPrefix(prefix).split('/')),
        policy = policy._normalized();

  /// Normalized prefix, for example `repo` or `reader/assets`.
  final String prefix;

  /// Prefix split into validated path segments.
  final List<String> segments;

  /// Backing content source.
  final ContentSource source;

  /// Normalized content policy.
  final ContentPolicy policy;
}
