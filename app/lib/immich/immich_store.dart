import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../api.dart';
import '../json_codec.dart';

/// Direct Immich API source. Credentials live in Android Keystore-backed
/// secure storage and never appear in media URLs or configuration exports.
class ImmichStore {
  static const _urlKey = 'immich_url';
  static const _apiKeyKey = 'immich_api_key';
  static const _secure = FlutterSecureStorage();

  final String baseUrl;
  final String apiKey;
  final http.Client _client;
  List<MediaFile>? _cache;
  DateTime? _cacheTime;
  int? _cacheOffset;
  Future<List<MediaFile>>? _fullRequest;

  ImmichStore(this.baseUrl, this.apiKey, {http.Client? client})
      : _client = client ?? http.Client();

  static String normalizeBaseUrl(String input) {
    var url = input.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (url.endsWith('/api')) url = url.substring(0, url.length - 4);
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw ApiException('Enter a valid Immich HTTP(S) server URL');
    }
    return url;
  }

  static Future<ImmichStore?> load() async {
    try {
      final url = await _secure.read(key: _urlKey);
      final key = await _secure.read(key: _apiKeyKey);
      if (url == null || key == null || url.isEmpty || key.isEmpty) return null;
      return ImmichStore(url, key);
    } catch (_) {
      return null; // optional media must never block local notes
    }
  }

  static Future<ImmichStore> connect(String url, String apiKey) async {
    if (apiKey.trim().isEmpty) throw ApiException('Immich API key is required');
    final store = ImmichStore(normalizeBaseUrl(url), apiKey.trim());
    await store.validate();
    await _secure.write(key: _urlKey, value: store.baseUrl);
    await _secure.write(key: _apiKeyKey, value: store.apiKey);
    return store;
  }

  static Future<void> disconnect() async {
    await _secure.delete(key: _urlKey);
    await _secure.delete(key: _apiKeyKey);
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Future<Map<String, dynamic>> _search(Map<String, dynamic> body) async {
    final http.Response response;
    try {
      response = await _client
          .post(
            _uri('/api/search/metadata'),
            headers: {
              'Content-Type': 'application/json',
              'x-api-key': apiKey,
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw ApiException('Immich request timed out');
    } catch (e) {
      throw ApiException('Cannot reach Immich: $e');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw ApiException('Immich rejected the API key');
    }
    if (response.statusCode >= 400) {
      throw ApiException('Immich HTTP ${response.statusCode}: ${response.body}');
    }
    return await decodeJson(response.body) as Map<String, dynamic>;
  }

  Future<void> validate() async {
    await _search({'size': 1});
  }

  static String _ymd(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static String _wall(DateTime date) =>
      '${_ymd(date)} ${date.hour.toString().padLeft(2, '0')}:'
      '${date.minute.toString().padLeft(2, '0')}';

  static MediaFile? _asset(Map<String, dynamic> json, int dayOffsetHours) {
    if (json['isOffline'] == true || json['isTrashed'] == true) return null;
    // Immich stores the motion component as a hidden companion asset. It is
    // playable through the visible still, not a separate timeline item.
    if (json['visibility'] == 'hidden' || json['isVisible'] == false) {
      return null;
    }
    final id = json['id'] as String?;
    if (id == null) return null;
    final taken = DateTime.tryParse(
      json['localDateTime'] as String? ??
          json['fileCreatedAt'] as String? ??
          '',
    );
    final journalDay = taken?.subtract(Duration(hours: dayOffsetHours));
    final type = (json['type'] as String? ?? '').toUpperCase();
    final name = json['originalFileName'] as String? ?? 'Immich $id';
    final motionVideoId = json['livePhotoVideoId'] as String?;
    final motion = motionVideoId != null || isMotionPhotoName(name);
    return MediaFile(
      name: name,
      path: 'immich:$id',
      date: journalDay == null ? null : _ymd(journalDay),
      takenAt: taken == null ? null : _wall(taken),
      // A .MP.jpg is a still with an embedded motion component, even if an
      // older Immich server classifies the original container as VIDEO.
      type: !motion && type == 'VIDEO' ? 'video' : 'image',
      hasThumb: true,
      motionVideoId: motionVideoId,
    );
  }

  Future<List<MediaFile>> _fetch({
    required int dayOffsetHours,
    int? limit,
  }) async {
    final out = <MediaFile>[];
    String? cursor;
    var page = 1;
    final seenCursors = <String>{};
    while (limit == null || out.length < limit) {
      final remaining = limit == null ? 1000 : (limit - out.length).clamp(1, 1000);
      final body = <String, dynamic>{
        'size': remaining,
        'order': 'desc',
        if (cursor != null) 'cursor': cursor else if (page > 1) 'page': page,
      };
      final response = await _search(body);
      final assets = response['assets'] as Map<String, dynamic>;
      final items = (assets['items'] as List).cast<Map<String, dynamic>>();
      for (final item in items) {
        final file = _asset(item, dayOffsetHours);
        if (file != null) out.add(file);
        if (limit != null && out.length >= limit) break;
      }
      final nextCursor = assets['nextCursor'] as String?;
      final nextPage = assets['nextPage'];
      if (nextCursor != null && seenCursors.add(nextCursor)) {
        cursor = nextCursor;
      } else if (nextPage != null) {
        cursor = null;
        page = int.tryParse('$nextPage') ?? page + 1;
      } else {
        break;
      }
      if (items.isEmpty) break;
    }
    return out;
  }

  Future<List<MediaFile>> files({
    required int dayOffsetHours,
    int? limit,
  }) async {
    final cached = _cache;
    if (cached != null &&
        _cacheTime != null &&
        _cacheOffset == dayOffsetHours &&
        DateTime.now().difference(_cacheTime!) < const Duration(seconds: 30)) {
      return limit == null ? cached : cached.take(limit).toList();
    }
    if (limit != null) {
      return _fetch(dayOffsetHours: dayOffsetHours, limit: limit);
    }
    final pending = _fullRequest;
    if (pending != null) return pending;
    final request = _fetch(dayOffsetHours: dayOffsetHours);
    _fullRequest = request;
    try {
      final files = await request;
      _cache = files;
      _cacheTime = DateTime.now();
      _cacheOffset = dayOffsetHours;
      return files;
    } finally {
      if (identical(_fullRequest, request)) _fullRequest = null;
    }
  }

  void clearCache() {
    _cache = null;
    _cacheTime = null;
    _cacheOffset = null;
  }

  String _id(String path) {
    if (!path.startsWith('immich:')) {
      throw ApiException('Not an Immich asset: $path');
    }
    return path.substring('immich:'.length);
  }

  String thumbnailUrl(String path) =>
      _uri('/api/assets/${_id(path)}/thumbnail?size=thumbnail').toString();

  String originalUrl(String path) =>
      _uri('/api/assets/${_id(path)}/original').toString();

  String playbackUrl(String path) =>
      _uri('/api/assets/${_id(path)}/video/playback').toString();

  Map<String, String> headersFor(String url) {
    if (!url.startsWith('$baseUrl/api/assets/')) return const {};
    return {'x-api-key': apiKey};
  }
}
