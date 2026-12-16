import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:saf/saf.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'package:diurn/api.dart';
import 'package:diurn/format.dart';
import 'package:diurn/form.dart';
import 'package:diurn/journal.dart';
import 'package:diurn/json_codec.dart';
import 'package:diurn/immich/connect_dialog.dart';
import 'package:diurn/immich/immich_store.dart';
import 'package:diurn/lightbox.dart';
import 'package:diurn/local/device_media_store.dart';
import 'package:diurn/local/local_store.dart';
import 'package:diurn/local/motion_photo.dart';
import 'package:diurn/media_screen.dart';
import 'package:diurn/obsidian.dart';
import 'package:diurn/settings.dart';
import 'package:diurn/widgets/timezone_field.dart';

Entry _entry(String date, String note) => Entry(
      id: 1,
      date: date,
      markdown: note,
      fsOnly: false,
    );

class _CachedJournalApi extends Api {
  final freshEntries = Completer<List<Entry>>();
  _CachedJournalApi() : super(LocalStore('content://notes'));

  @override
  Future<List<Entry>> cachedEntries() async =>
      [_entry('2026-01-10', 'Cached note')];

  @override
  Future<List<Entry>> entries({String? year, String? month, String? date}) =>
      freshEntries.future;

  @override
  Future<List<MediaFile>> mediaDays() async => [];

  @override
  Future<List<MediaFile>> cachedMediaFiles({String? date}) async => [];

  @override
  Future<List<MediaFile>> recentMediaFiles() async => [];

  @override
  Future<List<MediaFile>> localRecentMediaFiles() async => [];

  @override
  Future<List<MediaFile>> localMediaDays() async => [];
}

class _EntryApi extends Api {
  final files = [
    _CachedMediaApi.file('2026-01-10'),
    MediaFile(
      name: 'second.jpg',
      path: 'mediastore:second',
      date: '2026-01-10',
      type: 'image',
      hasThumb: true,
    ),
  ];
  _EntryApi() : super(LocalStore('content://notes'));

  @override
  Future<(List<MediaFile>, String, bool)> mediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (files, 'Device gallery', false);

  @override
  Future<(List<MediaFile>, String, bool)> localMediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (files, 'Device gallery', false);
}

class _CachedMediaApi extends Api {
  final freshMedia = Completer<(List<MediaFile>, String, bool)>();
  final bool hasSnapshot;
  _CachedMediaApi({this.hasSnapshot = true})
      : super(LocalStore('content://notes'));

  static MediaFile file(String day) => MediaFile(
        name: 'photo.jpg',
        path: 'mediastore:$day',
        date: day,
        type: 'image',
        hasThumb: true,
      );

  @override
  Future<List<MediaFile>> cachedMediaFiles({String? date}) async =>
      hasSnapshot ? [file('2026-01-10')] : [];

  @override
  Future<List<MediaFile>> recentMediaFiles() async => [file('2026-01-10')];

  @override
  Future<List<MediaFile>> localRecentMediaFiles() async => [file('2026-01-10')];

  @override
  Future<(List<MediaFile>, String, bool)> mediaFiles({
    bool refresh = false,
    String? date,
  }) =>
      freshMedia.future;

  @override
  Future<(List<MediaFile>, String, bool)> localMediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      ([file('2026-01-10')], 'Device gallery', false);

  @override
  Future<List<String>> entryDates() async => [];
}

class _LargeMediaApi extends Api {
  final files = [
    for (var i = 0; i < 5000; i++)
      MediaFile(
        name: 'photo-$i.jpg',
        path: 'mediastore:$i',
        date: i < 2500 ? '2026-01-10' : '2026-01-09',
        type: 'image',
        hasThumb: true,
      ),
  ];
  _LargeMediaApi() : super(LocalStore('content://notes'));

  @override
  Future<List<MediaFile>> cachedMediaFiles({String? date}) async => [];

  @override
  Future<List<MediaFile>> localRecentMediaFiles() async => [];

  @override
  Future<(List<MediaFile>, String, bool)> localMediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (files, 'Device gallery', false);

  @override
  Future<(List<MediaFile>, String, bool)> mediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (files, 'Device + Immich', false);

  @override
  Future<List<String>> entryDates() async => [];
}

class _FormApi extends Api {
  final dates = <String>{'2026-01-10'};
  int entryDateReads = 0;
  int writes = 0;
  _FormApi() : super(LocalStore('content://notes'));

  @override
  Future<FormInfo> form() async =>
      const FormInfo(date: '2026-01-10', questions: []);

  @override
  Future<List<String>> entryDates() async {
    entryDateReads++;
    return dates.toList();
  }

  @override
  Future<(List<MediaFile>, String, bool)> mediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (<MediaFile>[], 'Device gallery', false);

  @override
  Future<(List<MediaFile>, String, bool)> localMediaFiles({
    bool refresh = false,
    String? date,
  }) async =>
      (<MediaFile>[], 'Device gallery', false);

  @override
  Future<String> createEntry(
    String date,
    Map<String, String> answers, {
    bool overwrite = false,
  }) async {
    writes++;
    return 'Saved';
  }
}

class _WriteSaf extends Saf {
  @override
  Future<SafDocumentFile> writeFileBytes(
    String dirUri,
    String name,
    String mime,
    Uint8List data, {
    bool overwrite = false,
    bool append = false,
  }) async =>
      SafDocumentFile(
        uri: '$dirUri/$name',
        name: name,
        isDir: false,
        length: data.length,
        lastModified: 0,
      );
}

void main() {
  setUpAll(tzdata.initializeTimeZones);
  test('filterEntries: query matches body, date, and metadata values', () {
    final entries = [
      _entry('2026-01-10', '---\nrating: 5\n---\nA long walk in the park'),
      _entry('2026-01-11', '---\nrating: 2\n---\nStayed home, read a book'),
      _entry('2026-01-12', 'No frontmatter, mentioned Saturday plans'),
    ];
    expect(filterEntries(entries, query: 'walk').length, 1);
    expect(filterEntries(entries, query: '2026-01-11').length, 1);
    // metadata values are searchable text too
    expect(filterEntries(entries, query: 'saturday').length, 1);
    // multiple tokens: all must match (AND)
    expect(filterEntries(entries, query: 'walk park').length, 1);
    expect(filterEntries(entries, query: 'walk book').length, 0);
    // case-insensitive
    expect(filterEntries(entries, query: 'WALK').length, 1);
  });

  test('filterEntries: exact key=value filters, combined with query', () {
    final entries = [
      _entry('2026-01-10', '---\nrating: 5\n---\nwalk'),
      _entry('2026-01-11', '---\nrating: 2\n---\nwalk'),
    ];
    expect(
        filterEntries(entries, filters: {'rating': '5'}).map((e) => e.date),
        ['2026-01-10']);
    // filter AND query combine
    expect(
        filterEntries(entries,
            query: 'book', filters: {'rating': '5'}).length,
        0);
    // unknown key never matches
    expect(filterEntries(entries, filters: {'mood': 'good'}).length, 0);
  });

  test('local journal cache is scoped to the notes folder', () async {
    final temp = await Directory.systemTemp.createTemp('diurn-journal-cache');
    addTearDown(() => temp.delete(recursive: true));
    await File('${temp.path}/journal_entries.json').writeAsString(
      '{"notesUri":"content://notes","entries":['
      '{"id":1,"date":"2026-01-10",'
      '"rendered_markdown":"Cached note","_fs_only":false}]}',
    );
    final store = LocalStore('content://notes', cacheDirectory: temp);
    final cached = await store.cachedEntries();
    expect(cached.single.date, '2026-01-10');
    expect(cached.single.markdown, 'Cached note');
    final other = LocalStore('content://other', cacheDirectory: temp);
    expect(await other.cachedEntries(), isEmpty);
  });

  test('local writes update the journal snapshot immediately', () async {
    final temp = await Directory.systemTemp.createTemp('diurn-write-cache');
    addTearDown(() => temp.delete(recursive: true));
    await File('${temp.path}/journal_entries.json').writeAsString(
      '{"notesUri":"content://notes","entries":['
      '{"id":1,"date":"2026-01-10",'
      '"rendered_markdown":"Old","_fs_only":false},'
      '{"id":2,"date":"2026-01-09",'
      '"rendered_markdown":"Keep","_fs_only":false}]}',
    );
    final store = LocalStore(
      'content://notes',
      saf: _WriteSaf(),
      cacheDirectory: temp,
    );
    await store.updateEntry('2026-01-10', 'Updated');
    final current = await store.cachedEntries();
    expect(current.firstWhere((e) => e.date == '2026-01-10').markdown,
        'Updated');
    expect(current.any((e) => e.markdown == 'Keep'), isTrue);

    final reopened = LocalStore('content://notes', cacheDirectory: temp);
    expect(
      (await reopened.cachedEntries())
          .firstWhere((e) => e.date == '2026-01-10')
          .markdown,
      'Updated',
    );
  });

  testWidgets('journal paints cached notes while fresh entries load',
      (tester) async {
    final api = _CachedJournalApi();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: JournalScreen(api: api)),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('January 2026'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.widget<Scrollbar>(find.byType(Scrollbar)).interactive, isTrue);
    expect(
      tester.widget<ScrollbarTheme>(find.byType(ScrollbarTheme)).data.mainAxisMargin,
      62,
    );

    api.freshEntries.complete([_entry('2026-02-10', 'Fresh note')]);
    await tester.pumpAndSettle();
    expect(find.text('February 2026'), findsOneWidget);
    expect(find.text('January 2026'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  test('media snapshot is validated against album and day offset', () async {
    final temp = await Directory.systemTemp.createTemp('diurn-media-cache');
    addTearDown(() => temp.delete(recursive: true));
    final file = _CachedMediaApi.file('2026-01-10');
    await File('${temp.path}/media_files.json').writeAsString(
      '{"signature":"camera|0","files":['
      '{"name":"photo.jpg","path":"mediastore:2026-01-10",'
      '"date":"2026-01-10","takenAt":null,"type":"image",'
      '"hasThumb":true}]}',
    );
    final store = DeviceMediaStore(
      () async => const LocalMediaConfig(
        dayOffsetHours: 0,
        albumIds: {'camera'},
      ),
      cacheDirectory: temp,
    );
    expect((await store.cachedFiles()).single.toJson(), file.toJson());

    final changed = DeviceMediaStore(
      () async => const LocalMediaConfig(
        dayOffsetHours: 1,
        albumIds: {'camera'},
      ),
      cacheDirectory: temp,
    );
    expect(await changed.cachedFiles(), isEmpty);
  });

  testWidgets('media paints its snapshot while the library refreshes',
      (tester) async {
    final api = _CachedMediaApi();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MediaScreen(api: api)),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('Saturday, 10 January'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar));
    expect(scrollbar.interactive, isTrue);
    expect(scrollbar.thumbVisibility, isFalse);
    expect(scrollbar.trackVisibility, isFalse);
    final scrollbarTheme = tester.widget<ScrollbarTheme>(
      find.byType(ScrollbarTheme),
    );
    expect(scrollbarTheme.data.mainAxisMargin, 48);
    expect(scrollbarTheme.data.thickness?.resolve({WidgetState.dragged}), 16);
    expect(scrollbarTheme.data.thickness?.resolve(<WidgetState>{}), 10);

    api.freshMedia.complete((
      [_CachedMediaApi.file('2026-02-10')],
      'Device gallery',
      false,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Tuesday, 10 February'), findsOneWidget);
    expect(find.text('Saturday, 10 January'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('media shows recent items during a cold full-library scan',
      (tester) async {
    final api = _CachedMediaApi(hasSnapshot: false);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MediaScreen(api: api)),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('Saturday, 10 January'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    api.freshMedia.complete((<MediaFile>[], 'Device gallery', false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('No media found in the selected albums\n\n'
        'Pull down to refresh or change albums in Settings'), findsOneWidget);
  });

  testWidgets('large libraries stay virtualized with inline day separators',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MediaScreen(api: _LargeMediaApi())),
    ));
    await tester.pump();
    await tester.pump();
    final list = tester.widget<SliverVariedExtentList>(
      find.byType(SliverVariedExtentList),
    );
    expect((list.delegate as SliverChildBuilderDelegate).childCount, 1001);
    expect(find.byType(SliverGrid), findsNothing);
    expect(find.text('Saturday, 10 January'), findsOneWidget);

    final context = tester.element(find.byType(CustomScrollView));
    final controller = PrimaryScrollController.of(context);
    final rowExtent = list.itemExtentBuilder(
      1,
      const SliverLayoutDimensions(
        scrollOffset: 0,
        precedingScrollExtent: 0,
        viewportMainAxisExtent: 600,
        crossAxisExtent: 768,
      ),
    )!;
    controller.jumpTo(500 * rowExtent);
    await tester.pump();
    await tester.pump();
    // Pinned current-day title plus the inline separator between the days.
    expect(find.text('Friday, 9 January'), findsNWidgets(2));

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    expect(find.text('Friday, 9 January'), findsOneWidget);
    expect(find.byType(SliverVariedExtentList), findsOneWidget);
  });

  test('local media config persists selected albums', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalStore('content://notes');
    var config = await store.mediaConfig();
    expect(config.albumIds, isNull);

    final settings = await store.settings();
    await store.saveSettings({
      ...settings['profile'] as Map<String, dynamic>,
      'local_media_albums': ['camera', 'screenshots'],
      'day_offset_hours': 3,
    }, []);
    config = await store.mediaConfig();
    expect(config.albumIds, {'camera', 'screenshots'});
    expect(config.dayOffsetHours, 3);
  });

  testWidgets('Settings save persists local media choices', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalStore('content://notes');
    final initial = await store.settings();
    await store.saveSettings({
      ...initial['profile'] as Map<String, dynamic>,
      'local_media_scope': 'selected',
      'local_media_albums': ['camera'],
    }, []);
    final saveTrigger = ValueNotifier<int>(0);
    addTearDown(saveTrigger.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsScreen(
          api: Api(store),
          saveTrigger: saveTrigger,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('1 album selected'), findsOneWidget);

    // Change storage behind the form's back: saving must write the choices
    // held by the form, not silently retain the older persisted values.
    await store.resetDefaults();
    saveTrigger.value++;
    await tester.pumpAndSettle();
    final config = await store.mediaConfig();
    expect(config.albumIds, {'camera'});
  });

  testWidgets('Today refresh clears deleted entries before saving',
      (tester) async {
    final api = _FormApi();
    final refresh = ValueNotifier<int>(0);
    final save = ValueNotifier<int>(0);
    addTearDown(refresh.dispose);
    addTearDown(save.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FormScreen(
          api: api,
          refreshSignal: refresh,
          saveTrigger: save,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(api.entryDateReads, 1);

    api.dates.clear(); // deleted through Journal while Today stayed mounted
    refresh.value++;
    await tester.pumpAndSettle();
    expect(api.entryDateReads, 2);
    save.value++;
    await tester.pumpAndSettle();
    expect(api.writes, 1);
    expect(find.text('Overwrite existing entry?'), findsNothing);
  });

  testWidgets('empty Immich form shows validation without framework errors',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      home: ImmichConnectDialog(
        onConnect: (_, _) async => calls++,
      ),
    ));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    expect(find.text('Server URL and API key are required'), findsOneWidget);
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('entry view loads every media item for its date', (tester) async {
    final api = _EntryApi();
    await tester.pumpWidget(MaterialApp(
      home: EntryScreen(
        api: api,
        entry: _entry('2026-01-10', 'Note'),
        media: [api.files.first],
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final strip = tester.widget<MediaStrip>(find.byType(MediaStrip));
    expect(strip.files.length, 2);
  });

  test('local entry template renders date and question variables', () {
    final questions = [
      {
        'identifier': 'Q1',
        'question': 'What happened?',
        'answer_prompt': '',
        'asked': true,
      },
      {
        'identifier': 'Q2',
        'question': 'Mood?',
        'answer_prompt': 'short',
        'asked': false,
      },
    ];
    final out = renderEntryTemplate(
      '---\ndayOfWeek: \$date("dddd")\ndate: \$date("yyyy-MM-dd")\n---\n'
      '{Q1.question}: {Q1.answer}\n{Q2.asked} {Q2.prompt} {Q1.missing} {Q9.answer}',
      DateTime(2026, 1, 10),
      questions,
      {'Q1': 'A long walk'},
    );
    expect(out, contains('dayOfWeek: Saturday'));
    expect(out, contains('date: 2026-01-10'));
    expect(out, contains('What happened?: A long walk'));
    expect(out, contains('false short {Q1.missing} {Q9.answer}'));
  });

  test('template date formatting handles quoted literals and short years', () {
    final d = DateTime(2026, 1, 5);
    expect(formatTemplateDate(d, "d.M.yy 'day' ddd"), '5.1.26 day Mon');
    expect(formatTemplateDate(d, 'MMMM d, yyyy'), 'January 5, 2026');
  });

  test('friendly date formatting', () {
    expect(monthTitle('2026-01'), 'January 2026');
    expect(monthTitle('2026-12'), 'December 2026');
    expect(monthTitle('Undated'), 'Undated');
    expect(ordinalSuffix(1), 'st');
    expect(ordinalSuffix(2), 'nd');
    expect(ordinalSuffix(3), 'rd');
    expect(ordinalSuffix(4), 'th');
    expect(ordinalSuffix(11), 'th');
    expect(ordinalSuffix(12), 'th');
    expect(ordinalSuffix(13), 'th');
    expect(ordinalSuffix(21), 'st');
    expect(ordinalSuffix(22), 'nd');
    expect(ordinalSuffix(23), 'rd');
    expect(ordinalSuffix(30), 'th');
    expect(ordinalSuffix(31), 'st');
    // 2026-01-10 is a Saturday
    expect(longDate('2026-01-10'), 'Sat, 10 Jan 2026');
    expect(dayTitle('2026-01-10'), 'Saturday, 10 January');
    expect(dayTitle('Undated'), 'Undated');
    expect(timeLabel('2026-01-10 01:42'), '1:42 AM');
    expect(timeLabel('2026-01-10 13:05'), '1:05 PM');
    expect(timeLabel('2026-01-10 00:00'), '12:00 AM');
    expect(timeLabel('2026-01-10 12:00'), '12:00 PM');
    expect(timeLabel(null), '');
    expect(timeLabel('date-only'), '');
    // capture date comes from takenAt, not the offset-bucketed journal date
    expect(whenLabel('2026-01-10 03:41', '2026-01-09'),
        'Sat, 10 Jan 2026, 3:41 AM');
    // no capture time: fall back to the journal date
    expect(whenLabel(null, '2026-01-10'), 'Sat, 10 Jan 2026');
    expect(whenLabel(null, null), '');
  });

  test('friendly storage labels decode SAF paths', () {
    expect(
      friendlyStorageLocation(
        'content://com.android.externalstorage.documents/tree/'
        'primary%3AObsidianVaults%2FGroundZero%2FDailies',
      ),
      'Internal storage/ObsidianVaults/GroundZero/Dailies',
    );
    expect(
      friendlyStorageLocation(
        'content://com.android.externalstorage.documents/tree/ABCD-1234%3ANotes',
      ),
      'SD card (ABCD-1234)/Notes',
    );
  });

  test('Obsidian links use vault-relative files when detectable', () {
    final uri = obsidianEntryUri(
      'content://com.android.externalstorage.documents/tree/'
      'primary%3AObsidianVaults%2FGroundZero%2FF1%20Everything%2FDailies',
      '2026-12-05',
    )!;
    expect(uri.scheme, 'obsidian');
    expect(uri.host, 'open');
    expect(uri.queryParameters['vault'], 'GroundZero');
    expect(uri.queryParameters['file'],
        'F1 Everything/Dailies/2026-12-05');
    expect(uri.toString(), contains('F1%20Everything%2FDailies'));
    expect(uri.toString(), isNot(contains('+')));

    final fallback = obsidianEntryUri(
      'content://com.android.externalstorage.documents/tree/primary%3ANotes',
      '2026-12-05',
    )!;
    expect(fallback.queryParameters['path'],
        '/storage/emulated/0/Notes/2026-12-05.md');
  });

  test('Obsidian wikilinks become encoded Markdown links', () {
    final linked = obsidianMarkdownLinks(
      'See [[Project Notes]] and [[Folder/Plan|the plan]].',
      'content://com.android.externalstorage.documents/tree/'
      'primary%3AObsidianVaults%2FGroundZero%2FDailies',
    );
    expect(
      linked,
      contains(
        '[Project Notes](obsidian://open?vault=GroundZero&file=Project%20Notes)',
      ),
    );
    expect(
      linked,
      contains(
        '[the plan](obsidian://open?vault=GroundZero&file=Folder%2FPlan)',
      ),
    );
  });

  test('timezone options include numeric UTC offsets', () {
    expect(formatUtcOffset(Duration.zero), 'UTC+00:00');
    expect(formatUtcOffset(const Duration(hours: 5, minutes: 45)),
        'UTC+05:45');
    expect(formatUtcOffset(const Duration(minutes: -90)), 'UTC-01:30');
    expect(timezoneOptionLabel('UTC'), 'UTC+00:00 · UTC');
  });

  test('Immich maps and paginates assets without exposing credentials', () async {
    final bodies = <String>[];
    final store = ImmichStore(
      'https://immich.test',
      'secret-key',
      client: MockClient((request) async {
        bodies.add(request.body);
        final second = request.body.contains('"page":2');
        return http.Response(jsonEncode({
          'assets': {
            'items': [
              {
                'id': second ? 'video-id' : 'image-id',
                'originalFileName': second ? 'clip.mp4' : 'photo.jpg',
                'localDateTime': '2026-01-10T01:30:00',
                'type': second ? 'VIDEO' : 'IMAGE',
                'isOffline': false,
                'isTrashed': false,
              },
            ],
            'nextPage': second ? null : '2',
            'nextCursor': null,
          },
        }), 200);
      }),
    );
    final files = await store.files(dayOffsetHours: 2);
    expect(files.map((file) => file.type), ['image', 'video']);
    expect(files.first.date, '2026-01-09');
    expect(files.first.takenAt, '2026-01-10 01:30');
    expect(bodies.length, 2);
    expect(store.thumbnailUrl('immich:image-id'),
        'https://immich.test/api/assets/image-id/thumbnail?size=thumbnail');
    expect(store.originalUrl('immich:image-id'), isNot(contains('secret-key')));
    expect(store.playbackUrl('immich:video-id'), isNot(contains('secret-key')));
    expect(store.headersFor(store.originalUrl('immich:image-id'))['x-api-key'],
        'secret-key');
  });

  test('Immich motion photos hide companions and keep playback metadata',
      () async {
    final store = ImmichStore(
      'https://immich.test',
      'secret-key',
      client: MockClient((request) async => http.Response(jsonEncode({
        'assets': {
          'items': [
            {
              'id': 'still-id',
              'originalFileName': 'PXL_20260110_013000.MP.jpg',
              'localDateTime': '2026-01-10T01:30:00',
              'type': 'VIDEO',
              'visibility': 'timeline',
              'livePhotoVideoId': 'motion-id',
            },
            {
              'id': 'motion-id',
              'originalFileName': 'PXL_20260110_013000.MP.jpg',
              'localDateTime': '2020-01-01T00:00:00',
              'type': 'VIDEO',
              'visibility': 'hidden',
            },
          ],
          'nextPage': null,
          'nextCursor': null,
        },
      }), 200)),
    );
    final files = await store.files(dayOffsetHours: 0);
    expect(files, hasLength(1));
    expect(files.single.isImage, isTrue);
    expect(files.single.isVideo, isFalse);
    expect(files.single.isMotionPhoto, isTrue);
    expect(files.single.motionVideoId, 'motion-id');
    final playback =
        await Api(LocalStore('content://notes'), immich: store)
            .motionMediaUrl(files.single);
    expect(playback.url, contains('/assets/motion-id/video/playback'));
    expect(playback.headers['x-api-key'], 'secret-key');
  });

  test('motion merge uses local chronology and retains remote playback', () {
    final merged = mergeMediaLocalFirst(
      [
        MediaFile(
          name: 'PXL_20260110_013000.MP.jpg',
          path: 'mediastore:1',
          date: '2026-01-10',
          takenAt: '2026-01-10 01:30',
          type: 'image',
          hasThumb: true,
        ),
      ],
      [
        MediaFile(
          name: 'PXL_20260110_013000.MP.jpg',
          path: 'immich:1',
          date: '2020-01-01',
          takenAt: '2020-01-01 00:00',
          type: 'image',
          hasThumb: true,
          motionVideoId: 'motion-id',
        ),
      ],
    );
    expect(merged, hasLength(1));
    expect(merged.single.path, 'mediastore:1');
    expect(merged.single.date, '2026-01-10');
    expect(merged.single.motionVideoId, 'motion-id');
  });

  test('motion photo extraction returns only the embedded MP4', () {
    final mp4 = Uint8List.fromList([
      0, 0, 0, 24,
      ...ascii.encode('ftypisom'),
      ...List.filled(12, 0),
      ...ascii.encode('mdat'),
      1, 2, 3, 4,
    ]);
    final jpeg = Uint8List.fromList([
      0xff, 0xd8, 1, 2, 3, 0xff, 0xd9,
      ...mp4,
    ]);
    final extracted = extractMotionPhotoVideo(jpeg);
    expect(extracted, isNotNull);
    expect(extracted!.length, mp4.length);
    expect(String.fromCharCodes(extracted, 4, 12), 'ftypisom');
    expect(extractMotionPhotoVideo(Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9])),
        isNull);
  });

  test('Immich merge prefers local duplicates and keeps undated items', () {
    MediaFile media(String path, {String? taken}) => MediaFile(
          name: 'photo.jpg',
          path: path,
          date: '2026-01-10',
          takenAt: taken,
          type: 'image',
          hasThumb: true,
        );
    final merged = mergeMediaLocalFirst(
      [media('mediastore:1', taken: '2026-01-10 10:00'), media('local:2')],
      [media('immich:1', taken: '2026-01-10 10:00'), media('immich:2')],
    );
    expect(merged.length, 3);
    expect(merged.any((file) => file.path == 'mediastore:1'), isTrue);
    expect(merged.any((file) => file.path == 'immich:1'), isFalse);
  });

  test('large local-first merge works across the isolate boundary', () async {
    MediaFile media(int i, String prefix) => MediaFile(
          name: 'photo-$i.jpg',
          path: '$prefix:$i',
          date: '2026-01-10',
          takenAt: '2026-01-10 10:00',
          type: 'image',
          hasThumb: true,
        );
    final merged = await mergeMediaLocalFirstAsync(
      [for (var i = 0; i < 1500; i++) media(i, 'mediastore')],
      [for (var i = 0; i < 1500; i++) media(i, 'immich')],
    );
    expect(merged, hasLength(1500));
    expect(merged.every((file) => file.path.startsWith('mediastore:')), isTrue);
  });

  test('large media JSON decodes through the background codec', () async {
    final text = jsonEncode({
      'files': List.generate(12000, (i) => {'id': i, 'name': 'photo-$i.jpg'}),
    });
    expect(text.length, greaterThan(256 * 1024));
    final decoded = await decodeJson(text) as Map<String, dynamic>;
    expect((decoded['files'] as List).length, 12000);
  });

  test('media classification', () {
    expect(isVideo('/x/clip.MP4'), isTrue);
    expect(isImage('/x/pic.PNG'), isTrue);
    expect(isMedia('/x/notes.txt'), isFalse);
    expect(isMedia('/x/noext'), isFalse);
    expect(Api(LocalStore('content://notes')).thumbUrl('mediastore:1'),
        'mediastore:1?thumb=320');
  });

  test('frontmatter split (port of frontmatter.ts)', () {
    final (fm, body) = parseFrontmatter(
        '---\nweight: 2\nrating: 3\nday: Saturday\n---\n\n### Question\n- answer');
    expect(fm, {'weight': '2', 'rating': '3', 'day': 'Saturday'});
    expect(body, '\n### Question\n- answer');

    final (empty, plain) = parseFrontmatter('no frontmatter here');
    expect(empty, isEmpty);
    expect(plain, 'no frontmatter here');
  });

  test('Entry parses cached JSON', () {
    final e = Entry.fromJson({
      'id': -3,
      'date': '2026-10-17',
      'rendered_markdown': 'note',
      '_fs_only': true,
    });
    expect(e.fsOnly, isTrue);
    expect(e.id, -3);
  });
}
