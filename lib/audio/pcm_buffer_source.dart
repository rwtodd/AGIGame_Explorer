// In-memory [PcmSource] over a pre-rendered interleaved Int16 buffer.
//
// Seek is an O(1) position set (clamped to [0, totalFrames]) because
// the samples already exist; this is what lets a pre-rendered browser
// rendition scrub without re-rendering a prefix on the UI thread.

import 'dart:typed_data';

import 'package:flutter_agigame/audio/pcm_source.dart';

/// A [PcmSource] that copies frames out of a fully rendered
/// interleaved signed 16-bit buffer.
class PcmBufferSource extends PcmSource {
  final Int16List _samples;

  @override
  final int sampleRate;

  @override
  final int channels;

  int _position = 0;

  /// Creates a source over [samples] (interleaved). Trailing samples
  /// that do not fill a whole frame are ignored.
  PcmBufferSource(
    Int16List samples, {
    required this.sampleRate,
    required this.channels,
  }) : _samples = samples {
    if (sampleRate <= 0) {
      throw ArgumentError('sampleRate must be > 0: $sampleRate');
    }
    if (channels <= 0) {
      throw ArgumentError('channels must be > 0: $channels');
    }
  }

  @override
  int get totalFrames => _samples.length ~/ channels;

  @override
  int get positionFrames => _position;

  @override
  bool get isFinished => _position >= totalFrames;

  @override
  void reset() {
    _position = 0;
  }

  /// O(1) position set, clamped into [0, totalFrames].
  @override
  void seekToFrame(int frame) {
    _position = frame.clamp(0, totalFrames);
  }

  @override
  int renderInto(Int16List interleaved, int frameCount) {
    if (interleaved.length < frameCount * channels) {
      throw ArgumentError(
        'interleaved length ${interleaved.length} is less than '
        'frameCount * channels (${frameCount * channels})',
      );
    }
    if (frameCount <= 0) return 0;
    var n = frameCount;
    final remaining = totalFrames - _position;
    if (n > remaining) n = remaining;
    if (n <= 0) return 0;
    final start = _position * channels;
    interleaved.setRange(0, n * channels, _samples, start);
    _position += n;
    return n;
  }
}
