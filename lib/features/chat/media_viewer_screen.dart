import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../core/media/media_service.dart';

/// Full-screen viewer for decrypted photos (pinch-to-zoom) and videos
/// (play/pause/scrub), with an explicit Save to Gallery button.
class MediaViewerScreen extends StatefulWidget {
  const MediaViewerScreen({
    super.key,
    required this.fileLoader,
    required this.isVideo,
    required this.mediaService,
    this.caption,
  });

  final Future<File> Function() fileLoader;
  final bool isVideo;
  final MediaService mediaService;
  final String? caption;

  @override
  State<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends State<MediaViewerScreen> {
  File? _file;
  VideoPlayerController? _videoController;
  String? _error;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final file = await widget.fileLoader();
      if (!mounted) return;
      _file = file;
      if (widget.isVideo) {
        final ctrl = VideoPlayerController.file(file);
        await ctrl.initialize();
        if (!mounted) {
          await ctrl.dispose();
          return;
        }
        _videoController = ctrl;
        ctrl.addListener(() {
          if (mounted) setState(() {});
        });
      }
      setState(() => _loading = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load or decrypt this media item.';
        _loading = false;
      });
    }
  }

  Future<void> _saveToGallery() async {
    final file = _file;
    if (file == null || _saving) return;
    setState(() => _saving = true);
    try {
      await widget.mediaService.saveToGallery(file: file, isVideo: widget.isVideo);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Saved to gallery (CupidChat album).')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save to gallery. Check permissions.')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _videoController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = _videoController;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.isVideo ? 'Video' : 'Photo'),
        actions: [
          if (_file != null)
            IconButton(
              tooltip: 'Save to gallery',
              icon: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.download_rounded),
              onPressed: _saving ? null : _saveToGallery,
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: _loading
                  ? const CircularProgressIndicator(color: Colors.white)
                  : _error != null
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white70),
                          ),
                        )
                      : widget.isVideo && video != null
                          ? AspectRatio(
                              aspectRatio: video.value.aspectRatio,
                              child: VideoPlayer(video),
                            )
                          : InteractiveViewer(
                              minScale: 0.8,
                              maxScale: 4.0,
                              child: Image.file(_file!),
                            ),
            ),
          ),
          if (widget.isVideo && video != null && video.value.isInitialized)
            Container(
              color: Colors.black87,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                children: [
                  VideoProgressIndicator(video, allowScrubbing: true),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        color: Colors.white,
                        icon: Icon(
                          video.value.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        ),
                        onPressed: () {
                          if (video.value.isPlaying) {
                            video.pause();
                          } else {
                            video.play();
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (widget.caption != null && widget.caption!.isNotEmpty)
            Container(
              width: double.infinity,
              color: Colors.black87,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Text(
                widget.caption!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ),
        ],
      ),
    );
  }
}
