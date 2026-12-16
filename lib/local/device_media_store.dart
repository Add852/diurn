import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import '../api.dart';
import '../json_codec.dart';

/// Android device-gallery media through MediaStore (photo_manager).
class DeviceMediaStore {
  final Future<LocalMediaConfig> Function() _readConfig;
  final Directory? cacheDirectory;
  List<MediaFile>? _cache;
  DateTime? _cacheTime;
  String _cacheSignature = '';
  Future<List<MediaFile>>? _inFlight;
  String _inFlightSignature = '';
  int _inFlightGeneration = 0;
  Future<List<MediaFile>>? _recentInFlight;
  String _recentSignature = '';
  int _generation = 0;

  DeviceMediaStore(this._readConfig, {this.cacheDirectory});

  /// Android allows only one permission request at a time. All tabs share it.
  static Future<void>? _permissionRequest;

  Future<void> _permission() async {
    final current = await PhotoManager.getPermissionState(
      requestOption: const PermissionRequestOption(),
    );
    if (current.hasAccess) return;
    final pending = _permissionRequest;
    if (pending != null) return pending;
    final request = () async {
      final state = await PhotoManager.requestPermissionExtend();
      if (!state.hasAccess) {
        throw ApiException(
          'Photo and video access is not granted. Allow it in Android settings, '
          'then pull down to retry.',
        );
      }
    }();
    _permissionRequest = request;
    try {
      await request;
    } finally {
      _permissionRequest = null;
    }
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String _wall(DateTime d) =>
      '${_ymd(d)} ${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}';

  static String _signature(LocalMediaConfig config) {
    final ids = (config.albumIds?.toList() ?? <String>[])..sort();
    final albums = config.albumIds == null ? 'all' : ids.join(',');
    return '$albums|${config.dayOffsetHours}';
  }

  static List<MediaFile> _onDate(List<MediaFile> files, String? date) =>
      files.where((file) => date == null || file.date == date).toList();

  Future<File> _snapshotFile() async {
    final base = cacheDirectory ?? await getApplicationCacheDirectory();
    await base.create(recursive: true);
    return File('${base.path}/media_files.json');
  }

  /// Last complete library snapshot. Unlike the 30-second fresh cache, this
  /// may be stale: callers paint it while [files] reconciles MediaStore.
  Future<List<MediaFile>> cachedFiles({String? date}) async {
    final config = await _readConfig();
    final signature = _signature(config);
    final memory = _cache;
    if (memory != null && _cacheSignature == signature) {
      return _onDate(memory, date);
    }
    try {
      final payload = await decodeJson(
        await (await _snapshotFile()).readAsString(),
      ) as Map<String, dynamic>;
      if (payload['signature'] != signature) return const [];
      final files = (payload['files'] as List)
          .cast<Map<String, dynamic>>()
          .map(MediaFile.fromJson)
          .toList();
      _cache = files;
      _cacheSignature = signature;
      _cacheTime = null; // stale until a fresh MediaStore read completes
      return _onDate(files, date);
    } catch (_) {
      return const [];
    }
  }

  Future<void> _writeSnapshot(List<MediaFile> files, String signature) async {
    try {
      final file = await _snapshotFile();
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(await encodeJson({
        'signature': signature,
        'files': files.map((file) => file.toJson()).toList(),
      }));
      await temp.rename(file.path);
    } catch (_) {
      // Metadata caching is optional; original media remains available.
    }
  }

  Future<List<AssetPathEntity>> _paths(LocalMediaConfig config) {
    final all = config.albumIds == null;
    return PhotoManager.getAssetPathList(
      hasAll: all,
      onlyAll: all,
      type: RequestType.common,
      filterOption: FilterOptionGroup(
        orders: const [OrderOption()], // newest capture first
      ),
    );
  }

  Future<List<AssetEntity>> _assets(LocalMediaConfig config) async {
    final paths = await _paths(config);
    final assets = <String, AssetEntity>{};
    for (final album in paths) {
      if (config.albumIds != null &&
          !config.albumIds!.contains(album.id)) {
        continue;
      }
      final count = await album.assetCountAsync;
      if (count == 0) continue;
      for (final asset in await album.getAssetListPaged(page: 0, size: count)) {
        assets[asset.id] = asset;
      }
    }
    return assets.values.toList();
  }

  List<MediaFile> _convert(
    Iterable<AssetEntity> assets,
    LocalMediaConfig config,
  ) {
    final out = <MediaFile>[];
    for (final asset in assets) {
      if (asset.type != AssetType.image && asset.type != AssetType.video) {
        continue;
      }
      final instant = asset.createDateTime;
      final journalDay = instant.subtract(
        Duration(hours: config.dayOffsetHours),
      );
      out.add(MediaFile(
        name: asset.title ?? 'Media ${asset.id}',
        path: 'mediastore:${asset.id}',
        date: _ymd(journalDay),
        takenAt: _wall(instant),
        type: asset.type == AssetType.video ? 'video' : 'image',
        hasThumb: true,
      ));
    }
    out.sort((a, b) {
      final day = (b.date ?? '').compareTo(a.date ?? '');
      if (day != 0) return day;
      final time = (a.takenAt ?? '').compareTo(b.takenAt ?? '');
      return time != 0 ? time : a.path.compareTo(b.path);
    });
    return out;
  }

  /// Small cold-start pass: show recent tiles while the full scan runs.
  Future<List<MediaFile>> _loadRecent(
    LocalMediaConfig config, {
    int limit = 120,
  }) async {
    if (config.albumIds?.isEmpty == true) return const [];
    await _permission();
    final paths = await _paths(config);
    final assets = <String, AssetEntity>{};
    for (final album in paths) {
      if (config.albumIds != null &&
          !config.albumIds!.contains(album.id)) {
        continue;
      }
      final count = await album.assetCountAsync;
      if (count == 0) continue;
      final pageSize = count < 40 ? count : 40;
      for (final asset
          in await album.getAssetListPaged(page: 0, size: pageSize)) {
        assets[asset.id] = asset;
      }
    }
    return _convert(assets.values, config).take(limit).toList();
  }

  Future<List<MediaFile>> recentFiles({int limit = 120}) async {
    final config = await _readConfig();
    final signature = _signature(config);
    final pending = _recentInFlight;
    if (pending != null && _recentSignature == signature) return pending;
    final request = _loadRecent(config, limit: limit);
    _recentInFlight = request;
    _recentSignature = signature;
    try {
      final files = await request;
      // Recent items are also the journal-cover preview. Never replace a
      // completed full-library cache with this partial list.
      if (_cacheTime == null || _cacheSignature != signature) {
        _cache = files;
        _cacheTime = null;
        _cacheSignature = signature;
      }
      return files;
    } finally {
      if (identical(_recentInFlight, request)) _recentInFlight = null;
    }
  }

  Future<List<MediaAlbum>> albums() async {
    await _permission();
    final paths = await PhotoManager.getAssetPathList(
      hasAll: false,
      type: RequestType.common,
    );
    final out = <MediaAlbum>[];
    for (final album in paths) {
      out.add(MediaAlbum(
        id: album.id,
        name: album.name,
        count: await album.assetCountAsync,
      ));
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  Future<List<MediaFile>> _loadAll(
    LocalMediaConfig config,
    String signature,
    int generation,
  ) async {
    if (config.albumIds?.isEmpty == true) return <MediaFile>[];
    await _permission();
    final assets = await _assets(config);
    final out = _convert(assets, config);
    if (generation == _generation) {
      _cache = out;
      _cacheTime = DateTime.now();
      _cacheSignature = signature;
      unawaited(_writeSnapshot(out, signature));
    }
    return out;
  }

  Future<List<MediaFile>> files({String? date, bool refresh = false}) async {
    final config = await _readConfig();
    final signature = _signature(config);
    final cached = _cache;
    if (!refresh &&
        cached != null &&
        _cacheTime != null &&
        signature == _cacheSignature &&
        DateTime.now().difference(_cacheTime!) < const Duration(seconds: 30)) {
      return _onDate(cached, date);
    }

    // Journal covers, Today, and Media initialize together. Share one full
    // MediaStore scan instead of reading every album once per tab.
    final pending = _inFlight;
    if (pending != null && _inFlightSignature == signature &&
        _inFlightGeneration == _generation) {
      return _onDate(await pending, date);
    }
    final generation = ++_generation;
    final request = _loadAll(config, signature, generation);
    _inFlight = request;
    _inFlightSignature = signature;
    _inFlightGeneration = generation;
    try {
      return _onDate(await request, date);
    } finally {
      if (identical(_inFlight, request)) _inFlight = null;
    }
  }

  Future<List<MediaFile>> days() async {
    final all = await files();
    final byDay = <String, MediaFile>{};
    for (final file in all) {
      if (file.date != null) byDay.putIfAbsent(file.date!, () => file);
    }
    return byDay.values.toList();
  }

  /// MediaStore changed: retain previews but require a fresh scan. A scan
  /// already in flight becomes stale and cannot overwrite the next result.
  void invalidate() {
    _generation++;
    _cacheTime = null;
  }

  Future<void> clear() async {
    _generation++;
    _cache = null;
    _cacheTime = null;
    _cacheSignature = '';
    try {
      final file = await _snapshotFile();
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
