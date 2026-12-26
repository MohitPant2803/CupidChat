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

/// Voice-note mic control supporting BOTH:
///   - **Tap once** to start/record, then tap Trash to cancel or Send to share.
///   - **Hold & release** to record quickly (slide left to cancel).
///
/// Fixing the real-phone issue where a single tap did nothing and the first-time
/// permission dialog cancelled `onLongPressStart` immediately.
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

  bool _starting = false;
  bool _recording = false;
  bool _tapMode = false;
  bool _cancelling = false;
  double _dragDx = 0;
  DateTime? _startedAt;
  String? _activePath;
  final List<double> _samples = [];

  @override
  void initState() {
    super.initState();
    unawaited(_cleanupOrphanTempFiles());
  }

  Future<void> _cleanupOrphanTempFiles() async {
    try {
      final tmp = await getTemporaryDirectory();
      await for (final entity in tmp.list()) {
        if (entity is File && p.basename(entity.path).startsWith('cupid_vn_')) {
          await entity.delete();
        }
      }
    } catch (_) {
      // Best-effort temp cleanup.
    }
  }

  @override
  void dispose() {
    _ampSub?.cancel();
    _tickTimer?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  Future<bool> _ensureMicPermission() async {
    final alreadyAllowed = await _recorder.hasPermission(request: false);
    if (alreadyAllowed) return true;
    final granted = await _recorder.hasPermission(request: true);
    if (!granted) {
      widget.onError('Please allow microphone access in Settings to send voice notes.');
      return false;
    }
    return true;
  }

  Future<void> _start({required bool tapMode}) async {
    if (_recording || _starting) return;
    _starting = true;
    try {
      final wasAlreadyGranted = await _recorder.hasPermission(request: false);
      final allowed = wasAlreadyGranted || await _ensureMicPermission();
      if (!allowed) return;

      // If the OS dialog just popped up during a hold gesture, avoid starting a
      // broken zero-length recording — prompt cleanly instead.
      if (!wasAlreadyGranted && !tapMode) {
        widget.onError('Microphone is ready — tap or hold the mic to record.');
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
          numChannels: 1,
        ),
        path: outPath,
      );

      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 120))
          .listen((amp) {
        final normalized = ((amp.current + 60) / 60).clamp(0.15, 1.0);
        if (_samples.length < 40) {
          _samples.add(normalized);
        }
      });

      _tickTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (mounted) setState(() {});
      });

      if (!mounted) {
        await _recorder.stop();
        return;
      }
      widget.onRecordingStateChanged(true);
      setState(() {
        _recording = true;
        _tapMode = tapMode;
      });
    } catch (_) {
      widget.onError('Microphone is unavailable right now. Please try again.');
    } finally {
      _starting = false;
    }
  }

  void _updateDrag(LongPressMoveUpdateDetails details) {
    if (!_recording || _tapMode) return;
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
    String? path;
    try {
      path = await _recorder.stop() ?? _activePath;
    } catch (_) {
      path = _activePath;
    }

    if (mounted) {
      setState(() {
        _recording = false;
        _tapMode = false;
        _cancelling = false;
        _dragDx = 0;
      });
    }

    if (path == null) return;
    final file = File(path);

    if (cancelled || elapsedMs < 350) {
      if (await file.exists()) await file.delete();
      if (!cancelled && elapsedMs < 350) {
        widget.onError('Record a bit longer to send a voice note.');
      }
      return;
    }

    try {
      if (!await file.exists() || await file.length() == 0) {
        widget.onError('Nothing was recorded. Please check microphone permissions.');
        return;
      }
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
      widget.onError('Could not save that voice note. Please try again.');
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
    if (_recording && _tapMode) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Cancel recording',
            icon: Icon(Icons.delete_outline, color: scheme.error),
            onPressed: () => _stop(cancelled: true),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.fiber_manual_record, size: 10, color: scheme.error),
                const SizedBox(width: 4),
                Text(
                  _elapsedLabel(),
                  style: TextStyle(fontSize: 12, color: scheme.onPrimaryContainer),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filled(
            tooltip: 'Send voice note',
            icon: const Icon(Icons.send_rounded),
            onPressed: () => _stop(cancelled: false),
          ),
        ],
      );
    }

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
              _cancelling ? 'Release to cancel' : '${_elapsedLabel()}  ← Cancel',
              style: TextStyle(
                fontSize: 12,
                color: _cancelling ? scheme.onErrorContainer : scheme.onPrimaryContainer,
              ),
            ),
          ),
        Semantics(
          label: _recording ? 'Recording voice note' : 'Record voice note',
          button: true,
          child: GestureDetector(
            onTap: () => _start(tapMode: true),
            onLongPressStart: (_) => _start(tapMode: false),
            onLongPressMoveUpdate: _updateDrag,
            onLongPressEnd: (_) {
              if (!_tapMode) {
                _stop(cancelled: _cancelling || _dragDx <= _cancelThresholdPx);
              }
            },
            child: CircleAvatar(
              radius: 20,
              backgroundColor: _cancelling ? scheme.error : scheme.primary,
              child: Icon(
                _recording
                    ? (_cancelling ? Icons.delete_outline : Icons.mic)
                    : Icons.mic_none_rounded,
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
