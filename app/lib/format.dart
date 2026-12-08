/// Friendly date formatting for titles, headers, and captions.
/// English-only, no intl dependency. ponytail: swap to the intl package
/// if localization ever matters.
library;

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
];

DateTime? _parseYmd(String s) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
  if (m == null) return null;
  return DateTime(
    int.parse(m.group(1)!),
    int.parse(m.group(2)!),
    int.parse(m.group(3)!),
  );
}

/// Human-readable label for an Android SAF tree URI.
String friendlyStorageLocation(String uri) {
  try {
    final segments = Uri.parse(uri).pathSegments;
    final treeIndex = segments.indexOf('tree');
    if (treeIndex < 0 || treeIndex + 1 >= segments.length) return uri;
    final tree = segments[treeIndex + 1];
    final colon = tree.indexOf(':');
    if (colon < 0) return tree;
    final volume = tree.substring(0, colon);
    final path = tree.substring(colon + 1);
    final label = volume == 'primary' ? 'Internal storage' : 'SD card ($volume)';
    return path.isEmpty ? label : '$label/$path';
  } catch (_) {
    return uri;
  }
}

/// "2026-01" → "January 2026" (journal month group headers).
String monthTitle(String yearMonth) {
  final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(yearMonth);
  if (m == null) return yearMonth;
  final mo = int.tryParse(m.group(2)!);
  if (mo == null || mo < 1 || mo > 12) return yearMonth;
  return '${_months[mo - 1]} ${m.group(1)}';
}

/// .NET-style date tokens used by entry templates: d/dd/ddd/dddd,
/// M/MM/MMM/MMMM, yy/yyyy. Quoted text is literal; backslash escapes it.
String formatTemplateDate(DateTime date, String format) {
  final out = StringBuffer();
  var i = 0;
  while (i < format.length) {
    final c = format[i];
    if (c == '\\' && i + 1 < format.length) {
      out.write(format[i + 1]);
      i += 2;
      continue;
    }
    if (c == "'") {
      final end = format.indexOf("'", i + 1);
      if (end == -1) {
        out.write(c);
        i++;
      } else {
        out.write(format.substring(i + 1, end));
        i = end + 1;
      }
      continue;
    }
    var run = 1;
    while (i + run < format.length && format[i + run] == c) {
      run++;
    }
    final token = format.substring(i, i + run);
    final day2 = date.day.toString().padLeft(2, '0');
    final month2 = date.month.toString().padLeft(2, '0');
    out.write(switch ((c, run)) {
      ('d' || 'D', 1) => '${date.day}',
      ('d' || 'D', 2) => day2,
      ('d' || 'D', 3) => _weekdays[date.weekday - 1].substring(0, 3),
      ('d' || 'D', >= 4) => _weekdays[date.weekday - 1],
      ('M', 1) => '${date.month}',
      ('M', 2) => month2,
      ('M', 3) => _months[date.month - 1].substring(0, 3),
      ('M', >= 4) => _months[date.month - 1],
      ('y', 1 || 2) => (date.year % 100).toString().padLeft(2, '0'),
      ('y', _) => '${date.year}',
      _ => token,
    });
    i += run;
  }
  return out.toString();
}

/// Render the same placeholders as the server: $date("...") plus
/// {Q1.answer/question/asked/prompt}. Unknown variables stay literal.
String renderEntryTemplate(
  String template,
  DateTime date,
  List<Map<String, dynamic>> questions,
  Map<String, String> answers,
) {
  var rendered = template.replaceAllMapped(
    RegExp(r'\$date\("([^"]*)"\)'),
    (m) => formatTemplateDate(date, m.group(1)!),
  );
  final byId = {
    for (final q in questions) q['identifier'] as String: q,
  };
  rendered = rendered.replaceAllMapped(
    RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\.(answer|question|asked|prompt)\}'),
    (m) {
      final q = byId[m.group(1)];
      if (q == null) return m.group(0)!;
      return switch (m.group(2)) {
        'answer' => answers[m.group(1)] ?? '',
        'question' => q['question'] as String? ?? '',
        'asked' => '${q['asked'] != false}',
        'prompt' => q['answer_prompt'] as String? ?? '',
        _ => m.group(0)!,
      };
    },
  );
  return rendered;
}

/// English ordinal suffix: 1st, 2nd, 3rd, 4th… 11th/12th/13th, 21st, 22nd…
String ordinalSuffix(int day) {
  if (day % 100 >= 11 && day % 100 <= 13) return 'th';
  return switch (day % 10) {
    1 => 'st',
    2 => 'nd',
    3 => 'rd',
    _ => 'th',
  };
}

/// "2026-01-10" → "Sat, 10 Jan 2026" (entry screen app bar, lightbox).
String longDate(String ymd) {
  final d = _parseYmd(ymd);
  if (d == null) return ymd;
  final wd = _weekdays[d.weekday - 1].substring(0, 3);
  return '$wd, ${d.day} ${_months[d.month - 1].substring(0, 3)} ${d.year}';
}

/// "2026-01-10" → "Saturday, 10 January" (media day headers).
String dayTitle(String ymd) {
  final d = _parseYmd(ymd);
  if (d == null) return ymd;
  final wd = _weekdays[d.weekday - 1];
  return '$wd, ${d.day} ${_months[d.month - 1]}';
}

/// "2026-01-10 01:42" (server takenAt) → "1:42 AM"; null → ''.
String timeLabel(String? takenAt) {
  if (takenAt == null) return '';
  final m = RegExp(r'^\d{4}-\d{2}-\d{2} (\d{2}):(\d{2})$').firstMatch(takenAt);
  if (m == null) return '';
  var h = int.parse(m.group(1)!);
  final min = m.group(2)!;
  final ampm = h < 12 ? 'AM' : 'PM';
  h = h % 12;
  if (h == 0) h = 12;
  return '$h:$min $ampm';
}

/// Lightbox date+time: the ACTUAL capture moment — takenAt's own date, not
/// the journal-bucketed day — falling back to the journal date when no
/// capture time is known. E.g. takenAt '2026-01-10 03:41' with journal date
/// '2026-01-09' (offset 7) → 'Sat, 10 Jan 2026, 3:41 AM'.
String whenLabel(String? takenAt, String? date) {
  if (takenAt != null && takenAt.length >= 10) {
    final d = longDate(takenAt.substring(0, 10));
    final t = timeLabel(takenAt);
    return t.isEmpty ? d : '$d, $t';
  }
  if (date != null) return longDate(date);
  return '';
}
