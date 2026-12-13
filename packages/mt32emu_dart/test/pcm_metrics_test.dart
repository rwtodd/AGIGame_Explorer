import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';

import '../tool/pcm_metrics.dart';

Int16List sine(int frames, {double amp = 8000, double freq = 440}) {
  final out = Int16List(frames * 2);
  for (var i = 0; i < frames; i++) {
    final v = (amp * math.sin(2 * math.pi * freq * i / 32000)).round();
    out[i * 2] = v;
    out[i * 2 + 1] = v ~/ 2;
  }
  return out;
}

void main() {
  test('identical renders compare exactly zero', () {
    final a = sine(6400);
    final cmp = comparePcm(a, Int16List.fromList(a));
    expect(cmp.identical, isTrue);
    expect(cmp.rmsError, 0.0);
    expect(cmp.correlation, closeTo(1.0, 1e-12));
    expect(cmp.frameCount, 6400);
    expect(cmp.segments.length, 2);
  });

  test('silence vs silence is identical with correlation 1', () {
    final cmp = comparePcm(Int16List(200), Int16List(200));
    expect(cmp.identical, isTrue);
    expect(cmp.correlation, 1.0);
  });

  test('constant offset shows up in rms/peak', () {
    final a = sine(3200);
    final b = Int16List.fromList(a);
    for (var i = 0; i < b.length; i++) {
      b[i] += 8;
    }
    final cmp = comparePcm(a, b);
    expect(cmp.identical, isFalse);
    expect(cmp.rmsError, closeTo(8.0, 1e-9));
    expect(cmp.peakAbsError, 8);
    expect(cmp.correlation, greaterThan(0.999));
  });

  test('worst segment localizes the error', () {
    final a = sine(9600);
    final b = Int16List.fromList(a);
    b[4000] += 4000; // second segment (frames 3200..6399, sample 4000)
    final cmp = comparePcm(a, b);
    expect(cmp.worstSegment!.index, 0);
    b.fillRange(0, b.length, 0);
    for (var i = 6400 * 2; i < 9600 * 2; i++) {
      b[i] = a[i];
    }
    final cmp2 = comparePcm(a, b);
    expect(cmp2.worstSegment!.index, 0); // first two segments are zeroed
    expect(cmp2.segments[2].peakAbsError, 0);
  });

  test('length mismatch throws', () {
    expect(() => comparePcm(Int16List(4), Int16List(6)),
        throwsArgumentError);
  });

  test('peak and rms helpers', () {
    final pcm = Int16List.fromList([0, 100, -300, 200]);
    expect(pcmPeakAbs(pcm), 300);
    expect(pcmRms(pcm), closeTo(math.sqrt((10000 + 90000 + 40000) / 4), 1e-9));
    expect(pcmPeakAbs(Int16List(0)), 0);
    expect(pcmRms(Int16List(0)), 0.0);
  });
}
