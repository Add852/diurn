import 'package:photo_manager/photo_manager.dart';

import '../api.dart';

/// Android device-gallery media through MediaStore (photo_manager).
/// Independent of the notes folder and of any remote server.
class DeviceMediaStore {
  final Future<int> Function() _readDayOffset;
  List<MediaFile>? _cache;
  DateTime? _cacheTime;

  DeviceMediaStore(this._readDayOffset);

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

  Future<int> _count() async {
    await _permission();
    final paths = await PhotoManager.getAssetPathList(
      hasAll: true,
      onlyAll: true,
      type: RequestType.common,
    );
    if (paths.isEmpty) return 0;
    return paths.first.assetCountAsync;
  }

  Future<List<MediaFile>> files({String? date, bool refresh = false}) async {
    final cached = _cache;
    if (!refresh &&
        cached != null &&
        _cacheTime != null &&
        DateTime.now().difference(_cacheTime!) < const Duration(seconds: 30)) {
      return cached.where((f) => date == null || f.date == date).toList();
    }
    await _permission();
    final paths = await PhotoManager.getAssetPathList(
      hasAll: true,
      onlyAll: true,
      type: RequestType.common,
    );
    if (paths.isEmpty) {
      _cache = <MediaFile>[];
      _cacheTime = DateTime.now();
      return const [];
    }
    final album = paths.first;
    final count = await album.assetCountAsync;
    if (count == 0) {
      _cache = <MediaFile>[];
      _cacheTime = DateTime.now();
      return const [];
    }
    final assets = await album.getAssetListPaged(page: 0, size: count);
    final offset = await _readDayOffset();
    final out = <MediaFile>[];
    for (final asset in assets) {
      if (asset.type != AssetType.image && asset.type != AssetType.video) {
        continue;
      }
      final instant = asset.createDateTime;
      final journalDay = instant.subtract(Duration(hours: offset));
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
  }
}
