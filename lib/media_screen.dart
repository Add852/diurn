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
  static const _renderBatch = 500;
  int _visibleCount = _renderBatch;

  /// last completed load — reloads keep existing tiles visible
  (List<MediaFile>, String, bool, List<String>)? _lastData;

  /// day grouping depends only on the file list, not on rebuilds
  List<MediaFile>? _groupSource;
  Map<String, List<int>> _groups = {};
  int _groupCount = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_extendVisible);
    _files = _load(useCache: true);
    widget.refreshSignal?.addListener(_reload);
    widget.gridScale?.addListener(_onScale);
  }

  void _onScale() {
    if (mounted) setState(() {});
  }

  void _extendVisible() {
    if (!_scrollController.hasClients ||
        _scrollController.position.extentAfter > 1500) {
      return;
    }
    final total = _lastData?.$1.length ?? 0;
    if (_visibleCount >= total || !mounted) return;
    setState(() => _visibleCount += _renderBatch);
  }

  int get _scale => widget.gridScale?.value ?? 100;

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_reload);
    widget.gridScale?.removeListener(_onScale);
    _scrollController.removeListener(_extendVisible);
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
        // Keep rendering bounded after a large Immich library arrives. The
        // complete list remains available to the viewer; only grid layout is
        // paginated, in the same spirit as Immich's segmented timeline.
        final visibleCount = files.length < _visibleCount
            ? files.length
            : _visibleCount;
        if (!identical(files, _groupSource) || _groupCount != visibleCount) {
          _groupSource = files;
          _groupCount = visibleCount;
          _groups = <String, List<int>>{};
          for (var i = 0; i < visibleCount; i++) {
            (_groups.putIfAbsent(files[i].date ?? 'Undated', () => [])).add(i);
          }
        }
        final groups = _groups;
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
            for (final day in groups.keys)
              SliverMainAxisGroup(
                slivers: [
                  // pinned day header: sticks at the top while its day's
                  // tiles scroll; the next day's header pushes it out
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: StickyHeaderDelegate(
                      extent: 48,
                      child: SizedBox(
                        height: 48,
                        child: Padding(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  dayTitle(day),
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
                              if (entryDateSet.contains(day))
                                IconButton(
                                  icon:
                                      const Icon(Icons.description_outlined),
                                  tooltip: 'View entry for $day',
                                  visualDensity: VisualDensity.compact,
                                  // fetch the note on demand — the list only
                                  // knows which days have one
                                  onPressed: () => _openEntry(day),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    sliver: SliverGrid.builder(
                    itemCount: groups[day]!.length,
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 180 * _scale / 100,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 1,
                    ),
                    itemBuilder: (context, i) {
                      final idx = groups[day]![i];
                      final f = files[idx];
                      return InkWell(
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => MediaViewerScreen(
                            api: widget.api,
                            files: files,
                            initialIndex: idx,
                          ),
                        )),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (f.hasThumb)
                                // images and videos (ffmpeg first frame)
                                LoadingImage(
                                  url: widget.api.thumbUrl(f.path),
                                  headers: widget.api.mediaHeaders(
                                    widget.api.thumbUrl(f.path),
                                  ),
                                )
                              else if (f.isImage)
                                // thumb pending during a scan → shimmer;
                                // scan finished without one → full image
                                // (platform decoders cover what we can't)
                                scanning
                                    ? const ShimmerBox()
                                    : LoadingImage(
                                        url: widget.api.mediaUrl(f.path),
                                        headers: widget.api.mediaHeaders(
                                          widget.api.mediaUrl(f.path),
                                        ),
                                      )
                              else
                                ColoredBox(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest,
                                  child: const Icon(Icons.movie_outlined,
                                      size: 40),
                                ),
                              if (f.isMotionPhoto)
                                const Positioned(
                                  top: 6,
                                  right: 6,
                                  child: Icon(
                                    Icons.motion_photos_on_rounded,
                                    size: 24,
                                    color: Colors.white,
                                    shadows: [
                                      Shadow(color: Colors.black54, blurRadius: 6)
                                    ],
                                  ),
                                ),
                              if (f.isVideo)
                                const Center(
                                  child: Icon(
                                    Icons.play_circle_fill,
                                    size: 44,
                                    color: Colors.white70,
                                    shadows: [
                                      Shadow(color: Colors.black38, blurRadius: 8)
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  ),
                ],
              ),
          ],
        );
      },
      ),
        ),
      ),
    );
  }
}
