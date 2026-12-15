import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'lightbox.dart';
import 'obsidian.dart';
import 'widgets/entry_date_picker.dart';

/// Today tab: render template answers into a local {date}.md note.
class FormScreen extends StatefulWidget {
  final Api api;
  final ValueListenable<int>? refreshSignal;

  /// FAB Write on the Today tab — triggers the form save.
  final ValueListenable<int>? saveTrigger;

  /// Shown when the profile has no questions.
  final VoidCallback? onOpenSettings;
  final VoidCallback? onSaved;
  const FormScreen({
    super.key,
    required this.api,
    this.refreshSignal,
    this.saveTrigger,
    this.onOpenSettings,
    this.onSaved,
  });

  @override
  State<FormScreen> createState() => _FormScreenState();
}

class _FormScreenState extends State<FormScreen> {
  late Future<FormInfo> _future;
  final _answers = <String, TextEditingController>{};
  bool _saving = false;
  String? _error;
  String? _savedDate;

  /// Latest loaded form — the FAB save trigger needs the current date.
  FormInfo? _info;

  /// Chosen entry day (null = the local offset-adjusted today).
  String? _date;
  List<MediaFile> _dayMedia = const [];
  String? _mediaRequest;
  Set<String> _entryDates = const {};

  @override
  void initState() {
    super.initState();
    _future = _loadForm();
    _loadEntryDates();
    widget.refreshSignal?.addListener(_reload);
    widget.saveTrigger?.addListener(_onSaveTrigger);
  }

  /// form() futures that get replaced by a refresh while still pending would
  /// log unhandled exceptions — attach a no-op listener; FutureBuilder
  /// surfaces the error for the live future.
  Future<FormInfo> _loadForm() {
    final f = widget.api.form();
    // no-op listener so an orphaned future (refresh while pending) doesn't
    // log unhandled exceptions; FutureBuilder handles the live one's error
    f.then<void>((_) {}, onError: (_) {});
    f.then((info) {
      if (mounted) _loadDayMedia(_date ?? info.date);
    }, onError: (_) {});
    return f;
  }

  void _onSaveTrigger() {
    final info = _info;
    if (info == null || _saving || _savedDate != null) return;
    _save(_date ?? info.date);
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _future = _loadForm();
    });
    _loadEntryDates();
  }

  Future<void> _loadEntryDates() async {
    try {
      // Calendar dots + the pre-save overwrite warning.
      final dates = await widget.api.entryDates();
      if (!mounted) return;
      setState(() => _entryDates = dates.toSet());
    } catch (_) {
      // local storage still guards conflicts if this prefetch fails
    }
  }

  /// Only the selected day's media — the strip needs every file for that
  /// day, not one cover per day and not the whole library.
  Future<void> _loadDayMedia(String date) async {
    _mediaRequest = date;
    var completed = false;
    final full = widget.api.mediaFiles(date: date);
    full.then<void>((_) => completed = true, onError: (_) {});
    try {
      final (local, _, _) = await widget.api.localMediaFiles(date: date);
      if (!completed && mounted && _mediaRequest == date) {
        setState(() => _dayMedia = local);
      }
    } catch (_) {
      // Immich-only libraries are handled by the merged request.
    }
    try {
      final (files, _, _) = await full;
      if (!mounted || _mediaRequest != date) return;
      setState(() => _dayMedia = files);
    } catch (_) {
      // media strip is cosmetic — the form must still work without it
    }
  }

  Future<void> _pickDate(String current) async {
    final picked = await showEntryDatePicker(
      context,
      initialDate: DateTime.tryParse(current) ?? DateTime.now(),
      entryDates: _entryDates,
    );
    if (picked == null || !mounted) return;
    final date =
        '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}';
    if (date == current) return;
    setState(() {
      _date = date;
      _savedDate = null;
      for (final c in _answers.values) {
        c.clear();
      }
    });
    await _loadDayMedia(date);
  }

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_reload);
    widget.saveTrigger?.removeListener(_onSaveTrigger);
    for (final c in _answers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<bool?> _confirmOverwrite(String date) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Overwrite existing entry?'),
        content: Text(
          'A note for $date already exists. Saving will replace its previous '
          'content with the answers in this form. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Overwrite'),
          ),
        ],
      ),
    );
  }

  Future<void> _save(String date, {bool overwrite = false}) async {
    // Warn BEFORE the request when the locally known entry dates include the
    // selected day. Local storage also guards externally created notes.
    if (!overwrite && _entryDates.contains(date)) {
      if (await _confirmOverwrite(date) != true) return;
      overwrite = true;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final answers = {
      for (final e in _answers.entries)
        if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
    };
    try {
      await widget.api.createEntry(date, answers, overwrite: overwrite);
      if (!mounted) return;
      setState(() {
        _savedDate = date;
        _saving = false;
        _entryDates = {..._entryDates, date};
      });
      widget.onSaved?.call();
    } on EntryExistsException {
      if (!mounted) return;
      setState(() => _saving = false);
      if (await _confirmOverwrite(date) == true) {
        await _save(date, overwrite: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<FormInfo>(
      future: _future,
      builder: (context, snap) {
        if (snap.hasError) {
          final msg = '${snap.error}';
          final noQuestions = msg.contains('No questions configured');
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.help_outline_outlined,
                    size: 48,
                    color:
                        Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4)),
                const SizedBox(height: 12),
                Text(
                  noQuestions
                      ? 'No questions configured yet.\nAdd them in Settings → Notes.'
                      : msg,
                  textAlign: TextAlign.center,
                ),
                if (noQuestions) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: widget.onOpenSettings,
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('Open settings'),
                  ),
                ],
              ],
            ),
          );
        }
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final info = snap.data!;
        _info = info;
        final selected = _date ?? info.date;
        final dayMedia = _dayMedia;
        if (_savedDate == selected) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.check_circle_outline,
                    size: 56, color: Colors.green),
                const SizedBox(height: 12),
                Text('Note saved for $_savedDate'),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => setState(() {
                    _savedDate = null;
                    _date = null;
                    for (final c in _answers.values) {
                      c.clear();
                    }
                  }),
                  child: const Text('Write again'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => openEntryInObsidian(
                      context, widget.api.notesUri, _savedDate!),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open in Obsidian'),
                ),
              ],
            ),
          );
        }
        for (final q in info.questions) {
          _answers.putIfAbsent(q.identifier, () => TextEditingController());
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Text(
                  selected,
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.7)),
                ),
                IconButton(
                  icon: const Icon(Icons.calendar_month_outlined),
                  tooltip: 'Choose day',
                  onPressed: () => _pickDate(selected),
                ),
                IconButton(
                  icon: const Icon(Icons.open_in_new),
                  tooltip: 'Open in Obsidian',
                  onPressed: () => openEntryInObsidian(
                      context, widget.api.notesUri, selected),
                ),
              ],
            ),
            if (dayMedia.isNotEmpty) ...[
              MediaStrip(api: widget.api, files: dayMedia),
              const SizedBox(height: 16),
            ],
            for (final q in info.questions) ...[
              Text(q.question,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              TextField(
                controller: _answers[q.identifier],
                minLines: 2,
                maxLines: 8,
                enabled: !_saving,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (_saving) const LinearProgressIndicator(),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Colors.redAccent)),
            ],
          ],
        );
      },
    );
  }
}
