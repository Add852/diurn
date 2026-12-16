import 'package:flutter/foundation.dart';

import 'local/device_media_store.dart';
import 'local/motion_photo.dart';
import 'immich/immich_store.dart';
import 'widgets/disk_image.dart';

const kVideoExts = {'mp4', 'mkv', 'webm', 'mov', 'avi'};
const kImageExts = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'avif'};

String? ext(String path) {
  final i = path.lastIndexOf('.');
  return i < 0 ? null : path.substring(i + 1).toLowerCase();
}

bool isVideo(String path) => kVideoExts.contains(ext(path));
bool isImage(String path) => kImageExts.contains(ext(path));
bool isMedia(String path) => isVideo(path) || isImage(path);

final _motionPhotoName = RegExp(r'\.mp\.jpe?g$', caseSensitive: false);
bool isMotionPhotoName(String name) => _motionPhotoName.hasMatch(name);

class ApiException implements Exception {
  final String message;
  ApiException(this.message);
  @override
  String toString() => message;
}

class EntryExistsException extends ApiException {
  EntryExistsException() : super('Entry already exists for this date');
}

class Entry {
  final int id;
  final String date;
  final String markdown;
  final bool fsOnly;
  const Entry({
    required this.id,
    required this.date,
    required this.markdown,
    required this.fsOnly,
  });

  factory Entry.fromJson(Map<String, dynamic> j) => Entry(
        id: j['id'] as int,
        date: j['date'] as String,
        markdown: j['rendered_markdown'] as String? ?? '',
        fsOnly: j['_fs_only'] as bool? ?? false,
      );
}

class MediaFile {
  final String name;
  final String path;
  final String? date;
  final String? takenAt;
  final String type; // image | video
  final bool hasThumb;
  final String? motionVideoId;
  const MediaFile({
    required this.name,
    required this.path,
    required this.date,
    this.takenAt,
    required this.type,
    required this.hasThumb,
    this.motionVideoId,
  });

  factory MediaFile.fromJson(Map<String, dynamic> j) => MediaFile(
        name: j['name'] as String,
        path: j['path'] as String,
        date: j['date'] as String?,
        takenAt: j['takenAt'] as String?,
        type: j['type'] as String,
        hasThumb: j['hasThumb'] as bool? ?? true,
        motionVideoId: j['motionVideoId'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'date': date,
        'takenAt': takenAt,
        'type': type,
        'hasThumb': hasThumb,
        if (motionVideoId != null) 'motionVideoId': motionVideoId,
      };

  bool get isVideo => type == 'video';
  bool get isImage => type == 'image';
  bool get isMotionPhoto =>
      motionVideoId != null || isMotionPhotoName(name);
  MediaFile withMotionVideo(String? remoteVideoId) {
    if (motionVideoId != null || remoteVideoId == null) return this;
    return MediaFile(
      name: name,
      path: path,
      date: date,
      takenAt: takenAt,
      type: type,
      hasThumb: hasThumb,
      motionVideoId: remoteVideoId,
    );
  }
}

class MediaAlbum {
  final String id;
  final String name;
  final int count;
  const MediaAlbum({required this.id, required this.name, required this.count});
}

class LocalMediaConfig {
  final int dayOffsetHours;

  /// null means every album (the default); an empty set means none.
  final Set<String>? albumIds;
  const LocalMediaConfig({required this.dayOffsetHours, this.albumIds});
}

/// App-local storage contract, kept behind [Api] so screens share one surface.
abstract class LocalBackend {
  String get notesUri;
  Future<List<Entry>> entries({String? year, String? month, String? date});
  Future<List<Entry>> cachedEntries();
  Future<List<String>> entryDates();
  Future<FormInfo> form();
  Future<String> createEntry(String date, Map<String, String> answers,
      {bool overwrite = false});
  Future<void> updateEntry(String date, String markdown);
  Future<void> deleteEntry(String date);
  Future<Map<String, dynamic>> settings();
  Future<void> saveSettings(Map<String, dynamic> profile,
      List<Map<String, dynamic>> questions,
      {String? templateContent});
  Future<String> templateContent();
  Future<void> resetDefaults();
  Future<LocalMediaConfig> mediaConfig();
}

/// Merge identical captures without downloading or hashing duplicates. The
/// local copy wins for rendering/playback; undated items are not guessed.
List<MediaFile> mergeMediaLocalFirst(
  List<MediaFile> local,
  List<MediaFile> remote,
) {
  final byIdentity = <String, MediaFile>{};
  String key(MediaFile file) {
    if (file.isMotionPhoto) return 'motion|${file.name.toLowerCase()}';
    return file.takenAt == null
        ? file.path
        : '${file.name.toLowerCase()}|${file.takenAt}';
  }
  for (final file in remote) {
    byIdentity[key(file)] = file;
  }
  for (final file in local) {
    final identity = key(file);
    byIdentity[identity] =
        file.withMotionVideo(byIdentity[identity]?.motionVideoId);
  }
  final files = byIdentity.values.toList()
    ..sort((a, b) {
      final day = (b.date ?? '').compareTo(a.date ?? '');
      if (day != 0) return day;
      final time = (a.takenAt ?? '').compareTo(b.takenAt ?? '');
      return time != 0 ? time : a.path.compareTo(b.path);
    });
  return files;
}

typedef _MediaMergeJson = ({
  List<Map<String, dynamic>> local,
  List<Map<String, dynamic>> remote,
});

List<MediaFile> _mergeMediaJson(_MediaMergeJson data) =>
    mergeMediaLocalFirst(
      data.local.map(MediaFile.fromJson).toList(),
      data.remote.map(MediaFile.fromJson).toList(),
    );

Future<List<MediaFile>> mergeMediaLocalFirstAsync(
  List<MediaFile> local,
  List<MediaFile> remote,
) async {
  if (kIsWeb || local.length + remote.length < 2000) {
    return mergeMediaLocalFirst(local, remote);
  }
  final data = (
    local: [for (final file in local) file.toJson()],
    remote: [for (final file in remote) file.toJson()],
  );
  try {
    return await compute(_mergeMediaJson, data);
  } catch (_) {
    return mergeMediaLocalFirst(local, remote);
  }
}

/// Local application facade: notes/configuration through [local], media
/// through Android MediaStore and optional Immich.
class Api {
  final LocalBackend local;
  ImmichStore? immich;
  DeviceMediaStore? _deviceMedia;
  Api(this.local, {this.immich});

  DeviceMediaStore get _device =>
      _deviceMedia ??= DeviceMediaStore(() => local.mediaConfig());

  String get notesUri => local.notesUri;
  String mediaUrl(String path, {bool video = false}) {
    if (path.startsWith('immich:') && immich != null) {
      return video ? immich!.playbackUrl(path) : immich!.originalUrl(path);
    }
    return path;
  }

  Future<({String url, Map<String, String> headers})> motionMediaUrl(
    MediaFile file,
  ) async {
    if (file.path.startsWith('mediastore:')) {
      try {
        final id = file.path.substring('mediastore:'.length);
        final video = await MotionPhotoCache.instance.videoFile(id);
        return (url: video.uri.toString(), headers: const <String, String>{});
      } catch (_) {
        // Fall back to Immich's extracted companion when available.
      }
    }
    final source = immich;
    if (source != null && file.path.startsWith('immich:')) {
      final id = file.motionVideoId ?? file.path.substring('immich:'.length);
      final url = source.playbackUrl('immich:$id');
      return (url: url, headers: source.headersFor(url));
    }
    if (source != null && file.motionVideoId != null) {
      final url = source.playbackUrl('immich:${file.motionVideoId}');
      return (url: url, headers: source.headersFor(url));
    }
    throw ApiException('Motion video is unavailable');
  }

  String thumbUrl(String path) {
    if (path.startsWith('immich:') && immich != null) {
      return immich!.thumbnailUrl(path);
    }
    return '$path?thumb=320';
  }

  Map<String, String> mediaHeaders(String url) =>
      immich?.headersFor(url) ?? const {};

  Future<ImmichStore> connectImmich(String url, String apiKey) async {
    final store = await ImmichStore.connect(url, apiKey);
    immich = store;
    return store;
  }

  Future<void> disconnectImmich() async {
    await ImmichStore.disconnect();
    immich = null;
  }

  Future<List<MediaAlbum>> localAlbums() => _device.albums();
  void invalidateDeviceMedia() => _device.invalidate();
  Future<List<MediaFile>> cachedMediaFiles({String? date}) =>
      _device.cachedFiles(date: date);
  Future<List<MediaFile>> localRecentMediaFiles() => _device.recentFiles();
  Future<List<MediaFile>> localMediaDays() => _device.days();
  Future<(List<MediaFile>, String, bool)> localMediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (await _device.files(refresh: refresh, date: date), 'Device gallery', false);

  Future<List<MediaFile>> recentMediaFiles() async {
    final source = immich;
    var files = <MediaFile>[];
    Object? localError;
    try {
      files = await _device.recentFiles();
    } catch (e) {
      if (source == null) rethrow;
      localError = e;
    }
    if (source != null) {
      try {
        final config = await local.mediaConfig();
        final remote = await source.files(
          dayOffsetHours: config.dayOffsetHours,
          limit: 120,
        );
        files = (await mergeMediaLocalFirstAsync(files, remote))
            .take(120)
            .toList();
      } catch (_) {
        if (localError != null) throw localError;
      }
    }
    return files;
  }

  Future<List<Entry>> cachedEntries() => local.cachedEntries();
  Future<List<Entry>> entries({String? year, String? month, String? date}) =>
      local.entries(year: year, month: month, date: date);
  Future<List<String>> entryDates() => local.entryDates();

  Future<(List<MediaFile>, String, bool)> mediaFiles({
    bool refresh = false,
    String? date,
  }) async {
    final source = immich;
    var files = <MediaFile>[];
    Object? localError;
    try {
      files = await _device.files(date: date, refresh: refresh);
    } catch (e) {
      if (source == null) rethrow;
      localError = e;
    }
    if (source != null) {
      if (refresh) source.clearCache();
      try {
        final config = await local.mediaConfig();
        final remote = await source.files(
          dayOffsetHours: config.dayOffsetHours,
        );
        files = (await mergeMediaLocalFirstAsync(files, remote))
            .where((file) => date == null || file.date == date)
            .toList();
      } catch (_) {
        // Local media remains available if Immich is offline or unauthorized.
        if (localError != null) throw localError;
      }
    }
    return (files, source == null ? 'Device gallery' : 'Device + Immich', false);
  }

  Future<List<MediaFile>> mediaDays() async {
    var files = <MediaFile>[];
    try {
      files = await _device.days();
    } catch (_) {}
    final source = immich;
    if (source != null) {
      try {
        final config = await local.mediaConfig();
        files = await mergeMediaLocalFirstAsync(
          files,
          await source.files(dayOffsetHours: config.dayOffsetHours),
        );
      } catch (_) {}
    }
    return _onePerDay(files);
  }

  static List<MediaFile> _onePerDay(List<MediaFile> files) {
    final byDay = <String, MediaFile>{};
    for (final file in files) {
      if (file.date != null) byDay.putIfAbsent(file.date!, () => file);
    }
    return byDay.values.toList();
  }

  Future<int> clearMediaCache() async {
    await _device.clear();
    immich?.clearCache();
    return MediaBytesCache.instance.clear();
  }

  Future<FormInfo> form() => local.form();
  Future<String> createEntry(String date, Map<String, String> answers,
          {bool overwrite = false}) =>
      local.createEntry(date, answers, overwrite: overwrite);
  Future<void> updateEntry(String date, String markdown) =>
      local.updateEntry(date, markdown);
  Future<void> deleteEntry(String date) => local.deleteEntry(date);
  Future<Map<String, dynamic>> settings() => local.settings();
  Future<void> saveSettings(Map<String, dynamic> profile,
          List<Map<String, dynamic>> questions,
          {String? templateContent}) =>
      local.saveSettings(profile, questions, templateContent: templateContent);
  Future<void> resetDefaults() => local.resetDefaults();
}

class FormQuestion {
  final String identifier;
  final String question;
  const FormQuestion({required this.identifier, required this.question});

  factory FormQuestion.fromJson(Map<String, dynamic> j) => FormQuestion(
        identifier: j['identifier'] as String,
        question: j['question'] as String,
      );
}

class FormInfo {
  final String date;
  final List<FormQuestion> questions;
  const FormInfo({required this.date, required this.questions});

  factory FormInfo.fromJson(Map<String, dynamic> j) => FormInfo(
        date: j['date'] as String,
        questions: (j['questions'] as List)
            .cast<Map<String, dynamic>>()
            .map(FormQuestion.fromJson)
            .toList(),
      );
}
