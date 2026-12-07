import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';

import '../api.dart';
import '../format.dart';

/// Serverless local storage: configuration lives in app-private preferences;
/// notes live in an independently selected SAF folder. No vault structure is
/// imposed, and no .diurn directory is written into user files.
class LocalStore implements LocalBackend {
  @override
  final String notesUri;
  final Saf _saf;
  final Directory? cacheDirectory;

  LocalStore(this.notesUri, {Saf? saf, this.cacheDirectory})
      : _saf = saf ?? Saf();

  static const _profileKey = 'local_profile_json';
  static const _questionsKey = 'local_questions_json';
  static const _templateKey = 'local_template_md';

  static const defaultTemplate =
      '---\ndayOfWeek: \$date("dddd")\n---\n\n'
      '- What happened today?\n  - {Q1.answer}\n'
      '- How did I feel?\n  - {Q2.answer}\n'
      "- What's one small adjustment?\n  - {Q3.answer}";

  static List<Map<String, dynamic>> defaultQuestions() => [
        for (final (i, text) in const [
          'What happened today?',
          'How did I feel?',
          "What's one small adjustment?",
        ].indexed)
          {
            'id': i + 1,
            'identifier': 'Q${i + 1}',
            'question': text,
            'answer_prompt': '',
            'asked': true,
            'sort_order': i,
          },
      ];

  Map<String, dynamic> _defaultProfile() => {
        'id': 1,
        'name': 'Local',
        'daily_note_folder': notesUri,
        'template_note_path': 'app://template',
        'media_enabled': 0,
        'media_folder': '',
        'timezone': 'UTC',
        'day_offset_hours': 0,
        'theme_mode': 'system',
        'accent_color': '#22c55e',
        'grid_scale': 100,
        'journal_grid_scale': 100,
      };

  Future<Map<String, dynamic>> _readData() async {
    final prefs = await SharedPreferences.getInstance();
    final profileText = prefs.getString(_profileKey);
    final questionsText = prefs.getString(_questionsKey);
    if (profileText == null || questionsText == null) {
      final fresh = {
        'profile': _defaultProfile(),
        'questions': defaultQuestions(),
      };
      await _writeData(fresh);
      if (!prefs.containsKey(_templateKey)) {
        await prefs.setString(_templateKey, defaultTemplate);
      }
      return fresh;
    }
    return {
      'profile': jsonDecode(profileText) as Map<String, dynamic>,
      'questions': jsonDecode(questionsText) as List<dynamic>,
    };
  }

  Future<void> _writeData(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileKey, jsonEncode(data['profile']));
    await prefs.setString(_questionsKey, jsonEncode(data['questions']));
  }

  @override
  Future<String> templateContent() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_templateKey) ?? defaultTemplate;
  }

  @override
  Future<Map<String, dynamic>> settings() async {
    final data = await _readData();
    return {
      'user': {'username': 'local'},
      'profile': jsonDecode(jsonEncode(data['profile'])),
      'questions': jsonDecode(jsonEncode(data['questions'])),
      'template_content': await templateContent(),
    };
  }

  @override
  Future<void> saveSettings(
    Map<String, dynamic> profile,
    List<Map<String, dynamic>> questions, {
    String? templateContent,
  }) async {
    final data = await _readData();
    data['profile'] = {
      ...(data['profile'] as Map<String, dynamic>),
      ...profile,
      // Independent locations, not server paths or a vault convention.
      'daily_note_folder': notesUri,
      'template_note_path': 'app://template',
    };
    data['questions'] = questions;
    await _writeData(data);
    if (templateContent != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_templateKey, templateContent);
    }
  }

  @override
  Future<void> resetDefaults() async {
    await _writeData({
      'profile': _defaultProfile(),
      'questions': defaultQuestions(),
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_templateKey, defaultTemplate);
  }

  @override
  Future<int> dayOffsetHours() async {
    final data = await _readData();
    return ((data['profile'] as Map<String, dynamic>)['day_offset_hours']
                as num?)
            ?.toInt() ??
        0;
  }

  @override
  Future<LocalMediaConfig> mediaConfig() async {
    final data = await _readData();
    final profile = data['profile'] as Map<String, dynamic>;
    return LocalMediaConfig(
      dayOffsetHours:
          (profile['day_offset_hours'] as num?)?.toInt() ?? 0,
      scope: profile['local_media_scope'] as String? ?? 'all',
      albumIds: ((profile['local_media_albums'] as List?) ?? const [])
          .map((id) => '$id')
          .toSet(),
      remoteEnabled: profile['remote_media_enabled'] != false,
    );
  }

  static final _noteName = RegExp(r'^(\d{4}-\d{2}-\d{2})\.md$');
  Future<List<SafDocumentFile>>? _listInFlight;

  Future<List<SafDocumentFile>> _listDocs() async {
    final pending = _listInFlight;
    if (pending != null) return pending;
    final request = () async {
      try {
        return await _saf.list(notesUri).timeout(const Duration(seconds: 15));
      } catch (e) {
        debugPrint('Diurn: could not list notes folder: $e');
        throw ApiException('Could not read the notes folder: $e');
      }
    }();
    _listInFlight = request;
    try {
      return await request;
    } finally {
      _listInFlight = null;
    }
  }

  Future<List<SafDocumentFile>> _noteDocs({String? date}) async {
    final docs = await _listDocs();
    return docs.where((d) {
      if (d.isDir) return false;
      final match = _noteName.firstMatch(d.name);
      return match != null && (date == null || match.group(1) == date);
    }).toList();
  }

  Future<File> _entryCacheFile() async {
    final base = cacheDirectory ?? await getApplicationCacheDirectory();
    await base.create(recursive: true);
    return File('${base.path}/journal_entries.json');
  }

  @override
  Future<List<Entry>> cachedEntries() async {
    try {
      final file = await _entryCacheFile();
      final payload = jsonDecode(await file.readAsString())
          as Map<String, dynamic>;
      if (payload['notesUri'] != notesUri) return const [];
      return (payload['entries'] as List)
          .cast<Map<String, dynamic>>()
          .map(Entry.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _cacheEntries(List<Entry> entries) async {
    try {
      final file = await _entryCacheFile();
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode({
        'notesUri': notesUri,
        'entries': [
          for (final entry in entries)
            {
              'id': entry.id,
              'date': entry.date,
              'rendered_markdown': entry.markdown,
              '_fs_only': entry.fsOnly,
            },
        ],
      }));
      await temp.rename(file.path);
    } catch (_) {
      // A cache failure must not make the actual notes unavailable.
    }
  }

  @override
  Future<List<Entry>> entries({String? year, String? month, String? date}) async {
    final docs = (await _noteDocs(date: date)).where((doc) {
      final day = _noteName.firstMatch(doc.name)!.group(1)!;
      return (year == null || day.startsWith(year)) &&
          (month == null || day.substring(5, 7) == month.padLeft(2, '0'));
    }).toList();
    final out = <Entry>[];
    // SAF reads are comparatively slow. Small batches allow useful
    // parallelism without flooding Android's document provider.
    for (var start = 0; start < docs.length; start += 8) {
      final batch = await Future.wait(
        docs.skip(start).take(8).map((doc) async {
          final day = _noteName.firstMatch(doc.name)!.group(1)!;
          try {
            final text = utf8.decode(await _saf.readFileBytes(doc.uri),
                allowMalformed: true);
            return text.isEmpty ? null : (day, text);
          } catch (e) {
            // One broken/unreadable note must not take down the journal.
            debugPrint('Diurn: could not read ${doc.name}: $e');
            return null;
          }
        }),
      );
      for (final note in batch) {
        if (note == null) continue;
        out.add(Entry(
          id: out.length + 1,
          date: note.$1,
          markdown: note.$2,
          fsOnly: false,
        ));
      }
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    if (year == null && month == null && date == null) {
      unawaited(_cacheEntries(out));
    }
    return out;
  }

  @override
  Future<List<String>> entryDates() async {
    final docs = await _noteDocs();
    final dates = docs
        .map((d) => _noteName.firstMatch(d.name)!.group(1)!)
        .toList()
      ..sort((a, b) => b.compareTo(a));
    return dates;
  }

  @override
  Future<FormInfo> form() async {
    final data = await _readData();
    final profile = data['profile'] as Map<String, dynamic>;
    final offset = (profile['day_offset_hours'] as num?)?.toInt() ?? 0;
    // Local-first uses the device clock/zone. ponytail: honor the profile's
    // IANA zone with a timezone package if device and journal zones differ.
    final day = DateTime.now().subtract(Duration(hours: offset));
    final date = '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
    final questions = (data['questions'] as List)
        .cast<Map<String, dynamic>>()
        .where((q) => q['asked'] != false)
        .map((q) => {
              'identifier': q['identifier'],
              'question': q['question'],
            })
        .toList();
    if (questions.isEmpty) throw ApiException('No questions configured');
    return FormInfo.fromJson({'date': date, 'questions': questions});
  }

  @override
  Future<String> createEntry(
    String date,
    Map<String, String> answers, {
    bool overwrite = false,
  }) async {
    final existing = await _saf.child(notesUri, ['$date.md']);
    if (existing != null && !overwrite) throw EntryExistsException();
    final data = await _readData();
    final questions = (data['questions'] as List).cast<Map<String, dynamic>>();
    final template = await templateContent();
    final parsed = DateTime.tryParse(date);
    if (parsed == null) throw ApiException('Invalid date');
    final rendered = renderEntryTemplate(template, parsed, questions, answers);
    await _saf.writeFileBytes(
      notesUri,
      '$date.md',
      'text/markdown',
      utf8.encode(rendered),
      overwrite: true,
    );
    return rendered;
  }

  @override
  Future<void> updateEntry(String date, String markdown) async {
    await _saf.writeFileBytes(
      notesUri,
      '$date.md',
      'text/markdown',
      utf8.encode(markdown),
      overwrite: true,
    );
  }

  @override
  Future<void> deleteEntry(String date) async {
    final doc = await _saf.child(notesUri, ['$date.md']);
    if (doc == null) throw ApiException('Entry not found');
    await _saf.delete(doc.uri);
  }
}
