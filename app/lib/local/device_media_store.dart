import 'package:photo_manager/photo_manager.dart';

import '../api.dart';

/// Android device-gallery media through MediaStore (photo_manager).
/// Independent of the notes folder and of any remote server.
class DeviceMediaStore {
  final Future<LocalMediaConfig> Function() _readConfig;
  List<MediaFile>? _cache;
  DateTime? _cacheTime;
  String _cacheSignature = '';

  DeviceMediaStore(this._readConfig);

  /// Every tab initializes together, but Android allows only one permission
  /// request at a time. Share the same request across all callers instead of
  /// triggering overlapping prompts that Android cancels.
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

  Future<List<AssetEntity>> _assets(LocalMediaConfig config) async {
    final selected = config.scope == 'selected';
    final paths = await PhotoManager.getAssetPathList(
      hasAll: !selected,
      onlyAll: !selected,
      type: RequestType.common,
    );
    final assets = <String, AssetEntity>{};
    for (final album in paths) {
      if (selected && !config.albumIds.contains(album.id)) continue;
      final count = await album.assetCountAsync;
      if (count == 0) continue;
      for (final asset in await album.getAssetListPaged(page: 0, size: count)) {
        assets[asset.id] = asset;
      }
    }
    return assets.values.toList();
  }

  Future<int> _count() async {
    await _permission();
    final config = await _readConfig();
    final selected = config.scope == 'selected';
    final paths = await PhotoManager.getAssetPathList(
      hasAll: !selected,
      onlyAll: !selected,
      type: RequestType.common,
    );
    var count = 0;
    for (final album in paths) {
      if (!selected || config.albumIds.contains(album.id)) {
        count += await album.assetCountAsync;
      }
    }
    return count;
  }

  /// Albums available for the Settings → Local media picker.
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

  Future<List<MediaFile>> files({String? date, bool refresh = false}) async {
    final config = await _readConfig();
    final ids = config.albumIds.toList()..sort();
    final signature = '${config.scope}|${ids.join(',')}';
    final cached = _cache;
    if (!refresh &&
        cached != null &&
        _cacheTime != null &&
        signature == _cacheSignature &&
        DateTime.now().difference(_cacheTime!) < const Duration(seconds: 30)) {
      return cached.where((f) => date == null || f.date == date).toList();
    }
    await _permission();
    if (config.scope == 'selected' && config.albumIds.isEmpty) {
      _cache = <MediaFile>[];
      _cacheTime = DateTime.now();
      _cacheSignature = signature;
      return const [];
    }
    final assets = await _assets(config);
    final out = <MediaFile>[];
    for (final asset in assets) {
      if (asset.type != AssetType.image && asset.type != AssetType.video) {
        continue;
      }
      final instant = asset.createDateTime;
      final journalDay = instant.subtract(
        Duration(hours: config.dayOffsetHours),
      );
      final day = _ymd(journalDay);
      final video = asset.type == AssetType.video;
      out.add(MediaFile(
        name: asset.title ?? 'Media ${asset.id}',
        path: 'mediastore:${asset.id}',
        date: day,
        takenAt: _wall(instant),
        type: video ? 'video' : 'image',
        hasThumb: true,
        playUrl: video ? await asset.getMediaUrl() : null,
      ));
    }
    out.sort((a, b) {
      final day = (b.date ?? '').compareTo(a.date ?? '');
      if (day != 0) return day;
      final time = (a.takenAt ?? '').compareTo(b.takenAt ?? '');
      return time != 0 ? time : a.path.compareTo(b.path);
    });
    _cache = out;
    _cacheTime = DateTime.now();
    _cacheSignature = signature;
    // Cache the full library even when the caller needs one day, otherwise a
    // form-strip query would briefly hide every other day from the media tab.
    return out.where((f) => date == null || f.date == date).toList();
  }

  Future<List<MediaFile>> days() async {
    final all = await files();
    final byDay = <String, MediaFile>{};
    for (final f in all) {
      if (f.date != null) byDay.putIfAbsent(f.date!, () => f);
    }
    return byDay.values.toList();
  }

  Future<(bool, int)> status() async => (false, await _count());

  void clear() {
    _cache = null;
    _cacheTime = null;
    _cacheSignature = '';
  }
}
