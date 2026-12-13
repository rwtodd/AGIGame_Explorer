// Progressive [PcmSource]: wraps a live source, records everything
// it renders into a preallocated buffer, and serves playback from
// that buffer. Rendering ahead of the playhead (via [renderAhead])
// happens cooperatively between [renderInto] calls on the same
// (single) thread, so playback can start instantly while the rest
// of the track records in the background.
//
// Invariant: this class is the inner source's only consumer, and
// the inner source's positionFrames always equals [_frontier]
// (frames already recorded). Seeking the playhead never touches
// the inner source; seeking/rendering beyond the frontier pulls
// the inner source forward synchronously up to the needed window.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_agigame/audio/pcm_source.dart';

/// A [PcmSource] that records a finite live source as it plays and
/// replays from the recording, so seeks behind the recorded
/// frontier are O(1) position sets with no inner rendering.
class ProgressivePcmSource extends PcmSource {
  final PcmSource _inner;

  /// Backing recording buffer, `totalFrames * channels` samples.
  /// Complete (every sample valid) only when [isFullyBuffered].
  final Int16List _samples;

  final int _totalFrames;

  /// Frames rendered into [_samples]; equals `_inner.positionFrames`.
  int _frontier = 0;

  /// Playhead position.
  int _position = 0;

  /// Wraps [inner], which must be finite ([PcmSource.totalFrames]
  /// must be non-null); throws [ArgumentError] otherwise.
  ProgressivePcmSource(PcmSource inner)
    : _inner = inner,
      _totalFrames = _checkedTotalFrames(inner),
      _samples = Int16List(_checkedTotalFrames(inner) * inner.channels);

  static int _checkedTotalFrames(PcmSource inner) {
    final total = inner.totalFrames;
    if (total == null) {
      throw ArgumentError(
        'ProgressivePcmSource requires a finite inner source '
        '(totalFrames must be non-null)',
      );
    }
    return total;
  }

  @override
  int get sampleRate => _inner.sampleRate;

  @override
  int get channels => _inner.channels;

  @override
  int get totalFrames => _totalFrames;

  @override
  int get positionFrames => _position;

  @override
  bool get isFinished => _position >= _totalFrames;

  /// Frames recorded so far (the buffered frontier).
  int get bufferedFrames => _frontier;

  /// Whether the whole track has been recorded.
  bool get isFullyBuffered => _frontier >= _totalFrames;

  /// The backing recording buffer. Complete only when
  /// [isFullyBuffered]; samples at or beyond [bufferedFrames] are
  /// preallocated zeros (or a short-inner-end zero fill).
  Int16List get samples => _samples;

  /// Pulls the inner source forward until [_frontier] reaches
  /// [frames] (clamped to total), in chunks of at most 8192 frames
  /// written directly into the buffer. If the inner source returns
  /// 0 early, the frontier is marked complete (the pre-zeroed
  /// remainder stands) to avoid spinning.
  void _ensureFrontier(int frames) {
    final target = min(frames, _totalFrames);
    while (_frontier < target) {
      var chunk = target - _frontier;
      if (chunk > 8192) chunk = 8192;
      final written = _inner.renderInto(
        Int16List.sublistView(
          _samples,
          _frontier * channels,
          (_frontier + chunk) * channels,
        ),
        chunk,
      );
      if (written <= 0) {
        _frontier = _totalFrames;
        break;
      }
      _frontier += written;
    }
  }

  /// Records up to [budgetFrames] more frames ahead of the current
  /// frontier (without moving the playhead) and returns the new
  /// frontier. Safe to call between [renderInto] calls.
  int renderAhead(int budgetFrames) {
    _ensureFrontier(min(_totalFrames, _frontier + budgetFrames));
    return _frontier;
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
    final remaining = _totalFrames - _position;
    if (n > remaining) n = remaining;
    if (n <= 0) return 0;
    _ensureFrontier(_position + n);
    interleaved.setRange(0, n * channels, _samples, _position * channels);
    _position += n;
    return n;
  }

  /// O(1) playhead set, clamped into [0, totalFrames]. Does not
  /// record anything; recording happens on the next [renderInto]
  /// past the frontier (or via [renderAhead]).
  @override
  void seekToFrame(int frame) {
    _position = frame.clamp(0, _totalFrames);
  }

  /// Rewinds the playhead to 0, retaining the recorded buffer and
  /// frontier. This deviates from [PcmSource.reset]'s "fresh
  /// synthesis" wording intentionally: replaying the recorded
  /// samples is the point, and the inner source is NOT reset (its
  /// position stays at the frontier).
  @override
  void reset() {
    _position = 0;
  }

  @override
  void dispose() {
    _inner.dispose();
  }
}
