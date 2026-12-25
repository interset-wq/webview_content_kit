import 'dart:async';
import 'dart:convert';

import 'csp.dart';

/// Opens a byte range `[start, start + length)` for a streaming response.
typedef OfflineStreamFactory = FutureOr<Stream<List<int>>> Function(
    int start, int length);

/// A response returned by a raw route handler.
///
/// The server owns security-relevant response headers (content type, length,
/// cache control, CSP, validators, range headers and
/// `X-Content-Type-Options`). Values supplied through [headers] are filtered
/// and cannot override those server-owned headers.
class OfflineResponse {
  OfflineResponse.bytes(
    List<int> bytes, {
    int statusCode = 200,
    String? contentType,
    Map<String, String> headers = const {},
    String? cacheControl,
    String? etag,
    DateTime? lastModified,
    bool supportsRanges = true,
    ContentSecurityPolicy? contentSecurityPolicy,
  }) : this._(
          statusCode: statusCode,
          contentType: contentType,
          headers: headers,
          cacheControl: cacheControl,
          etag: etag,
          lastModified: lastModified,
          supportsRanges: supportsRanges,
          contentSecurityPolicy: contentSecurityPolicy,
          bodyBytes: bytes,
          contentLength: bytes.length,
          streamFactory: null,
        );

  factory OfflineResponse.text(
    String text, {
    int statusCode = 200,
    String contentType = 'text/plain; charset=utf-8',
    Map<String, String> headers = const {},
    String? cacheControl,
    String? etag,
    DateTime? lastModified,
    bool supportsRanges = true,
    ContentSecurityPolicy? contentSecurityPolicy,
  }) =>
      OfflineResponse.bytes(
        utf8.encode(text),
        statusCode: statusCode,
        contentType: contentType,
        headers: headers,
        cacheControl: cacheControl,
        etag: etag,
        lastModified: lastModified,
        supportsRanges: supportsRanges,
        contentSecurityPolicy: contentSecurityPolicy,
      );

  factory OfflineResponse.json(
    Object? data, {
    int statusCode = 200,
    String contentType = 'application/json; charset=utf-8',
    Map<String, String> headers = const {},
    String? cacheControl,
    String? etag,
    DateTime? lastModified,
    bool supportsRanges = true,
    ContentSecurityPolicy? contentSecurityPolicy,
  }) =>
      OfflineResponse.bytes(
        utf8.encode(jsonEncode(data)),
        statusCode: statusCode,
        contentType: contentType,
        headers: headers,
        cacheControl: cacheControl,
        etag: etag,
        lastModified: lastModified,
        supportsRanges: supportsRanges,
        contentSecurityPolicy: contentSecurityPolicy,
      );

  /// A lazily opened response body.
  ///
  /// [contentLength] is the total number of bytes in the full body. [open] is
  /// only invoked when a body needs to be sent: `HEAD`, `304` and `416`
  /// responses and failures before the body phase never call it. When
  /// [supportsRanges] is true, [open] receives the requested slice as
  /// `(start, length)`; otherwise the full body is opened as `(0, total)`.
  OfflineResponse.stream({
    required int contentLength,
    required OfflineStreamFactory open,
    int statusCode = 200,
    String? contentType,
    Map<String, String> headers = const {},
    String? cacheControl,
    String? etag,
    DateTime? lastModified,
    bool supportsRanges = false,
    ContentSecurityPolicy? contentSecurityPolicy,
  }) : this._(
          statusCode: statusCode,
          contentType: contentType,
          headers: headers,
          cacheControl: cacheControl,
          etag: etag,
          lastModified: lastModified,
          supportsRanges: supportsRanges,
          contentSecurityPolicy: contentSecurityPolicy,
          bodyBytes: null,
          contentLength: contentLength,
          streamFactory: open,
        );

  OfflineResponse._({
    required this.statusCode,
    required this.contentType,
    required Map<String, String> headers,
    required this.cacheControl,
    required this.etag,
    required this.lastModified,
    required this.supportsRanges,
    required this.contentSecurityPolicy,
    required this.bodyBytes,
    required this.contentLength,
    required this.streamFactory,
  }) : headers = Map.unmodifiable(headers) {
    if (contentLength < 0) {
      throw ArgumentError.value(
        contentLength,
        'contentLength',
        'Must be non-negative',
      );
    }
    if ((bodyBytes == null) == (streamFactory == null)) {
      throw StateError(
        'OfflineResponse requires either bytes or a stream factory',
      );
    }
  }

  /// HTTP status code. Range requests and automatic 304 responses only apply
  /// to `200` responses.
  final int statusCode;

  /// Explicit content type. When omitted the server infers it from the route
  /// path extension.
  final String? contentType;

  /// Additional response headers subject to server-side filtering.
  final Map<String, String> headers;

  /// Overrides the server default `Cache-Control` value.
  final String? cacheControl;

  /// Explicit entity tag for conditional requests.
  final String? etag;

  /// Explicit modification time for `If-Modified-Since`.
  final DateTime? lastModified;

  /// Whether this response supports single-range requests when status is 200.
  final bool supportsRanges;

  /// Explicit CSP header value for this response.
  final ContentSecurityPolicy? contentSecurityPolicy;

  /// In-memory body bytes, or `null` for streaming responses.
  final List<int>? bodyBytes;

  /// Total body length in bytes.
  final int contentLength;

  /// Lazy body opener for streaming responses.
  final OfflineStreamFactory? streamFactory;

  bool get isStreaming => streamFactory != null;
}
