import 'dart:async';
import 'dart:io';

import 'offline_response.dart';

/// Request context passed to JSON and raw route handlers.
class OfflineRequest {
  OfflineRequest({
    required this.method,
    required this.uri,
    required this.headers,
    this.routeName,
    this.routeTail = '',
  });

  /// HTTP method (`GET` or `HEAD`).
  final String method;

  /// Full loopback request URI.
  final Uri uri;

  /// Request headers.
  final HttpHeaders headers;

  /// Matched raw route name for requests handled under `/routes/`.
  ///
  /// `null` for non-route requests (mounts, config scripts, JSON routes).
  final String? routeName;

  /// Remaining normalized relative path after [routeName] for a matched raw
  /// route, or an empty string when the route was matched exactly.
  final String routeTail;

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
