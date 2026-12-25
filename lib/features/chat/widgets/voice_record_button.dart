import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

class RecordedVoiceNote {
  const RecordedVoiceNote({
    required this.bytes,
    required this.durationMs,
    required this.waveform,
    required this.extension,
  });

  final Uint8List bytes;
  final int durationMs;
  final List<double> waveform;
  final String extension;
}

/// Hold-to-record mic button with slide-to-cancel gesture, duration timer,
/// amplitude waveform capture, and Realtime recording indicator callback.
class VoiceRecordButton extends StatefulWidget {
  const VoiceRecordButton({
    super.key,
    required this.onRecordingComplete,
    required this.onRecordingStateChanged,
    required this.onError,
  });

  final Future<void> Function(RecordedVoiceNote note) onRecordingComplete;
  final void Function(bool isRecording) onRecordingStateChanged;
  final void Function(String message) onError;

  @override
  State<VoiceRecordButton> createState() => _VoiceRecordButtonState();
}

class _VoiceRecordButtonState extends State<VoiceRecordButton> {
  static const double _cancelThresholdPx = -85.0;

  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Amplitude>? _ampSub;
  Timer? _tickTimer;

  bool _recording = false;
  bool _cancelling = false;
  double _dragDx = 0;
  DateTime? _startedAt;
  String? _activePath;
  final List<double> _samples = [];

  @override
  void dispose() {
    _ampSub?.cancel();
    _tickTimer?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final allowed = await _recorder.hasPermission();
      if (!allowed) {
        widget.onError('Microphone permission is required to record voice notes.');
        return;
      }
      final tmp = await getTemporaryDirectory();
      final outPath = p.join(
        tmp.path,
        'cupid_vn_${DateTime.now().millisecondsSinceEpoch}.m4a',
      );
      _samples.clear();
      _dragDx = 0;
      _cancelling = false;
      _activePath = outPath;
      _startedAt = DateTime.now();

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 64000,
          sampleRate: 44100,
        ),
        path: outPath,
      );

      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 120))
          .listen((amp) {
        // Normalize dBFS (-60..0) into 0.15..1.0 bar height.
        final normalized = ((amp.current + 60) / 60).clamp(0.15, 1.0);
        if (_samples.length < 40) {
          _samples.add(normalized);
        }
      });

      _tickTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (mounted) setState(() {});
      });

      widget.onRecordingStateChanged(true);
      if (mounted) setState(() => _recording = true);
    } catch (_) {
      widget.onError('Could not start voice recording.');
    }
  }

  void _updateDrag(LongPressMoveUpdateDetails details) {
    if (!_recording) return;
    final dx = details.localOffsetFromOrigin.dx;
    setState(() {
      _dragDx = dx;
      _cancelling = dx <= _cancelThresholdPx;
    });
  }

  Future<void> _stop({required bool cancelled}) async {
    if (!_recording) return;
    _ampSub?.cancel();
    _tickTimer?.cancel();
    widget.onRecordingStateChanged(false);

    final started = _startedAt ?? DateTime.now();
    final elapsedMs = DateTime.now().difference(started).inMilliseconds;
    final path = await _recorder.stop() ?? _activePath;

    if (mounted) {
      setState(() {
        _recording = false;
        _cancelling = false;
        _dragDx = 0;
      });
    }

    if (path == null) return;
    final file = File(path);

    if (cancelled || elapsedMs < 400) {
      if (await file.exists()) await file.delete();
      if (!cancelled && elapsedMs < 400) {
        widget.onError('Hold longer to record a voice note.');
      }
      return;
    }

    try {
      final bytes = await file.readAsBytes();
      await file.delete();
      final waveform = _resample(_samples, 24);
      await widget.onRecordingComplete(
        RecordedVoiceNote(
          bytes: bytes,
          durationMs: elapsedMs,
          waveform: waveform,
          extension: 'm4a',
        ),
      );
    } catch (_) {
      widget.onError('Failed to prepare voice note.');
    }
  }

  List<double> _resample(List<double> input, int count) {
    if (input.isEmpty) {
      return List<double>.filled(count, 0.35);
    }
    return List<double>.generate(count, (i) {
      final idx = ((i / count) * input.length).floor().clamp(0, input.length - 1);
      return input[idx];
    });
  }

  String _elapsedLabel() {
    if (_startedAt == null) return '0:00';
    final secs = DateTime.now().difference(_startedAt!).inSeconds;
    return '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_recording)
          Container(
            margin: const EdgeInsets.only(right: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: _cancelling ? scheme.errorContainer : scheme.primaryContainer,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              _cancelling ? 'Release to cancel' : '${_elapsedLabel()}  ← Slide to cancel',
              style: TextStyle(
                fontSize: 12,
                color: _cancelling ? scheme.onErrorContainer : scheme.onPrimaryContainer,
              ),
            ),
          ),
        Semantics(
          label: _recording ? 'Recording voice note' : 'Hold to record voice note',
          button: true,
          child: GestureDetector(
            onLongPressStart: (_) => _start(),
            onLongPressMoveUpdate: _updateDrag,
            onLongPressEnd: (_) => _stop(cancelled: _cancelling || _dragDx <= _cancelThresholdPx),
            child: CircleAvatar(
              radius: 20,
              backgroundColor: _recording
                  ? (_cancelling ? scheme.error : scheme.primary)
                  : scheme.primary,
              child: Icon(
                _recording ? (_cancelling ? Icons.delete_outline : Icons.mic) : Icons.mic_none_rounded,
                color: scheme.onPrimary,
                size: 20,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
