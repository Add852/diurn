import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'video/video_file.dart';
import 'widgets/disk_image.dart';

/// Fullscreen viewer for one media URL. Images get pinch/pan via
/// InteractiveViewer; video plays through the platform player facade
/// (media_kit native / video_player web).
class ViewerScreen extends StatelessWidget {
  final String url;
  final String name;
  final bool video;
  final Map<String, String> headers;

  /// Low-res thumbnail (if any) shown immediately while the full image
  /// loads — the classic blur-up.
  final String? previewUrl;

  /// Embedded in the lightbox: no AppBar of its own, fills the page.
  final bool embedded;
  const ViewerScreen({
    super.key,
    required this.url,
    required this.name,
    required this.video,
    this.headers = const {},
    this.previewUrl,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    final body = Center(
      child: video
          ? VideoFileWidget(url: url, headers: headers)
          : InteractiveViewer(
              maxScale: 8,
              child: previewUrl != null
                  ? _ImageWithPreview(
                      url: url,
                      previewUrl: previewUrl!,
                      headers: headers,
                    )
                  : Image(
                      // Same decode cap as the preview path below.
                      image: ResizeImage(
                          MediaImageProvider(url, headers: headers),
                          width: 2048, allowUpscaling: false),
                      gaplessPlayback: true,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Icon(
                        Icons.broken_image_outlined,
                        color: Colors.white38,
                        size: 64,
                      ),
                    ),
            ),
    );
    if (embedded) return body;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(name),
      ),
      body: body,
    );
  }
}


/// Full image over its blurred preview; the preview layer is removed once
/// the full image decodes so its blur can't bleed past the edges.
class _ImageWithPreview extends StatefulWidget {
  final String url;
  final String previewUrl;
  final Map<String, String> headers;
  const _ImageWithPreview({
    required this.url,
    required this.previewUrl,
    this.headers = const {},
  });

  @override
  State<_ImageWithPreview> createState() => _ImageWithPreviewState();
}

class _ImageWithPreviewState extends State<_ImageWithPreview> {
  bool _fullLoaded = false;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!_fullLoaded)
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: Image(
              image: MediaImageProvider(widget.previewUrl,
                  headers: widget.headers),
              fit: BoxFit.contain,
              gaplessPlayback: true,
              filterQuality: FilterQuality.low,
            ),
          ),
        Image(
          fit: BoxFit.contain,
          gaplessPlayback: true,
          // Cap the decode: a 12MP photo is ~48MB decoded and 2-3 of those
          // evict the entire image cache (the grid refetches on return).
          // 2048px still zooms cleanly on phone screens.
          // ponytail: width-only cap — portrait photos decode ~22MB; cap the
          // long side instead if memory pressure shows up.
          image: ResizeImage(
              MediaImageProvider(widget.url, headers: widget.headers),
              width: 2048, allowUpscaling: false),
          frameBuilder: (context, child, frame, wasSync) {
            final loaded = wasSync || frame != null;
            if (loaded != _fullLoaded) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() => _fullLoaded = loaded);
              });
            }
            return AnimatedOpacity(
              opacity: loaded ? 1 : 0,
              duration: const Duration(milliseconds: 250),
              child: child,
            );
          },
          errorBuilder: (_, _, _) => const Icon(
            Icons.broken_image_outlined,
            color: Colors.white38,
            size: 64,
          ),
        ),
      ],
    );
  }
}
