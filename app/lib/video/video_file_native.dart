import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:photo_manager/photo_manager.dart';

/// media_kit-based player for native platforms.
class VideoFileWidget extends StatefulWidget {
  final String url;
  final Map<String, String> headers;
  const VideoFileWidget({
    super.key,
    required this.url,
    this.headers = const {},
  });

  @override
  State<VideoFileWidget> createState() => _VideoFileWidgetState();
}

class _VideoFileWidgetState extends State<VideoFileWidget> {
  late final Player _player;
  late final VideoController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    MediaKit.ensureInitialized();
    _player = Player();
    // hardware decode renders black on some Android codecs (audio only) —
    // software decode is reliable; revisit if battery becomes an issue
    _controller = VideoController(
      _player,
      configuration: const VideoControllerConfiguration(
          enableHardwareAcceleration: false),
    );
    _open();
  }

  Future<void> _open() async {
    try {
      var url = widget.url;
      // MediaStore playback URLs are resolved only when a video is opened,
      // not for every video while the gallery grid is being built.
      if (url.startsWith('mediastore:')) {
        final id = url.substring('mediastore:'.length);
        final asset = await AssetEntity.fromId(id);
        url = await asset?.getMediaUrl() ?? '';
      }
      if (url.isEmpty) throw StateError('Video is no longer available');
      await _player.open(Media(url, httpHeaders: widget.headers));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(child: Text('Could not play video: $_error'));
    }
    return Video(controller: _controller);
  }
}
