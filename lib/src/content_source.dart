import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'path_utils.dart';

/// A response body served by [ContentSource].
class ContentAsset {
  const ContentAsset(
    this.bytes, {
    this.contentType,
    this.headers = const {},
    this.etag,
    this.lastModified,
  });

  factory ContentAsset.text(
    String text, {
    String? contentType = 'text/plain; charset=utf-8',
    Map<String, String> headers = const {},
    String? etag,
    DateTime? lastModified,
  }) =>
      ContentAsset(
        Uint8List.fromList(utf8.encode(text)),
        contentType: contentType,
        headers: headers,
        etag: etag,
        lastModified: lastModified,
      );

  final List<int> bytes;

  /// Optional explicit content type. When omitted the server infers it from
  /// the file extension.
  final String? contentType;

  /// Extra response headers. Security and range/validator headers emitted by
  /// the server win if a name collides.
  final Map<String, String> headers;

  /// Optional entity tag for conditional requests (`If-None-Match`). When
  /// omitted, the server derives a deterministic tag from the bytes.
  final String? etag;

  /// Optional last modification time for conditional requests
  /// (`If-Modified-Since`). It is emitted as an HTTP date and truncated to
  /// whole seconds.
  final DateTime? lastModified;
}

/// Default MIME types used when serving offline content.
const Map<String, String> kDefaultMimeTypes = {
  '.html': 'text/html; charset=utf-8',
  '.htm': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8',
  '.md': 'text/markdown; charset=utf-8',
  '.xml': 'application/xml; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.avif': 'image/avif',
  '.bmp': 'image/bmp',
  '.ico': 'image/x-icon',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.wasm': 'application/wasm',
  '.mp4': 'video/mp4',
  '.webm': 'video/webm',
  '.ogv': 'video/ogg',
  '.mp3': 'audio/mpeg',
  '.m4a': 'audio/mp4',
  '.wav': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.oga': 'audio/ogg',
  '.flac': 'audio/flac',
  '.pdf': 'application/pdf',
};

/// Looks up a MIME type by file extension.
String lookupMimeType(
  String path, {
  Map<String, String> extraMimeTypes = const {},
}) {
  final dot = path.lastIndexOf('.');
  final slash = path.lastIndexOf('/');
  if (dot <= slash + 1 || dot == path.length - 1) {
    return 'application/octet-stream';
  }
  final extension = path.substring(dot).toLowerCase();
  return extraMimeTypes[extension] ??
      kDefaultMimeTypes[extension] ??
      'application/octet-stream';
}

/// Source of static files served under `/t/<token>/assets/`.
abstract interface class ContentSource {
  Future<ContentAsset?> load(String path);
}

/// In-memory [ContentSource], convenient for tests and generated bundles.
class MemoryContentSource implements ContentSource {
  MemoryContentSource([Map<String, ContentAsset> assets = const {}]) {
    assets.forEach(put);
  }

  factory MemoryContentSource.texts(
    Map<String, String> texts, {
    Map<String, String> contentTypes = const {},
  }) =>
      MemoryContentSource({
        for (final entry in texts.entries)
          entry.key: ContentAsset.text(
            entry.value,
            contentType: contentTypes[entry.key],
          ),
      });

  final Map<String, ContentAsset> _assets = {};

  @override
  Future<ContentAsset?> load(String path) async => _assets[path];

  void put(String path, ContentAsset asset) {
    if (splitContentPath(path) == null) {
      throw ArgumentError.value(path, 'path', 'Invalid content path');
    }
    _assets[path] = asset;
  }

  Iterable<String> get paths => _assets.keys;
}

/// Serves files from a directory while preventing path traversal and symlink
/// escapes outside [root].
class DirectoryContentSource implements ContentSource {
  DirectoryContentSource(
    String root, {
    Map<String, String> extraMimeTypes = const {},
  })  : _root = Directory(root).absolute.path,
        _extraMimeTypes = Map.unmodifiable(extraMimeTypes);

  final String _root;
  final Map<String, String> _extraMimeTypes;
  String? _resolvedRoot;

  Future<String> _resolveRoot() async {
    final cached = _resolvedRoot;
    if (cached != null) return cached;
    final absolute = Directory(_root).absolute.path;
    try {
      final resolved = await Directory(absolute).resolveSymbolicLinks();
      _resolvedRoot = resolved;
      return resolved;
    } on FileSystemException {
      _resolvedRoot = absolute;
      return absolute;
    }
  }

  @override
  Future<ContentAsset?> load(String path) async {
    final parts = splitContentPath(path);
    if (parts == null) return null;
    final root = await _resolveRoot();
    final separator = Platform.pathSeparator;
    final file = File([root, ...parts].join(separator));
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      final canonical = await file.resolveSymbolicLinks();
      final prefix = root.endsWith(separator) ? root : '$root$separator';
      if (canonical != root && !canonical.startsWith(prefix)) return null;
      final bytes = await file.readAsBytes();
      final modified = stat.modified.toUtc();
      final tag = '"${stat.size.toRadixString(16)}-'
          '${modified.millisecondsSinceEpoch.toRadixString(16)}"';
      return ContentAsset(
        bytes,
        contentType: lookupMimeType(
          path,
          extraMimeTypes: _extraMimeTypes,
        ),
        etag: tag,
        lastModified: modified,
      );
    } on FileSystemException {
      return null;
    }
  }
}
