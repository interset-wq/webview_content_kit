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

/// Metadata for a file served by a [StreamingContentSource].
class ContentFileInfo {
  const ContentFileInfo({
    required this.length,
    this.contentType,
    this.headers = const {},
    this.etag,
    this.lastModified,
  });

  /// Total body length in bytes.
  final int length;

  /// Optional explicit content type; otherwise the server infers it from the
  /// request path extension.
  final String? contentType;

  /// Extra response headers. Security and range/validator headers emitted by
  /// the server win if a name collides.
  final Map<String, String> headers;

  /// Optional entity tag for conditional requests.
  final String? etag;

  /// Optional last modification time for conditional requests.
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

/// Optional source extension for files that should be streamed on demand.
///
/// When [OfflineContentServer] sees a source implementing this interface, it
/// uses [stat] for headers/validators and only opens a byte range in
/// [openRead] for responses that actually have a body (`HEAD` and `304`
/// requests never open the file). This keeps large media/PDF assets out of
/// memory and lets range requests transfer only the requested slice.
abstract interface class StreamingContentSource implements ContentSource {
  /// Metadata for [path], or `null` when the file does not exist or escapes
  /// the source root.
  Future<ContentFileInfo?> stat(String path);

  /// Opens bytes `[start, end)` of [path]. [end] is exclusive; when omitted it
  /// reads to the end of the file.
  Future<Stream<List<int>>> openRead(String path, {int start = 0, int? end});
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
///
/// Implements [StreamingContentSource] so assets are opened lazily and range
/// requests read only the requested slice.
class DirectoryContentSource implements StreamingContentSource {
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

  Future<_ResolvedFile?> _resolveFile(String path) async {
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
      return _ResolvedFile(file, stat);
    } on FileSystemException {
      return null;
    }
  }

  String _etag(FileStat stat) {
    final modified = stat.modified.toUtc();
    return '"${stat.size.toRadixString(16)}-'
        '${modified.millisecondsSinceEpoch.toRadixString(16)}"';
  }

  @override
  Future<ContentAsset?> load(String path) async {
    final resolved = await _resolveFile(path);
    if (resolved == null) return null;
    try {
      final bytes = await resolved.file.readAsBytes();
      return ContentAsset(
        bytes,
        contentType: lookupMimeType(
          path,
          extraMimeTypes: _extraMimeTypes,
        ),
        etag: _etag(resolved.stat),
        lastModified: resolved.stat.modified.toUtc(),
      );
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<ContentFileInfo?> stat(String path) async {
    final resolved = await _resolveFile(path);
    if (resolved == null) return null;
    return ContentFileInfo(
      length: resolved.stat.size,
      contentType: lookupMimeType(path, extraMimeTypes: _extraMimeTypes),
      etag: _etag(resolved.stat),
      lastModified: resolved.stat.modified.toUtc(),
    );
  }

  @override
  Future<Stream<List<int>>> openRead(
    String path, {
    int start = 0,
    int? end,
  }) async {
    final resolved = await _resolveFile(path);
    if (resolved == null) {
      throw FileSystemException('File not found or outside root', path);
    }
    final size = resolved.stat.size;
    final stop = end ?? size;
    RangeError.checkValidRange(start, stop, size);
    return resolved.file.openRead(start, stop);
  }
}

class _ResolvedFile {
  const _ResolvedFile(this.file, this.stat);

  final File file;
  final FileStat stat;
}
