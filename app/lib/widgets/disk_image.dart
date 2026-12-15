import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

/// Disk-backed byte cache for media URLs, shared by every media image.
///
/// The in-memory ImageCache clears on every Android low-memory signal and
/// evicts under scroll pressure; Image.network then redownloads the bytes
/// because dart:io has no HTTP cache. Keeping the bytes on disk turns a
/// remount after eviction into a local read + decode, not a network trip.
/// Web is skipped — the browser's HTTP cache does this job there.
/// ponytail: eviction walks the directory at startup and only again after the
/// size cap is exceeded; upgrade to an index if those walks become visible.
class MediaBytesCache {
  MediaBytesCache._();
  static final MediaBytesCache instance = MediaBytesCache._();

  static const maxBytes = 256 << 20;
  Directory? _dir;
  bool _pruning = false;

  /// running total of cached bytes. The prune walks the whole cache dir
  /// (2 stats per file), so it used to run every 32nd write — thousands of
  /// syscalls while scrolling. Now it only walks when the cache is actually
  /// near the cap.
  int _totalBytes = -1;

  Future<Directory?> get dir async {
    if (kIsWeb) return null;
    if (_dir != null) return _dir;
    try {
      final base = await getApplicationCacheDirectory();
      final d = Directory('${base.path}/media');
      await d.create(recursive: true);
      _dir = d;
      unawaited(_prune());
    } catch (_) {
      _dir = null; // no cache dir → fetch-only mode
    }
    return _dir;
  }

  File? _fileFor(Directory d, String url) {
    final digest = sha1.convert(utf8.encode(url)).toString();
    return File('${d.path}/$digest');
  }

  Future<Uint8List?> read(String url) async {
    final d = await dir;
    if (d == null) return null;
    try {
      return await _fileFor(d, url)!.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String url, Uint8List bytes) async {
    final d = await dir;
    if (d == null) return;
    try {
      // Cache durability is not worth an fsync per tile. Startup pruning
      // initializes accounting; never start a directory walk per write.
      await _fileFor(d, url)!.writeAsBytes(bytes);
      if (_totalBytes >= 0) {
        _totalBytes += bytes.length;
        if (_totalBytes > maxBytes) unawaited(_prune());
      }
    } catch (_) {
      // cache write failures must never break rendering
    }
  }

  /// Remove app-private downloaded/generated thumbnail bytes. Original local
  /// media is never touched. Returns the number of deleted cache files.
  Future<int> clear() async {
    if (kIsWeb) return 0;
    final d = await dir;
    if (d == null) return 0;
    try {
      final count = await d.list().where((e) => e is File).length;
      if (await d.exists()) await d.delete(recursive: true);
      if (identical(_dir, d)) _dir = null;
      _totalBytes = 0;
      return count;
    } catch (_) {
      return 0;
    }
  }

  /// Delete oldest files until the dir fits in maxBytes.
  Future<void> _prune() async {
    if (_pruning) return;
    _pruning = true;
    try {
      final d = await dir;
      if (d == null) return;
      final files = <File, ({int size, DateTime mtime})>{};
      var total = 0;
      await for (final e in d.list()) {
        if (e is! File) continue;
        try {
          final s = await e.length();
          final m = await e.lastModified();
          files[e] = (size: s, mtime: m);
          total += s;
        } catch (_) {}
      }
      if (total <= maxBytes) {
        _totalBytes = total;
        return;
      }
      final oldest = files.keys.toList()
        ..sort((a, b) => files[a]!.mtime.compareTo(files[b]!.mtime));
      for (final f in oldest) {
        if (total <= maxBytes) break;
        total -= files[f]!.size;
        try {
          await f.delete();
        } catch (_) {}
      }
      _totalBytes = total;
    } catch (_) {
      // pruning is best-effort
    } finally {
      _pruning = false;
    }
  }
}

final http.Client _client = http.Client();
const _mediaChannel = MethodChannel('diurn/media');

Future<Uint8List?> _nativeThumbnail(String id) async {
  if (!Platform.isAndroid) return null;
  try {
    return await _mediaChannel.invokeMethod<Uint8List>('thumbnail', {
      'id': int.tryParse(id) ?? id,
      'size': 320,
    });
  } on PlatformException catch (e) {
    if (e.code != 'unsupported') {
      debugPrint('Diurn: native thumbnail fallback for $id: ${e.message}');
    }
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// ImageProvider that serves bytes through [MediaBytesCache].
/// Drop-in for Image.network's provider; cacheWidth etc. still apply via
/// the Image widget's ResizeImage wrapping.
class MediaImageProvider extends ImageProvider<MediaImageProvider> {
  final String url;
  final double scale;
  final Map<String, String> headers;
  const MediaImageProvider(
    this.url, {
    this.scale = 1.0,
    this.headers = const {},
  });

  @override
  Future<MediaImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<MediaImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    MediaImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _load(key, decode),
      scale: key.scale,
    );
  }

  Future<ui.Codec> _load(
    MediaImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    Uint8List? bytes = await MediaBytesCache.instance.read(key.url);
    if (bytes == null &&
        !key.url.startsWith('mediastore:') &&
        !key.url.startsWith('http://') &&
        !key.url.startsWith('https://')) {
      throw StateError('Unsupported local media URI: ${key.url}');
    }
    if (bytes == null && key.url.startsWith('mediastore:')) {
      final id = key.url.substring('mediastore:'.length).split('?').first;
      final thumb = Uri.parse(key.url).queryParameters.containsKey('thumb');
      if (thumb) bytes = await _nativeThumbnail(id);
      if (bytes == null) {
        final asset = await AssetEntity.fromId(id);
        if (asset == null) throw StateError('Media no longer exists: $id');
        bytes = thumb
            ? await asset.thumbnailDataWithSize(
                const ThumbnailSize.square(320),
                quality: 80,
              )
            : await asset.originBytes;
      }
      if (bytes == null) throw StateError('Could not read media: $id');
      // Cache generated thumbnails; originals already live on this device,
      // so duplicating them in the cache would only waste storage.
      if (thumb) unawaited(MediaBytesCache.instance.write(key.url, bytes));
    } else if (bytes == null) {
      final response = await _client.get(
        Uri.parse(key.url),
        headers: key.headers,
      );
      if (response.statusCode != 200) {
        throw StateError('HTTP ${response.statusCode} for ${key.url}');
      }
      bytes = response.bodyBytes;
      unawaited(MediaBytesCache.instance.write(key.url, bytes));
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is MediaImageProvider &&
      other.url == url &&
      other.scale == scale &&
      mapEquals(other.headers, headers);

  @override
  int get hashCode => Object.hash(url, scale);

  @override
  String toString() => 'MediaImageProvider("$url")';
}
