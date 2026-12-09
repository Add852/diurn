import 'local/device_media_store.dart';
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
  const MediaFile({
    required this.name,
    required this.path,
    required this.date,
    this.takenAt,
    required this.type,
    required this.hasThumb,
  });

  factory MediaFile.fromJson(Map<String, dynamic> j) => MediaFile(
        name: j['name'] as String,
        path: j['path'] as String,
        date: j['date'] as String?,
        takenAt: j['takenAt'] as String?,
        type: j['type'] as String,
        hasThumb: j['hasThumb'] as bool? ?? true,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'date': date,
        'takenAt': takenAt,
        'type': type,
        'hasThumb': hasThumb,
      };

  bool get isVideo => type == 'video';
  bool get isImage => type == 'image';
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

/// Local-only application facade: notes/configuration through [local], media
/// through Android MediaStore. No Diurn server or remote credentials involved.
class Api {
  final LocalBackend local;
  DeviceMediaStore? _deviceMedia;
  Api(this.local);

  DeviceMediaStore get _device =>
      _deviceMedia ??= DeviceMediaStore(() => local.mediaConfig());

  String get notesUri => local.notesUri;
  String mediaUrl(String path) => path;
  String thumbUrl(String path) => '$path?thumb=1';

  Future<List<MediaAlbum>> localAlbums() => _device.albums();
  Future<List<MediaFile>> cachedMediaFiles({String? date}) =>
      _device.cachedFiles(date: date);
  Future<List<MediaFile>> recentMediaFiles() => _device.recentFiles();
  Future<List<Entry>> cachedEntries() => local.cachedEntries();
  Future<List<Entry>> entries({String? year, String? month, String? date}) =>
      local.entries(year: year, month: month, date: date);
  Future<List<String>> entryDates() => local.entryDates();

  Future<(List<MediaFile>, String, bool)> mediaFiles({
    bool refresh = false,
    String? date,
  }) async {
    final files = await _device.files(date: date, refresh: refresh);
    return (files, 'Device gallery', false);
  }

  Future<List<MediaFile>> mediaDays() async {
    try {
      return _onePerDay(await _device.days());
    } catch (_) {
      return [];
    }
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
