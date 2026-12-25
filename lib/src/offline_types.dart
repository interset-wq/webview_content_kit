import 'dart:async';
import 'dart:io';

import 'offline_response.dart';

/// Request context passed to JSON and raw route handlers.
class OfflineRequest {
  OfflineRequest({
    required this.method,
    required this.uri,
    required this.headers,
  });

  /// HTTP method (`GET` or `HEAD`).
  final String method;

  /// Full loopback request URI.
  final Uri uri;

  /// Request headers.
  final HttpHeaders headers;

  Map<String, String> get queryParameters => uri.queryParameters;

  String? query(String name) => uri.queryParameters[name];

  String? header(String name) => headers.value(name);
}

/// Handler for a JSON route mounted under `/t/<token>/api/`.
typedef OfflineJsonHandler = FutureOr<Object?> Function(OfflineRequest request);

/// Handler for a raw response route mounted under `/t/<token>/routes/`.
typedef OfflineRouteHandler = FutureOr<OfflineResponse> Function(
  OfflineRequest request,
);

/// Thrown by a route handler to return a plain-text HTTP error.
class OfflineHttpException implements Exception {
  const OfflineHttpException(
    this.statusCode,
    this.message, {
    this.headers = const {},
  });

  final int statusCode;
  final String message;
  final Map<String, String> headers;

  @override
  String toString() => 'OfflineHttpException($statusCode): $message';
}
