import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'config_script.dart';
import 'content_policy.dart';
import 'content_source.dart';
import 'csp.dart';
import 'offline_response.dart';
import 'offline_types.dart';
import 'path_utils.dart';

enum _RangeKind { ignore, unsatisfiable, satisfiable }

class _RangeResult {
  const _RangeResult._(this.kind, [this.start = 0, this.end = 0]);

  const _RangeResult.ignore() : this._(_RangeKind.ignore);

  const _RangeResult.unsatisfiable() : this._(_RangeKind.unsatisfiable);

  const _RangeResult.satisfiable(int start, int end)
      : this._(_RangeKind.satisfiable, start, end);

  final _RangeKind kind;
  final int start;
  final int end;
}

/// Token-guarded loopback HTTP server for offline WebView content.
///
/// URL layout under `http://127.0.0.1:<port>/t/<token>/`:
///
/// - `<mount>/<path>`: static files from a [ContentMount]'s [ContentSource]
///   (the `source` argument is an implicit mount at `assets`);
/// - `config/<path>`: same-origin JavaScript files from [ConfigScript];
/// - `api/<name>`: JSON routes registered in `jsonRoutes`;
/// - `routes/<name>` and `routes/<name>/<path...>`: raw/binary/streaming
///   routes registered in `routes` (prefix subpaths are passed as
///   [OfflineRequest.routeTail]).
///
/// Every request must carry the random path token. The server only binds the
/// IPv4 loopback address and only accepts `GET` and `HEAD`.
class OfflineContentServer {
  OfflineContentServer._(
    this._server,
    this._token,
    this._configs,
    this._jsonRoutes,
    this._routes,
    this._mounts,
    this._contentSecurityPolicy,
    this._cacheControl,
    this._extraMimeTypes,
    this._rejectInvalidRanges,
  );

  final HttpServer _server;
  final String _token;
  final Map<String, ConfigScript> _configs;
  final Map<String, OfflineJsonHandler> _jsonRoutes;
  final Map<String, OfflineRouteHandler> _routes;
  final List<ContentMount> _mounts;
  final ContentSecurityPolicy? _contentSecurityPolicy;
  final String _cacheControl;
  final Map<String, String> _extraMimeTypes;
  final bool _rejectInvalidRanges;

  static const _reservedMountPrefixes = {'config', 'api', 'routes'};
  static const _reservedResponseHeaders = {
    'content-type',
    'content-length',
    'content-encoding',
    'content-range',
    'accept-ranges',
    'etag',
    'last-modified',
    'cache-control',
    'content-security-policy',
    'x-content-type-options',
    'transfer-encoding',
    'connection',
  };
  static final RegExp _headerNamePattern =
      RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

  static Future<OfflineContentServer> start({
    ContentSource? source,
    Iterable<ConfigScript> configs = const [],
    Map<String, OfflineJsonHandler> jsonRoutes = const {},
    String? token,
    ContentSecurityPolicy? contentSecurityPolicy,
    String cacheControl = 'no-store',
    Map<String, String> extraMimeTypes = const {},
    Iterable<ContentMount> mounts = const [],
    Map<String, OfflineRouteHandler> routes = const {},
    bool rejectInvalidRanges = false,
  }) async {
    final resolvedToken = token ?? _randomToken();
    if (!RegExp(r'^[A-Za-z0-9_-]{8,}$').hasMatch(resolvedToken)) {
      throw ArgumentError.value(
        token,
        'token',
        'Must be at least 8 characters of [A-Za-z0-9_-]',
      );
    }
    final configMap = <String, ConfigScript>{};
    for (final config in configs) {
      if (configMap.containsKey(config.path)) {
        throw ArgumentError.value(
          config.path,
          'configs',
          'Duplicate config script path',
        );
      }
      configMap[config.path] = config;
    }
    final routeMap = <String, OfflineJsonHandler>{};
    for (final entry in jsonRoutes.entries) {
      final name = entry.key.replaceAll(RegExp(r'^/+|/+$'), '');
      if (splitContentPath(name) == null) {
        throw ArgumentError.value(
          entry.key,
          'jsonRoutes',
          'Route name must be a non-empty normalized relative path',
        );
      }
      if (routeMap.containsKey(name)) {
        throw ArgumentError.value(
          name,
          'jsonRoutes',
          'Duplicate JSON route',
        );
      }
      routeMap[name] = entry.value;
    }
    final rawRouteMap = <String, OfflineRouteHandler>{};
    for (final entry in routes.entries) {
      final name = entry.key.replaceAll(RegExp(r'^/+|/+$'), '');
      if (splitContentPath(name) == null) {
        throw ArgumentError.value(
          entry.key,
          'routes',
          'Route name must be a non-empty normalized relative path',
        );
      }
      if (rawRouteMap.containsKey(name)) {
        throw ArgumentError.value(name, 'routes', 'Duplicate raw route');
      }
      rawRouteMap[name] = entry.value;
    }
    final mountList = <ContentMount>[];
    final mountPrefixes = <String>{};
    for (final mount in mounts) {
      if (_reservedMountPrefixes.contains(mount.segments.first)) {
        throw ArgumentError.value(
          mount.prefix,
          'mounts',
          'Mount prefix conflicts with a built-in route',
        );
      }
      if (!mountPrefixes.add(mount.prefix)) {
        throw ArgumentError.value(
          mount.prefix,
          'mounts',
          'Duplicate mount prefix',
        );
      }
      mountList.add(mount);
    }
    if (source != null) {
      if (!mountPrefixes.add('assets')) {
        throw ArgumentError.value(
          'assets',
          'mounts',
          'Cannot combine source with an explicit "assets" mount',
        );
      }
      mountList.add(ContentMount(prefix: 'assets', source: source));
    }
    mountList.sort((a, b) => b.segments.length.compareTo(a.segments.length));

    final mimeMap = <String, String>{};
    for (final entry in extraMimeTypes.entries) {
      final extension = entry.key.toLowerCase();
      if (!extension.startsWith('.') || extension.length < 2) {
        throw ArgumentError.value(
          entry.key,
          'extraMimeTypes',
          'Extension keys must start with "."',
        );
      }
      mimeMap[extension] = entry.value;
    }

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final instance = OfflineContentServer._(
      server,
      resolvedToken,
      Map.unmodifiable(configMap),
      Map.unmodifiable(routeMap),
      Map.unmodifiable(rawRouteMap),
      List.unmodifiable(mountList),
      contentSecurityPolicy,
      cacheControl,
      Map.unmodifiable(mimeMap),
      rejectInvalidRanges,
    );
    server.listen(
      instance._handle,
      onError: (Object error) {
        // A cancelled media/image request must not take down the server.
      },
    );
    return instance;
  }

  /// Loopback origin including the secret path token, without trailing slash.
  String get origin =>
      'http://127.0.0.1:${_server.port}/t/${Uri.encodeComponent(_token)}';

  /// Bound loopback port.
  int get port => _server.port;

  /// Builds a URI under the token origin. [path] must be relative, such as
  /// `assets/index.html`, `config/ui.js`, `api/note` or `routes/img`.
  Uri uriFor(String path, {Map<String, String>? queryParameters}) {
    final parts = splitContentPath(path);
    if (parts == null) {
      throw ArgumentError.value(path, 'path', 'Invalid relative path');
    }
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: _server.port,
      pathSegments: ['t', _token, ...parts],
      queryParameters: queryParameters,
    );
  }

  /// Builds a URI for [path] inside a mount prefix.
  Uri mountUri(
    String mount,
    String path, {
    Map<String, String>? queryParameters,
  }) {
    final prefix = normalizeMountPrefix(mount);
    final parts = splitContentPath(path);
    if (parts == null) {
      throw ArgumentError.value(path, 'path', 'Invalid relative path');
    }
    return uriFor('$prefix/${parts.join('/')}',
        queryParameters: queryParameters);
  }

  /// Base URL for a mount including a trailing slash, suitable for resolving
  /// relative references or embedding in JSON responses.
  String mountBaseUrl(String mount) {
    final prefix = normalizeMountPrefix(mount);
    final encoded = prefix.split('/').map(Uri.encodeComponent).join('/');
    return '$origin/$encoded/';
  }

  Uri assetUri(String path, {Map<String, String>? queryParameters}) =>
      uriFor('assets/$path', queryParameters: queryParameters);

  Uri configUri(String path, {Map<String, String>? queryParameters}) =>
      uriFor('config/$path', queryParameters: queryParameters);

  Uri apiUri(String name, {Map<String, String>? queryParameters}) =>
      uriFor('api/$name', queryParameters: queryParameters);

  Uri routeUri(
    String name, {
    String? path,
    Map<String, String>? queryParameters,
  }) {
    final tail = path?.replaceAll(RegExp(r'^/+|/+$'), '') ?? '';
    final base = 'routes/$name';
    return uriFor(
      tail.isEmpty ? base : '$base/$tail',
      queryParameters: queryParameters,
    );
  }

  Uri documentUri({
    String mount = 'assets',
    String path = 'index.html',
    Map<String, String>? queryParameters,
  }) =>
      mountUri(mount, path, queryParameters: queryParameters);

  static String _randomToken() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final method = request.method.toUpperCase();
      if (method != 'GET' && method != 'HEAD') {
        await _plain(
          request,
          405,
          'Method Not Allowed',
          headers: const {'Allow': 'GET, HEAD'},
        );
        return;
      }
      final segments = request.uri.pathSegments;
      if (segments.length < 3 ||
          segments[0] != 't' ||
          !_constantTimeEquals(segments[1], _token)) {
        await _plain(request, 404, 'Not Found');
        return;
      }
      final area = segments[2];
      final parts = segments.sublist(3);
      switch (area) {
        case 'config':
          await _serveConfig(request, method, parts);
        case 'api':
          await _serveApi(request, method, parts);
        case 'routes':
          await _serveRawRoute(request, method, parts);
        default:
          await _serveMount(request, method, segments.sublist(2));
      }
    } on Object {
      // Client disconnects while loading images/media are routine.
      try {
        await request.response.close();
      } on Object {
        // Ignore a response that is already closed.
      }
    }
  }

  bool _validParts(List<String> parts) =>
      parts.isNotEmpty && parts.every(isValidPathSegment);

  ContentMount? _findMount(List<String> pathSegments) {
    for (final mount in _mounts) {
      if (pathSegments.length < mount.segments.length) continue;
      var matches = true;
      for (var i = 0; i < mount.segments.length; i++) {
        if (pathSegments[i] != mount.segments[i]) {
          matches = false;
          break;
        }
      }
      if (matches) return mount;
    }
    return null;
  }

  Future<void> _serveMount(
    HttpRequest request,
    String method,
    List<String> pathSegments,
  ) async {
    final mount = _findMount(pathSegments);
    if (mount == null) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final parts = pathSegments.sublist(mount.segments.length);
    if (!_validParts(parts)) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final policy = mount.policy;
    if (policy.rejectHiddenPaths &&
        parts.any((segment) => segment.startsWith('.'))) {
      await _plain(request, 403, 'Forbidden');
      return;
    }
    final path = parts.join('/');
    final extension = _extensionOf(path);
    final allowedExtensions = policy.allowedExtensions;
    if (allowedExtensions != null &&
        (extension == null || !allowedExtensions.contains(extension))) {
      await _plain(request, 403, 'Forbidden');
      return;
    }
    final source = mount.source;
    if (source is StreamingContentSource) {
      final info = await source.stat(path);
      if (info == null) {
        await _plain(request, 404, 'Not Found');
        return;
      }
      final contentType = info.contentType ??
          lookupMimeType(path, extraMimeTypes: _extraMimeTypes);
      if (!_mimeAllowed(policy, contentType)) {
        await _plain(request, 403, 'Forbidden');
        return;
      }
      await _respondAsset(
        request,
        method,
        total: info.length,
        contentType: contentType,
        extraHeaders: _mergeHeaders(info.headers, policy.headers),
        cacheControl: policy.cacheControl,
        etag: info.etag,
        lastModified: info.lastModified,
        supportsRanges: true,
        contentSecurityPolicy:
            _resolveMountCsp(request, path, contentType, policy),
        writeBody: (response, start, length) async {
          final stream = await source.openRead(
            path,
            start: start,
            end: start + length,
          );
          await response.addStream(stream);
        },
      );
      return;
    }
    final asset = await source.load(path);
    if (asset == null) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final contentType = asset.contentType ??
        lookupMimeType(path, extraMimeTypes: _extraMimeTypes);
    if (!_mimeAllowed(policy, contentType)) {
      await _plain(request, 403, 'Forbidden');
      return;
    }
    await _respondAsset(
      request,
      method,
      total: asset.bytes.length,
      contentType: contentType,
      extraHeaders: _mergeHeaders(asset.headers, policy.headers),
      cacheControl: policy.cacheControl,
      etag: asset.etag ?? _contentEtag(asset.bytes),
      lastModified: asset.lastModified,
      supportsRanges: true,
      contentSecurityPolicy:
          _resolveMountCsp(request, path, contentType, policy),
      writeBody: (response, start, length) async {
        if (start == 0 && length == asset.bytes.length) {
          response.add(asset.bytes);
        } else {
          response.add(asset.bytes.sublist(start, start + length));
        }
      },
    );
  }

  String? _extensionOf(String path) {
    final slash = path.lastIndexOf('/');
    final dot = path.lastIndexOf('.');
    if (dot <= slash + 1 || dot == path.length - 1) return null;
    return path.substring(dot).toLowerCase();
  }

  String _baseMimeType(String contentType) =>
      contentType.split(';').first.trim().toLowerCase();

  bool _mimeAllowed(ContentPolicy policy, String contentType) {
    final allowed = policy.allowedMimeTypes;
    if (allowed == null) return true;
    return allowed.contains(_baseMimeType(contentType));
  }

  Map<String, String> _mergeHeaders(
    Map<String, String> sourceHeaders,
    Map<String, String> mountHeaders,
  ) {
    if (mountHeaders.isEmpty) return sourceHeaders;
    return {...sourceHeaders, ...mountHeaders};
  }

  ContentSecurityPolicy? _resolveMountCsp(
    HttpRequest request,
    String path,
    String contentType,
    ContentPolicy policy,
  ) {
    final baseMime = _baseMimeType(contentType);
    final isHtml = baseMime == 'text/html';
    final isSvg = baseMime == 'image/svg+xml';
    if (!isHtml && !(policy.applyCspToSvg && isSvg)) return null;
    return policy.resolveContentSecurityPolicy?.call(
          OfflineRequest(
            method: request.method.toUpperCase(),
            uri: request.uri,
            headers: request.headers,
          ),
          path,
          contentType,
        ) ??
        policy.contentSecurityPolicy ??
        _contentSecurityPolicy;
  }

  Future<void> _serveConfig(
    HttpRequest request,
    String method,
    List<String> parts,
  ) async {
    if (!_validParts(parts)) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final script = _configs[parts.join('/')];
    if (script == null) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    await _bytes(
      request,
      method,
      utf8.encode(script.render()),
      contentType: 'text/javascript; charset=utf-8',
      cacheControl: 'no-store',
    );
  }

  Future<void> _serveApi(
    HttpRequest request,
    String method,
    List<String> parts,
  ) async {
    if (!_validParts(parts)) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final handler = _jsonRoutes[parts.join('/')];
    if (handler == null) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final context = OfflineRequest(
      method: method,
      uri: request.uri,
      headers: request.headers,
    );
    final Object? result;
    try {
      result = await handler(context);
    } on OfflineHttpException catch (error) {
      await _plain(
        request,
        error.statusCode,
        error.message,
        headers: error.headers,
      );
      return;
    } on Object {
      await _plain(request, 500, 'Internal Server Error');
      return;
    }
    final List<int> bytes;
    try {
      bytes = utf8.encode(jsonEncode(result));
    } on Object {
      await _plain(request, 500, 'Internal Server Error');
      return;
    }
    await _bytes(
      request,
      method,
      bytes,
      contentType: 'application/json; charset=utf-8',
      cacheControl: 'no-store',
    );
  }

  ({String name, OfflineRouteHandler handler, String tail})? _findRawRoute(
    List<String> parts,
  ) {
    final exactName = parts.join('/');
    final exact = _routes[exactName];
    if (exact != null) {
      return (name: exactName, handler: exact, tail: '');
    }

    String? bestName;
    OfflineRouteHandler? bestHandler;
    var bestLength = -1;
    for (final entry in _routes.entries) {
      final nameParts = entry.key.split('/');
      if (nameParts.length >= parts.length) continue;
      var matches = true;
      for (var i = 0; i < nameParts.length; i++) {
        if (parts[i] != nameParts[i]) {
          matches = false;
          break;
        }
      }
      if (!matches) continue;
      if (nameParts.length > bestLength) {
        bestName = entry.key;
        bestHandler = entry.value;
        bestLength = nameParts.length;
      }
    }
    if (bestName == null || bestHandler == null) return null;
    return (
      name: bestName,
      handler: bestHandler,
      tail: parts.sublist(bestLength).join('/'),
    );
  }

  Future<void> _serveRawRoute(
    HttpRequest request,
    String method,
    List<String> parts,
  ) async {
    if (!_validParts(parts)) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final match = _findRawRoute(parts);
    if (match == null) {
      await _plain(request, 404, 'Not Found');
      return;
    }
    final handler = match.handler;
    final context = OfflineRequest(
      method: method,
      uri: request.uri,
      headers: request.headers,
      routeName: match.name,
      routeTail: match.tail,
    );
    final OfflineResponse response;
    try {
      response = await handler(context);
    } on OfflineHttpException catch (error) {
      await _plain(
        request,
        error.statusCode,
        error.message,
        headers: error.headers,
      );
      return;
    } on Object {
      await _plain(request, 500, 'Internal Server Error');
      return;
    }
    final contentType = response.contentType ??
        lookupMimeType(request.uri.path, extraMimeTypes: _extraMimeTypes);
    final baseMime = _baseMimeType(contentType);
    final csp = response.contentSecurityPolicy ??
        (baseMime == 'text/html' ? _contentSecurityPolicy : null);
    final isSuccess = response.statusCode == 200;
    final supportsRanges = response.supportsRanges && isSuccess;
    final bodyBytes = response.bodyBytes;
    final etag = response.etag ??
        (supportsRanges && bodyBytes != null ? _contentEtag(bodyBytes) : null);
    await _respondAsset(
      request,
      method,
      statusCode: response.statusCode,
      total: response.contentLength,
      contentType: contentType,
      extraHeaders: response.headers,
      cacheControl: response.cacheControl,
      contentSecurityPolicy: csp,
      etag: etag,
      lastModified: response.lastModified,
      supportsRanges: supportsRanges,
      writeBody: (httpResponse, start, length) async {
        if (response.isStreaming) {
          final stream = await response.streamFactory!(start, length);
          await httpResponse.addStream(stream);
        } else {
          final bytes = bodyBytes!;
          if (start == 0 && length == bytes.length) {
            httpResponse.add(bytes);
          } else {
            httpResponse.add(bytes.sublist(start, start + length));
          }
        }
      },
    );
  }

  Future<void> _bytes(
    HttpRequest request,
    String method,
    List<int> bytes, {
    required String contentType,
    Map<String, String> extraHeaders = const {},
    String? cacheControl,
    String? etag,
    DateTime? lastModified,
    bool supportsRanges = false,
  }) async {
    await _respondAsset(
      request,
      method,
      total: bytes.length,
      contentType: contentType,
      extraHeaders: extraHeaders,
      cacheControl: cacheControl,
      etag: etag ?? (supportsRanges ? _contentEtag(bytes) : null),
      lastModified: lastModified,
      supportsRanges: supportsRanges,
      writeBody: (response, start, length) async {
        if (start == 0 && length == bytes.length) {
          response.add(bytes);
        } else {
          response.add(bytes.sublist(start, start + length));
        }
      },
    );
  }

  Future<void> _respondAsset(
    HttpRequest request,
    String method, {
    required int total,
    required String contentType,
    required Map<String, String> extraHeaders,
    required String? etag,
    required DateTime? lastModified,
    required bool supportsRanges,
    required Future<void> Function(HttpResponse response, int start, int length)
        writeBody,
    int statusCode = 200,
    ContentSecurityPolicy? contentSecurityPolicy,
    String? cacheControl,
  }) async {
    final response = request.response;
    final modifiedUtc = lastModified?.toUtc();
    final lastModifiedHeader =
        modifiedUtc == null ? null : HttpDate.format(modifiedUtc);
    response.statusCode = statusCode;
    _applySafeHeaders(response.headers, extraHeaders);
    ContentType parsed;
    try {
      parsed = ContentType.parse(contentType);
    } on FormatException {
      parsed = ContentType.binary;
    }
    response.headers.contentType = parsed;
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set(
      HttpHeaders.cacheControlHeader,
      cacheControl ?? _cacheControl,
    );
    if (contentSecurityPolicy != null) {
      response.headers.set(
        'Content-Security-Policy',
        contentSecurityPolicy.headerValue,
      );
    }
    if (etag != null) response.headers.set('ETag', etag);
    if (lastModifiedHeader != null) {
      response.headers.set('Last-Modified', lastModifiedHeader);
    }
    final rangesActive = supportsRanges && statusCode == 200;
    if (rangesActive) response.headers.set('Accept-Ranges', 'bytes');

    if (statusCode == 200 && _isNotModified(request, etag, modifiedUtc)) {
      response.statusCode = HttpStatus.notModified;
      await response.close();
      return;
    }

    var start = 0;
    var end = total - 1;
    if (rangesActive) {
      final rangeHeader = request.headers.value('range');
      if (rangeHeader != null) {
        final parsedRange = _parseRange(rangeHeader, total);
        switch (parsedRange.kind) {
          case _RangeKind.ignore:
            if (!_rejectInvalidRanges) break;
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            response.headers.set('Content-Range', 'bytes */$total');
            response.headers.contentType = ContentType(
              'text',
              'plain',
              charset: 'utf-8',
            );
            final message = utf8.encode('Range Not Satisfiable');
            response.contentLength = message.length;
            if (method != 'HEAD') response.add(message);
            await response.close();
            return;
          case _RangeKind.unsatisfiable:
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            response.headers.set('Content-Range', 'bytes */$total');
            response.headers.contentType = ContentType(
              'text',
              'plain',
              charset: 'utf-8',
            );
            final message = utf8.encode('Range Not Satisfiable');
            response.contentLength = message.length;
            if (method != 'HEAD') response.add(message);
            await response.close();
            return;
          case _RangeKind.satisfiable:
            start = parsedRange.start;
            end = parsedRange.end;
            response.statusCode = HttpStatus.partialContent;
            response.headers.set('Content-Range', 'bytes $start-$end/$total');
        }
      }
    }
    final length = total == 0 ? 0 : end - start + 1;
    response.contentLength = length;
    if (method != 'HEAD' && length > 0) {
      await writeBody(response, start, length);
    }
    await response.close();
  }

  void _applySafeHeaders(
    HttpHeaders target,
    Map<String, String> headers,
  ) {
    for (final entry in headers.entries) {
      final name = entry.key;
      final value = entry.value;
      if (!_headerNamePattern.hasMatch(name)) continue;
      if (_reservedResponseHeaders.contains(name.toLowerCase())) continue;
      if (value.contains('\r') ||
          value.contains('\n') ||
          value.contains('\x00')) {
        continue;
      }
      target.set(name, value);
    }
  }

  bool _isNotModified(
    HttpRequest request,
    String? etag,
    DateTime? lastModified,
  ) {
    final ifNoneMatch = request.headers.value('if-none-match');
    if (ifNoneMatch != null) {
      if (etag == null) return false;
      return _etagListMatches(ifNoneMatch, etag);
    }
    final rawSince = request.headers.value('if-modified-since');
    if (rawSince == null || lastModified == null) return false;
    final DateTime since;
    try {
      since = HttpDate.parse(rawSince);
    } on Object {
      return false;
    }
    final modified = DateTime.utc(
      lastModified.year,
      lastModified.month,
      lastModified.day,
      lastModified.hour,
      lastModified.minute,
      lastModified.second,
    );
    final sinceUtc = since.toUtc();
    final sinceSeconds = DateTime.utc(
      sinceUtc.year,
      sinceUtc.month,
      sinceUtc.day,
      sinceUtc.hour,
      sinceUtc.minute,
      sinceUtc.second,
    );
    return !modified.isAfter(sinceSeconds);
  }

  static bool _etagListMatches(String header, String current) {
    final currentOpaque = _stripWeak(current.trim());
    if (currentOpaque.isEmpty) return false;
    for (final candidate in header.split(',')) {
      final trimmed = candidate.trim();
      if (trimmed == '*') return true;
      if (_stripWeak(trimmed) == currentOpaque) return true;
    }
    return false;
  }

  static String _stripWeak(String tag) =>
      tag.startsWith('W/') || tag.startsWith('w/') ? tag.substring(2) : tag;

  static String _contentEtag(List<int> bytes) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (final byte in bytes) {
      h1 = ((h1 ^ byte) * 0x01000193) & 0xffffffff;
      h2 = ((h2 + byte) * 0x85ebca6b) & 0xffffffff;
    }
    String hex(int value) => value.toRadixString(16).padLeft(8, '0');
    return '"${bytes.length.toRadixString(16)}-${hex(h1)}${hex(h2)}"';
  }

  static _RangeResult _parseRange(String header, int total) {
    final trimmed = header.trim();
    if (trimmed.contains(',')) return const _RangeResult.ignore();
    if (!trimmed.toLowerCase().startsWith('bytes=')) {
      return const _RangeResult.ignore();
    }
    final spec = trimmed.substring(6).trim();
    final match = RegExp(r'^(\d*)-(\d*)$').firstMatch(spec);
    if (match == null) return const _RangeResult.ignore();
    final startRaw = match.group(1)!;
    final endRaw = match.group(2)!;
    if (startRaw.isEmpty && endRaw.isEmpty) {
      return const _RangeResult.ignore();
    }
    if (startRaw.isEmpty) {
      final suffix = int.tryParse(endRaw);
      if (suffix == null || suffix <= 0 || total == 0) {
        return const _RangeResult.unsatisfiable();
      }
      final start = suffix >= total ? 0 : total - suffix;
      return _RangeResult.satisfiable(start, total - 1);
    }
    final start = int.tryParse(startRaw);
    if (start == null || start < 0 || start >= total) {
      return const _RangeResult.unsatisfiable();
    }
    if (endRaw.isEmpty) return _RangeResult.satisfiable(start, total - 1);
    final end = int.tryParse(endRaw);
    if (end == null || end < start) {
      return const _RangeResult.unsatisfiable();
    }
    return _RangeResult.satisfiable(start, math.min(end, total - 1));
  }

  Future<void> _plain(
    HttpRequest request,
    int status,
    String message, {
    Map<String, String> headers = const {},
  }) async {
    final bytes = utf8.encode(message);
    final response = request.response;
    response.statusCode = status;
    _applySafeHeaders(response.headers, headers);
    response.headers.contentType = ContentType(
      'text',
      'plain',
      charset: 'utf-8',
    );
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.contentLength = bytes.length;
    if (request.method.toUpperCase() != 'HEAD' && bytes.isNotEmpty) {
      response.add(bytes);
    }
    await response.close();
  }

  static bool _constantTimeEquals(String a, String b) {
    final left = utf8.encode(a);
    final right = utf8.encode(b);
    var diff = left.length ^ right.length;
    final length = math.min(left.length, right.length);
    for (var i = 0; i < length; i++) {
      diff |= left[i] ^ right[i];
    }
    return diff == 0;
  }

  Future<void> close() => _server.close(force: true);
}
