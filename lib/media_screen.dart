import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'format.dart';
import 'journal.dart';
import 'lightbox.dart';
import 'widgets/loading_image.dart';
import 'widgets/app_scrollbar.dart';
import 'widgets/sticky_header.dart';

/// Media tab: MediaStore assets grouped by capture day, newest first.
class MediaScreen extends StatefulWidget {
  final Api api;
  final ValueListenable<int>? refreshSignal;

  /// Grid density percent (50-200); 100 = the default tile size.
  final ValueListenable<int>? gridScale;
  final VoidCallback? onOpenSettings;
  const MediaScreen({
    super.key,
    required this.api,
    this.refreshSignal,
    this.gridScale,
    this.onOpenSettings,
  });

  @override
  State<MediaScreen> createState() => _MediaScreenState();
}

class _MediaScreenState extends State<MediaScreen> {
  late Future<(List<MediaFile>, String, bool, List<String>)> _files;
  final _scrollController = ScrollController();

  /// last completed load — reloads keep existing tiles visible
  (List<MediaFile>, String, bool, List<String>)? _lastData;

  /// One virtualized list. Every item is present; only visible rows build.
  List<MediaFile>? _layoutSource;
  List<_MediaRow> _rows = [];
  int _columns = 0;
  double _tileExtent = 0;
  String _currentDay = '';

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateVisibleDay);
    _files = _load(useCache: true);
    widget.refreshSignal?.addListener(_reload);
    widget.gridScale?.addListener(_onScale);
  }

  void _onScale() {
    if (mounted) setState(() {});
  }

  int _rowIndexForOffset() {
    if (_rows.isEmpty || _tileExtent <= 0) return 0;
    final offset =
        _scrollController.hasClients ? _scrollController.offset : 0.0;
    final index = offset < 0 ? 0 : (offset / (_tileExtent + 8)).floor();
    return index.clamp(0, _rows.length - 1).toInt();
  }

  void _updateVisibleDay() {
    if (_rows.isEmpty || !mounted) return;
    final day = _rows[_rowIndexForOffset()].day;
    if (day != _currentDay) setState(() => _currentDay = day);
  }

  void _layoutFiles(List<MediaFile> files, int columns, double tileExtent) {
    if (identical(files, _layoutSource) &&
        columns == _columns &&
        tileExtent == _tileExtent) {
      return;
    }
    final rows = <_MediaRow>[];
    var index = 0;
    while (index < files.length) {
      final day = files[index].date ?? 'Undated';
      var dayEnd = index + 1;
      while (dayEnd < files.length &&
          (files[dayEnd].date ?? 'Undated') == day) {
        dayEnd++;
      }
      while (index < dayEnd) {
        final end = index + columns < dayEnd ? index + columns : dayEnd;
        rows.add(_MediaRow(day, index, end));
        index = end;
      }
    }
    _layoutSource = files;
    _columns = columns;
    _tileExtent = tileExtent;
    _rows = rows;
    _currentDay = rows[_rowIndexForOffset()].day;
  }

  int get _scale => widget.gridScale?.value ?? 100;

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_reload);
    widget.gridScale?.removeListener(_onScale);
    _scrollController.removeListener(_updateVisibleDay);
    _scrollController.dispose();
    super.dispose();
  }

  Future<(List<MediaFile>, String, bool, List<String>)> _load({
    bool refresh = false,
    bool useCache = false,
  }) async {
    var completed = false;
    final full = Future.wait([
      widget.api.mediaFiles(refresh: refresh),
      widget.api.entryDates(),
    ]);
    full.then<void>((_) => completed = true, onError: (_) {});

    void publishPreview(List<MediaFile> files) {
      if (completed || !mounted || files.isEmpty) return;
      _lastData = (
        files,
        'Device gallery',
        true,
        _lastData?.$4 ?? const <String>[],
      );
      setState(() {});
    }

    try {
      if (useCache) {
        final cached = await widget.api.cachedMediaFiles();
        publishPreview(cached);
        if (cached.isEmpty) {
          publishPreview(await widget.api.localRecentMediaFiles());
        }
      }
      // Immich may be slow or offline. Paint the complete device library
      // first; the shared scan also feeds the merged request above.
      final (local, _, _) = await widget.api.localMediaFiles(refresh: refresh);
      publishPreview(local);
    } catch (_) {
      // Immich-only libraries and permission failures are handled by full.
    }
    final results = await full;
    final (files, folder, scanning) = results[0] as (List<MediaFile>, String, bool);
    final dates = results[1] as List<String>;
    return (files, folder, scanning, dates);
  }

  Future<void> _reload({bool refresh = false}) async {
    setState(() {
      _files = _load(refresh: refresh);
    });
    await _files;
  }

  /// Open the note for [day] — fetched on demand, so the media list only
  /// carries the set of days that have an entry.
  Future<void> _openEntry(String day) async {
    try {
      final entries = await widget.api.entries(date: day);
      if (entries.isEmpty || !mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => EntryScreen(
          api: widget.api,
          entry: entries.first,
          media: _lastData?.$1.where((f) => f.date == day).toList() ?? const [],
          onChanged: _reload,
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open the entry: $e')),
      );
    }
  }

  Widget _mediaTile(
    List<MediaFile> files,
    int index,
    bool scanning,
  ) {
    final file = files[index];
    return InkWell(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => MediaViewerScreen(
          api: widget.api,
          files: files,
          initialIndex: index,
        ),
      )),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (file.hasThumb)
              LoadingImage(
                url: widget.api.thumbUrl(file.path),
                headers: widget.api.mediaHeaders(
                  widget.api.thumbUrl(file.path),
                ),
              )
            else if (file.isImage)
              scanning
                  ? const ShimmerBox()
                  : LoadingImage(
                      url: widget.api.mediaUrl(file.path),
                      headers: widget.api.mediaHeaders(
                        widget.api.mediaUrl(file.path),
                      ),
                    )
            else
              ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: const Icon(Icons.movie_outlined, size: 40),
              ),
            if (file.isMotionPhoto)
              const Positioned(
                top: 6,
                right: 6,
                child: Icon(
                  Icons.motion_photos_on_rounded,
                  size: 24,
                  color: Colors.white,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
                ),
              ),
            if (file.isVideo)
              const Center(
                child: Icon(
                  Icons.play_circle_fill,
                  size: 44,
                  color: Colors.white70,
                  shadows: [Shadow(color: Colors.black38, blurRadius: 8)],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _stateScroll(Widget child) => CustomScrollView(
        primary: true,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [SliverFillRemaining(hasScrollBody: false, child: child)],
      );

  @override
  Widget build(BuildContext context) {
    return PrimaryScrollController(
      controller: _scrollController,
      child: AppScrollbar(
        child: RefreshIndicator(
      onRefresh: () async => _reload(refresh: true),
      child: FutureBuilder<(List<MediaFile>, String, bool, List<String>)>(
        future: _files,
        builder: (context, snap) {
          final data = snap.data ?? _lastData;
          if (data == null) {
            if (snap.hasError) {
              return ListView(
                primary: true,
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  const SizedBox(height: 80),
                  Center(child: Text('${snap.error}')),
                ],
              );
            }
            return _stateScroll(
              const Center(child: CircularProgressIndicator()),
            );
          }
          _lastData = data;
          final (files, folder, scanning, entryDates) = data;
          final entryDateSet = entryDates.toSet();
          if (files.isEmpty) {
            final message = folder.isEmpty
                ? 'Media library folder is not configured'
                : scanning
                    ? 'Scanning media library — first results appear here'
                    : 'No media found in the selected albums\n\nPull down to refresh or change albums in Settings';
            return ListView(
              primary: true,
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                const SizedBox(height: 120),
                Center(
                  child: Column(
                    children: [
                      if (scanning) ...[
                        const SizedBox(
                            width: 28,
                            height: 28,
                            child: CircularProgressIndicator(strokeWidth: 3)),
                        const SizedBox(height: 12),
                      ],
                      Text(message, textAlign: TextAlign.center),
                      if (folder.isEmpty) ...[
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: widget.onOpenSettings,
                          icon: const Icon(Icons.settings_outlined),
                          label: const Text('Open settings'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            );
          }
        return LayoutBuilder(
          builder: (context, constraints) {
            final availableWidth = constraints.maxWidth - 32;
            final targetExtent = 180 * _scale / 100;
            final columns =
                (availableWidth / targetExtent).ceil().clamp(1, 100).toInt();
            final tileExtent =
                (availableWidth - 8 * (columns - 1)) / columns;
            _layoutFiles(files, columns, tileExtent);
            return CustomScrollView(
              primary: true,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (scanning && !snap.hasError)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: LinearProgressIndicator(minHeight: 3),
                    ),
                  ),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: StickyHeaderDelegate(
                    extent: 48,
                    child: SizedBox(
                      height: 48,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                dayTitle(_currentDay),
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                            ),
                            if (entryDateSet.contains(_currentDay))
                              IconButton(
                                icon: const Icon(Icons.description_outlined),
                                tooltip: 'View entry for $_currentDay',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _openEntry(_currentDay),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverFixedExtentList.builder(
                    itemCount: _rows.length,
                    itemExtent: tileExtent + 8,
                    itemBuilder: (context, rowIndex) {
                      final row = _rows[rowIndex];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var column = 0;
                                column < columns;
                                column++) ...[
                              if (column > 0) const SizedBox(width: 8),
                              Expanded(
                                child: row.start + column < row.end
                                    ? _mediaTile(
                                        files,
                                        row.start + column,
                                        scanning,
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
      ),
        ),
      ),
    );
  }
}

class _MediaRow {
  final String day;
  final int start;
  final int end;
  const _MediaRow(this.day, this.start, this.end);
}
