import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

/// Inline voice-note playback widget with waveform visualization, play/pause,
/// progress indicator, duration, and playback speed toggle (1x / 1.5x / 2x).
class VoiceNoteBubble extends StatefulWidget {
  const VoiceNoteBubble({
    super.key,
    required this.fileLoader,
    required this.durationMs,
    required this.waveform,
    required this.foregroundColor,
    required this.accentColor,
    this.isUploading = false,
  });

  final Future<File> Function() fileLoader;
  final int durationMs;
  final List<double> waveform;
  final Color foregroundColor;
  final Color accentColor;
  final bool isUploading;

  @override
  State<VoiceNoteBubble> createState() => _VoiceNoteBubbleState();
}

class _VoiceNoteBubbleState extends State<VoiceNoteBubble> {
  static const List<double> _speeds = [1.0, 1.5, 2.0];

  AudioPlayer? _player;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;

  bool _loading = false;
  bool _playing = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  int _speedIndex = 0;
  File? _cachedFile;

  @override
  void initState() {
    super.initState();
    _duration = Duration(milliseconds: widget.durationMs);
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _ensurePlayer() async {
    if (_player != null) return;
    final p = AudioPlayer();
    _stateSub = p.onPlayerStateChanged.listen((s) {
      if (!mounted) return;
      setState(() => _playing = s == PlayerState.playing);
    });
    _posSub = p.onPositionChanged.listen((pos) {
      if (!mounted) return;
      setState(() => _position = pos);
    });
    _durSub = p.onDurationChanged.listen((dur) {
      if (!mounted || dur.inMilliseconds <= 0) return;
      setState(() => _duration = dur);
    });
    _player = p;
  }

  Future<void> _togglePlay() async {
    if (widget.isUploading || _loading) return;
    setState(() => _error = null);
    try {
      await _ensurePlayer();
      final p = _player!;
      if (_playing) {
        await p.pause();
        return;
      }
      if (_cachedFile == null) {
        setState(() => _loading = true);
        _cachedFile = await widget.fileLoader();
        await p.setSourceDeviceFile(_cachedFile!.path);
        await p.setPlaybackRate(_speeds[_speedIndex]);
      }
      if (_duration.inMilliseconds > 0 && _position >= _duration) {
        await p.seek(Duration.zero);
      }
      await p.resume();
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Unable to play voice note');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _cycleSpeed() async {
    final nextIndex = (_speedIndex + 1) % _speeds.length;
    setState(() => _speedIndex = nextIndex);
    await _player?.setPlaybackRate(_speeds[nextIndex]);
  }

  String _fmt(Duration d) {
    final secs = d.inSeconds;
    final m = (secs ~/ 60).toString();
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final bars = widget.waveform.isNotEmpty
        ? widget.waveform
        : const [0.3, 0.5, 0.7, 0.4, 0.8, 0.6, 0.35, 0.75, 0.5, 0.65, 0.4, 0.3];
    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final speed = _speeds[_speedIndex];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: widget.isUploading ? null : _togglePlay,
              icon: (widget.isUploading || _loading)
                  ? SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: widget.foregroundColor,
                      ),
                    )
                  : Icon(
                      _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: widget.foregroundColor,
                    ),
            ),
            SizedBox(
              width: 132,
              height: 28,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: List.generate(bars.length, (i) {
                  final filled = (i / bars.length) <= progress;
                  final h = (bars[i].clamp(0.15, 1.0)) * 24;
                  return Container(
                    width: 3,
                    height: h,
                    decoration: BoxDecoration(
                      color: filled
                          ? widget.accentColor
                          : widget.foregroundColor.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  );
                }),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(38, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              onPressed: _cycleSpeed,
              child: Text(
                '${speed == speed.truncateToDouble() ? speed.toInt() : speed}x',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: widget.foregroundColor,
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Text(
            widget.isUploading
                ? 'Encrypting & uploading voice note...'
                : _error ??
                    '${_playing || _position.inMilliseconds > 0 ? _fmt(_position) : _fmt(_duration)} • Voice note',
            style: TextStyle(
              fontSize: 11,
              color: widget.foregroundColor.withValues(alpha: 0.75),
            ),
          ),
        ),
      ],
    );
  }
}
