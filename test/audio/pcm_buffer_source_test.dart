// PcmBufferSource unit tests: offset render windows, O(1) seeks
// (forward/backward, clamped), reset, finished semantics, and the
// short-buffer ArgumentError contract, for mono and stereo buffers.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/pcm_buffer_source.dart';

void main() {
  group('PcmBufferSource (stereo)', () {
    // frames: (10,11) (20,21) (30,31) (40,41)
    PcmBufferSource stereo() => PcmBufferSource(
      Int16List.fromList([10, 11, 20, 21, 30, 31, 40, 41]),
      sampleRate: 44100,
      channels: 2,
    );

    test('exposes rate/channels/totalFrames; starts at 0, unfinished', () {
      final s = stereo();
      expect(s.sampleRate, 44100);
      expect(s.channels, 2);
      expect(s.totalFrames, 4);
      expect(s.positionFrames, 0);
      expect(s.isFinished, isFalse);
    });

    test('renderInto copies windows and advances position', () {
      final s = stereo();
      final buf = Int16List(4);
      expect(s.renderInto(buf, 2), 2);
      expect(buf, [10, 11, 20, 21]);
      expect(s.positionFrames, 2);
      expect(s.renderInto(buf, 2), 2);
      expect(buf, [30, 31, 40, 41]);
      expect(s.positionFrames, 4);
      expect(s.isFinished, isTrue);
    });

    test('short final block renders the remainder, then 0', () {
      final s = stereo();
      final buf = Int16List(8);
      expect(s.renderInto(buf, 3), 3);
      expect(s.renderInto(buf, 4), 1);
      expect(buf.sublist(0, 2), [40, 41]);
      expect(s.renderInto(buf, 1), 0);
      expect(s.positionFrames, 4);
    });

    test('seek forward and backward is a position set', () {
      final s = stereo();
      final buf = Int16List(4);
      s.seekToFrame(2);
      expect(s.positionFrames, 2);
      expect(s.renderInto(buf, 1), 1);
      expect(buf.sublist(0, 2), [30, 31]);
      s.seekToFrame(0);
      expect(s.renderInto(buf, 2), 2);
      expect(buf, [10, 11, 20, 21]);
      s.seekToFrame(3);
      expect(s.renderInto(buf, 1), 1);
      expect(buf.sublist(0, 2), [40, 41]);
    });

    test('seek clamps into [0, totalFrames]', () {
      final s = stereo();
      s.seekToFrame(-5);
      expect(s.positionFrames, 0);
      s.seekToFrame(9999);
      expect(s.positionFrames, 4);
      expect(s.isFinished, isTrue);
      expect(s.renderInto(Int16List(2), 1), 0);
      s.seekToFrame(4);
      expect(s.positionFrames, 4);
    });

    test('reset zeroes position and re-renders from the start', () {
      final s = stereo();
      final buf = Int16List(6);
      s.renderInto(buf, 3);
      s.reset();
      expect(s.positionFrames, 0);
      expect(s.isFinished, isFalse);
      expect(s.renderInto(buf, 3), 3);
      expect(buf, [10, 11, 20, 21, 30, 31]);
    });

    test('undersized destination throws ArgumentError before writing', () {
      final s = stereo();
      final buf = Int16List.fromList([111, 222, 333]);
      expect(() => s.renderInto(buf, 2), throwsArgumentError);
      expect(buf, [111, 222, 333]);
      expect(s.positionFrames, 0);
    });

    test('zero frameCount renders nothing', () {
      final s = stereo();
      expect(s.renderInto(Int16List(0), 0), 0);
      expect(s.positionFrames, 0);
    });
  });

  group('PcmBufferSource (mono)', () {
    test('mono windows, seek, reset, finished', () {
      final s = PcmBufferSource(
        Int16List.fromList([5, -6, 7]),
        sampleRate: 22050,
        channels: 1,
      );
      expect(s.totalFrames, 3);
      expect(s.channels, 1);
      final buf = Int16List(2);
      expect(s.renderInto(buf, 2), 2);
      expect(buf, [5, -6]);
      s.seekToFrame(1);
      expect(s.renderInto(buf, 1), 1);
      expect(buf[0], -6);
      s.seekToFrame(3);
      expect(s.isFinished, isTrue);
      s.reset();
      expect(s.renderInto(buf, 2), 2);
      expect(buf, [5, -6]);
    });

    test('trailing partial frame is ignored', () {
      final s = PcmBufferSource(
        Int16List.fromList([1, 2, 3, 4, 5]),
        sampleRate: 44100,
        channels: 2,
      );
      expect(s.totalFrames, 2);
    });

    test('empty buffer is finished immediately', () {
      final s = PcmBufferSource(Int16List(0), sampleRate: 44100, channels: 2);
      expect(s.totalFrames, 0);
      expect(s.isFinished, isTrue);
      expect(s.renderInto(Int16List(2), 1), 0);
    });

    test('invalid rate/channels rejected', () {
      expect(
        () => PcmBufferSource(Int16List(0), sampleRate: 0, channels: 2),
        throwsArgumentError,
      );
      expect(
        () => PcmBufferSource(Int16List(0), sampleRate: 44100, channels: 0),
        throwsArgumentError,
      );
    });
  });
}
