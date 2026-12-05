import 'dart:convert';

import 'package:saf/saf.dart';

import '../api.dart';
import '../format.dart';

/// Serverless storage in a user-selected SAF vault.
///
/// Notes are `{vault}/YYYY-MM-DD.md`; settings are
/// `{vault}/.diurn/settings.json`; the template is
/// `{vault}/.diurn/template.md`. Syncthing/Obsidian-style tools can sync the
/// folder without Diurn knowing about them.
class LocalVaultStore implements LocalBackend {
  @override
  final String vaultUri;
  final Saf _saf;
  Map<String, dynamic>? _cached;

  LocalVaultStore(this.vaultUri, {Saf? saf}) : _saf = saf ?? Saf();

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

  Map<String, dynamic> _defaults() => {
        'profile': {
          'id': 1,
          'name': 'Local vault',
          'daily_note_folder': vaultUri,
          'template_note_path': '.diurn/template.md',
          'media_enabled': 0,
          'media_folder': '',
          'timezone': 'UTC',
          'day_offset_hours': 0,
          'theme_mode': 'system',
          'accent_color': '#22c55e',
          'grid_scale': 100,
          'journal_grid_scale': 100,
        },
        'questions': defaultQuestions(),
      };

  Future<Map<String, dynamic>> _readData() async {
    if (_cached != null) return _cached!;
    try {
      final doc = await _saf.child(vaultUri, const ['.diurn', 'settings.json']);
      if (doc == null) {
        final fresh = _defaults();
        await _writeData(fresh);
        await _writeTemplate(defaultTemplate);
        return fresh;
      }
      final bytes = await _saf.readFileBytes(doc.uri);
      _cached = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      return _cached!;
    } catch (e) {
      throw ApiException('Could not read the local vault settings: $e');
    }
  }

  Future<void> _writeData(Map<String, dynamic> data) async {
    try {
      final dir = await _saf.mkdirp(vaultUri, const ['.diurn']);
      await _saf.writeFileBytes(
        dir.uri,
        'settings.json',
        'application/json',
        utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
        overwrite: true,
      );
      _cached = data;
    } catch (e) {
      throw ApiException('Could not save the local vault settings: $e');
    }
  }

  Future<void> _writeTemplate(String content) async {
    final dir = await _saf.mkdirp(vaultUri, const ['.diurn']);
    await _saf.writeFileBytes(
      dir.uri,
      'template.md',
      'text/markdown',
      utf8.encode(content),
      overwrite: true,
    );
  }

  @override
  Future<String> templateContent() async {
    await _readData();
    final doc = await _saf.child(vaultUri, const ['.diurn', 'template.md']);
    if (doc == null) return defaultTemplate;
    return utf8.decode(await _saf.readFileBytes(doc.uri));
  }

  @override
  Future<Map<String, dynamic>> settings() async {
    final data = await _readData();
    final copy = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
    copy['user'] = {'username': 'local'};
    copy['template_content'] = await templateContent();
    return copy;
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
      // The vault root and template location are structural, not editable
      // server paths in local mode.
      'daily_note_folder': vaultUri,
      'template_note_path': '.diurn/template.md',
    };
    data['questions'] = questions;
    await _writeData(data);
    if (templateContent != null) await _writeTemplate(templateContent);
  }

  @override
  Future<void> resetDefaults() async {
    await _writeData(_defaults());
    await _writeTemplate(defaultTemplate);
  }

  static final _noteName = RegExp(r'^(\d{4}-\d{2}-\d{2})\.md$');

  Future<List<SafDocumentFile>> _noteDocs({String? date}) async {
    final docs = await _saf.list(vaultUri);
    return docs.where((d) {
      if (d.isDir) return false;
      final match = _noteName.firstMatch(d.name);
      return match != null && (date == null || match.group(1) == date);
    }).toList();
  }

  @override
  Future<List<Entry>> entries({String? year, String? month, String? date}) async {
    final docs = await _noteDocs(date: date);
    final out = <Entry>[];
    for (final doc in docs) {
      final day = _noteName.firstMatch(doc.name)!.group(1)!;
      if (year != null && !day.startsWith(year)) continue;
      if (month != null && day.substring(5, 7) != month.padLeft(2, '0')) {
        continue;
      }
      final text = utf8.decode(await _saf.readFileBytes(doc.uri));
      if (text.isEmpty) continue;
      out.add(Entry(
        id: out.length + 1,
        date: day,
        markdown: text,
        fsOnly: false,
      ));
    }
    out.sort((a, b) => b.date.compareTo(a.date));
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
    final existing = await _saf.child(vaultUri, ['$date.md']);
    if (existing != null && !overwrite) throw EntryExistsException();
    final data = await _readData();
    final questions = (data['questions'] as List).cast<Map<String, dynamic>>();
    final template = await templateContent();
    final parsed = DateTime.tryParse(date);
    if (parsed == null) throw ApiException('Invalid date');
    final rendered = renderEntryTemplate(template, parsed, questions, answers);
    await _saf.writeFileBytes(
      vaultUri,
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
      vaultUri,
      '$date.md',
      'text/markdown',
      utf8.encode(markdown),
      overwrite: true,
    );
  }

  @override
  Future<void> deleteEntry(String date) async {
    final doc = await _saf.child(vaultUri, ['$date.md']);
    if (doc == null) throw ApiException('Entry not found');
    await _saf.delete(doc.uri);
  }
}
