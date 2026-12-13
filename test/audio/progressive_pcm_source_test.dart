// ProgressivePcmSource unit tests: playback records as it goes,
// seeks behind the frontier re-read buffer with zero additional
// inner pulls, renderAhead advances the frontier without moving
// the playhead and the seam matches an uninterrupted reference
// render, seeks beyond the frontier pull exactly to the needed
// window, reset replays from buffer without inner pulls, and the
// unbounded-inner ArgumentError / dispose delegation contracts.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/pcm_source.dart';
import 'package:flutter_agigame/audio/progressive_pcm_source.dart';

/// Fake finite inner source: stereo, position-dependent pattern
/// (sample = frameIndex % 30000, +1 for the right channel), counting
/// renderInto calls; [unbounded] makes totalFrames null.
class _FakeInner implements PcmSource {
  _FakeInner(this._total, {bool unbounded = false}) : _isUnbounded = unbounded;

  final int _total;
  final bool _isUnbounded;
  int _position = 0;
  int renderCalls = 0;
  bool disposed = false;

  @override
  int get sampleRate => 44100;

  @override
  int get channels => 2;

  @override
  int? get totalFrames => _isUnbounded ? null : _total;

  @override
  int get positionFrames => _position;

  @override
  bool get isFinished => !_isUnbounded && _position >= _total;

  @override
  void reset() {
    _position = 0;
  }

  @override
  void seekToFrame(int frame) {
    _position = frame.clamp(0, _total);
  }

  @override
  int renderInto(Int16List interleaved, int frameCount) {
    if (interleaved.length < frameCount * channels) {
      throw ArgumentError(
        'interleaved length ${interleaved.length} is less than '
        'frameCount * channels (${frameCount * channels})',
      );
    }
    renderCalls++;
    if (frameCount <= 0) return 0;
    var n = frameCount;
    final remaining = _total - _position;
    if (n > remaining) n = remaining;
    if (n <= 0) return 0;
    for (var i = 0; i < n; i++) {
      final frame = _position + i;
      interleaved[i * 2] = frame % 30000;
      interleaved[i * 2 + 1] = (frame % 30000) + 1;
    }
    _position += n;
    return n;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

/// Expected 2*n interleaved samples starting at [startFrame].
Int16List expected(int startFrame, int n) {
  final out = Int16List(n * 2);
  for (var i = 0; i < n; i++) {
    final frame = startFrame + i;
    out[i * 2] = frame % 30000;
    out[i * 2 + 1] = (frame % 30000) + 1;
  }
  return out;
}

void main() {
  group('ProgressivePcmSource', () {
    test('delegates rate/channels/total; starts empty at 0', () {
      final inner = _FakeInner(1000);
      final s = ProgressivePcmSource(inner);
      expect(s.sampleRate, 44100);
      expect(s.channels, 2);
      expect(s.totalFrames, 1000);
      expect(s.positionFrames, 0);
      expect(s.bufferedFrames, 0);
      expect(s.isFullyBuffered, isFalse);
      expect(s.isFinished, isFalse);
      expect(s.samples.length, 2000);
      // Invariant: inner position equals frontier.
      expect(inner.positionFrames, s.bufferedFrames);
    });

    test('(1) playback pulls record; seek back re-reads buffer with '
        'zero additional inner pulls', () {
      final inner = _FakeInner(5000);
      final s = ProgressivePcmSource(inner);
      final buf = Int16List(200 * 2);

      expect(s.renderInto(buf, 200), 200);
      expect(buf, expected(0, 200));
      expect(s.bufferedFrames, 200);
      expect(s.positionFrames, 200);
      expect(inner.positionFrames, 200);

      final callsAfterPlay = inner.renderCalls;
      s.seekToFrame(50);
      expect(s.renderInto(buf, 100), 100);
      expect(buf.sublist(0, 200), expected(50, 100));
      expect(
        inner.renderCalls,
        callsAfterPlay,
        reason: 're-read from buffer must not pull inner',
      );
      expect(s.bufferedFrames, 200);
      expect(inner.positionFrames, s.bufferedFrames);
    });

    test('(2) renderAhead advances frontier without moving position; '
        'render across the seam equals uninterrupted reference', () {
      final inner = _FakeInner(10000);
      final s = ProgressivePcmSource(inner);
      final buf = Int16List(300 * 2);

      expect(s.renderInto(buf, 300), 300);
      expect(s.renderAhead(1000), 1300);
      expect(s.bufferedFrames, 1300);
      expect(s.positionFrames, 300);
      expect(inner.positionFrames, 1300);

      // Reference: uninterrupted render from a second fake.
      final ref = _FakeInner(10000);
      final refBuf = Int16List(10000 * 2);
      var done = 0;
      while (done < 10000) {
        done += ref.renderInto(
          Int16List.sublistView(refBuf, done * 2),
          10000 - done > 4096 ? 4096 : 10000 - done,
        );
      }

      s.seekToFrame(0);
      final got = Int16List(10000 * 2);
      var n0 = 0;
      while (n0 < 10000) {
        final step = 10000 - n0 > 777 ? 777 : 10000 - n0;
        n0 += s.renderInto(Int16List.sublistView(got, n0 * 2), step);
      }
      expect(got, refBuf);
      expect(s.isFullyBuffered, isTrue);
      expect(s.samples, refBuf);
    });

    test('(3) seek beyond frontier pulls exactly to the needed window', () {
      final inner = _FakeInner(20000);
      final s = ProgressivePcmSource(inner);
      final buf = Int16List(100 * 2);

      s.renderInto(buf, 100);
      expect(s.bufferedFrames, 100);

      s.seekToFrame(5000);
      expect(s.positionFrames, 5000);
      expect(s.bufferedFrames, 100, reason: 'seek alone must not record');

      expect(s.renderInto(buf, 100), 100);
      expect(buf, expected(5000, 100));
      // Frontier advanced exactly to the end of the requested window.
      expect(s.bufferedFrames, 5100);
      expect(inner.positionFrames, 5100);
    });

    test('(4) reset replays from buffer without inner pulls', () {
      final inner = _FakeInner(3000);
      final s = ProgressivePcmSource(inner);
      final buf = Int16List(500 * 2);

      s.renderInto(buf, 500);
      final calls = inner.renderCalls;

      s.reset();
      expect(s.positionFrames, 0);
      expect(s.bufferedFrames, 500, reason: 'buffer retained');
      expect(s.renderInto(buf, 500), 500);
      expect(buf, expected(0, 500));
      expect(inner.renderCalls, calls);
      // Inner is NOT reset: still at the frontier.
      expect(inner.positionFrames, 500);
    });

    test('(5) ArgumentError on unbounded inner', () {
      expect(
        () => ProgressivePcmSource(_FakeInner(100, unbounded: true)),
        throwsArgumentError,
      );
    });

    test('(6) dispose disposes inner', () {
      final inner = _FakeInner(100);
      final s = ProgressivePcmSource(inner);
      s.dispose();
      expect(inner.disposed, isTrue);
    });

    test('renderInto validates destination length and clamps at end', () {
      final s = ProgressivePcmSource(_FakeInner(10));
      expect(() => s.renderInto(Int16List(3), 2), throwsArgumentError);
      expect(s.positionFrames, 0);
      expect(s.renderInto(Int16List(4), 0), 0);
      final buf = Int16List(20 * 2);
      expect(s.renderInto(buf, 20), 10);
      expect(s.isFinished, isTrue);
      expect(s.renderInto(buf, 1), 0);
    });

    test('seek clamps into [0, totalFrames]', () {
      final s = ProgressivePcmSource(_FakeInner(10));
      s.seekToFrame(-5);
      expect(s.positionFrames, 0);
      s.seekToFrame(9999);
      expect(s.positionFrames, 10);
      expect(s.isFinished, isTrue);
    });
  });
}
