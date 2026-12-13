// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Differential PCM metrics for the mt32emu oracle harness (Phase 2 of
// doc/mt32_opl_dart_libraries_plan.md). Test/tool code only; not part
// of the package API.

import 'dart:math' as math;
import 'dart:typed_data';

/// Per-segment comparison of two interleaved Int16 renders.
final class SegmentMetric {
  final int index;
  final int startFrame;

  /// Root-mean-square sample error over the segment (LSB units).
  final double rmsError;

  /// Largest absolute per-sample error in the segment.
  final int peakAbsError;

  /// Pearson correlation over the segment; 1.0 when both are silent.
  final double correlation;

  const SegmentMetric(
    this.index,
    this.startFrame,
    this.rmsError,
    this.peakAbsError,
    this.correlation,
  );
}

/// Whole-render comparison report.
final class PcmComparison {
  final int frameCount;
  final double rmsError;
  final int peakAbsError;
  final double correlation;
  final List<SegmentMetric> segments;

  const PcmComparison({
    required this.frameCount,
    required this.rmsError,
    required this.peakAbsError,
    required this.correlation,
    required this.segments,
  });

  /// True when every sample is identical.
  bool get identical => peakAbsError == 0;

  /// The worst segment by RMS error, or null when empty.
  SegmentMetric? get worstSegment {
    SegmentMetric? worst;
    for (final s in segments) {
      if (worst == null || s.rmsError > worst.rmsError) worst = s;
    }
    return worst;
  }

  @override
  String toString() {
    final w = worstSegment;
    return 'frames=$frameCount rmsError=${rmsError.toStringAsFixed(4)} '
        'peakAbsError=$peakAbsError '
        'correlation=${correlation.toStringAsFixed(8)}'
        '${w == null ? '' : ' worstSegment(index=${w.index} frame=${w.startFrame} rms=${w.rmsError.toStringAsFixed(4)} peak=${w.peakAbsError} corr=${w.correlation.toStringAsFixed(8)})'}';
  }
}

double _correlation(Float64List stats) {
  // stats: n, sumA, sumB, sumAA, sumBB, sumAB
  final n = stats[0];
  if (n == 0) return 1.0;
  final meanA = stats[1] / n;
  final meanB = stats[2] / n;
  final varA = stats[3] / n - meanA * meanA;
  final varB = stats[4] / n - meanB * meanB;
  if (varA <= 0 && varB <= 0) return 1.0;
  if (varA <= 0 || varB <= 0) return 0.0;
  final cov = stats[5] / n - meanA * meanB;
  return cov / math.sqrt(varA * varB);
}

/// Compares two interleaved renders of [channels] channels.
///
/// Lengths must match. Segments are [segmentFrames] frames long
/// (default 3200 = 100 ms at 32 kHz).
PcmComparison comparePcm(
  Int16List a,
  Int16List b, {
  int channels = 2,
  int segmentFrames = 3200,
}) {
  if (a.length != b.length) {
    throw ArgumentError('length mismatch: ${a.length} vs ${b.length}');
  }
  if (channels < 1) throw ArgumentError.value(channels, 'channels');
  final totalFrames = a.length ~/ channels;
  final segments = <SegmentMetric>[];
  final overall = Float64List(6);
  var overallSq = 0.0;
  var overallPeak = 0;

  var segIndex = 0;
  for (var start = 0; start < totalFrames; start += segmentFrames) {
    final end = math.min(start + segmentFrames, totalFrames);
    final stats = Float64List(6);
    var sq = 0.0;
    var peak = 0;
    for (var i = start * channels; i < end * channels; i++) {
      final av = a[i].toDouble();
      final bv = b[i].toDouble();
      final err = a[i] - b[i];
      sq += err * err;
      final absErr = err.abs();
      if (absErr > peak) peak = absErr;
      stats[0] += 1;
      stats[1] += av;
      stats[2] += bv;
      stats[3] += av * av;
      stats[4] += bv * bv;
      stats[5] += av * bv;
    }
    final n = stats[0];
    segments.add(
      SegmentMetric(
        segIndex++,
        start,
        n == 0 ? 0.0 : math.sqrt(sq / n),
        peak,
        _correlation(stats),
      ),
    );
    overallSq += sq;
    if (peak > overallPeak) overallPeak = peak;
    for (var k = 0; k < 6; k++) {
      overall[k] += stats[k];
    }
  }
  final totalSamples = overall[0];
  return PcmComparison(
    frameCount: totalFrames,
    rmsError: totalSamples == 0 ? 0.0 : math.sqrt(overallSq / totalSamples),
    peakAbsError: overallPeak,
    correlation: _correlation(overall),
    segments: segments,
  );
}

/// Peak absolute sample value (0 for empty input).
int pcmPeakAbs(Int16List pcm) {
  var peak = 0;
  for (final s in pcm) {
    final v = s < 0 ? -s : s;
    if (v > peak) peak = v;
  }
  return peak;
}

/// RMS level of one render (LSB units).
double pcmRms(Int16List pcm) {
  if (pcm.isEmpty) return 0.0;
  var sq = 0.0;
  for (final s in pcm) {
    sq += s * s;
  }
  return math.sqrt(sq / pcm.length);
}
